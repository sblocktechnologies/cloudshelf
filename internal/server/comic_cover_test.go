package server

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/binary"
	"hash/crc32"
	"io"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestComicCoverColdWarmConcurrentAndHTTP(t *testing.T) {
	app, _, comic := testApp(t)
	cache := &app.comicCovers
	if cache.hashes != 1 || cache.entries[comic.Path].data != nil {
		t.Fatal("index must validate once without loading cover bytes")
	}
	url := "/api/v1/items/" + comic.ID + "/pages/0?documentSha256=" + comic.SHA256
	headers := map[string]string{"Authorization": "Bearer secret"}
	unauthorized := request(t, app, "GET", url, nil)
	if unauthorized.Code != 401 {
		t.Fatal(unauthorized.Code)
	}
	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			r := request(t, app, "GET", url, headers)
			if r.Code != 200 || r.Body.String() != "001.png" {
				t.Errorf("concurrent cover: %d %q", r.Code, r.Body.String())
			}
		}()
	}
	wg.Wait()
	if cache.hashes != 1 {
		t.Fatal("cover requests hashed source", cache.hashes)
	}
	warm := request(t, app, "GET", url, headers)
	if warm.Header().Get("Cache-Control") != "private, no-cache" || warm.Header().Get("Content-Type") != "image/png" {
		t.Fatal(warm.Header())
	}
	headers["If-None-Match"] = warm.Header().Get("ETag")
	if r := request(t, app, "GET", url, headers); r.Code != 304 || r.Body.Len() != 0 {
		t.Fatal("conditional", r.Code)
	}
	delete(headers, "If-None-Match")
	if r := request(t, app, "HEAD", url, headers); r.Code != 200 || r.Body.Len() != 0 || r.Header().Get("Content-Length") != "7" {
		t.Fatal("head", r.Code, r.Header())
	}
	headers["Range"] = "bytes=1-3"
	if r := request(t, app, "GET", url, headers); r.Code != 206 || r.Body.String() != "01." {
		t.Fatal("range", r.Code, r.Body.String())
	}
	// Byte eviction must not discard source validation.
	cache.bytes -= cap(cache.entries[comic.Path].data)
	cache.entries[comic.Path].data = nil
	if _, err := cache.load(context.Background(), comic.Path, comic.SHA256, true); err != nil {
		t.Fatal(err)
	}
	app.scanAll()
	if cache.hashes != 1 {
		t.Fatal("eviction or unchanged scan rehashed source", cache.hashes)
	}
}

func TestComicCoverRestoredMtimeAndRescan(t *testing.T) {
	app, _, comic := testApp(t)
	url := "/api/v1/items/" + comic.ID + "/pages/0"
	headers := map[string]string{"Authorization": "Bearer secret"}
	old := request(t, app, "GET", url, headers)
	info, err := os.Stat(comic.Path)
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(comic.Path)
	if err != nil {
		t.Fatal(err)
	}
	// Change only a ZIP filename with equal-length bytes. Keep mtime and size.
	data = bytes.ReplaceAll(data, []byte("001.png"), []byte("000.png"))
	oldCRC, newCRC := make([]byte, 4), make([]byte, 4)
	binary.LittleEndian.PutUint32(oldCRC, crc32.ChecksumIEEE([]byte("001.png")))
	binary.LittleEndian.PutUint32(newCRC, crc32.ChecksumIEEE([]byte("000.png")))
	data = bytes.ReplaceAll(data, oldCRC, newCRC)
	time.Sleep(20 * time.Millisecond)
	if err := os.WriteFile(comic.Path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(comic.Path, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	headers["If-None-Match"] = old.Header().Get("ETag")
	for i := 0; i < 3; i++ {
		if r := request(t, app, "GET", url, headers); r.Code != 409 || r.Header().Get("ETag") != "" {
			t.Fatal("stale leak", r.Code, r.Body.String())
		}
	}
	if app.comicCovers.hashes != 1 {
		t.Fatal("changed source was hashed by requests")
	}
	app.scanAll()
	updated, err := app.itemByID(comic.ID)
	if err != nil || updated.SHA256 == comic.SHA256 {
		t.Fatal("scan did not detect restored-mtime change", err)
	}
	if r := request(t, app, "GET", url+"?documentSha256="+comic.SHA256, headers); r.Code != 409 {
		t.Fatal("old URL", r.Code)
	}
	if r := request(t, app, "GET", url+"?documentSha256="+updated.SHA256, headers); r.Code != 200 || r.Header().Get("ETag") == old.Header().Get("ETag") {
		t.Fatal("new revision", r.Code)
	}
	if app.comicCovers.hashes != 2 {
		t.Fatal("expected one validation per revision")
	}
}

func TestComicCoverAtomicReplacementDeletionAndContainment(t *testing.T) {
	app, _, comic := testApp(t)
	ctx := context.Background()
	if _, err := app.comicCovers.load(ctx, comic.Path, comic.SHA256, true); err != nil {
		t.Fatal(err)
	}
	info, _ := os.Stat(comic.Path)
	data, _ := os.ReadFile(comic.Path)
	replacement := comic.Path + ".new"
	if err := os.WriteFile(replacement, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(replacement, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(replacement, comic.Path); err != nil {
		t.Fatal(err)
	}
	if _, err := app.comicCovers.load(ctx, comic.Path, comic.SHA256, true); err == nil {
		t.Fatal("replacement trusted without validation")
	}
	app.scanAll()
	if _, err := app.comicCovers.load(ctx, comic.Path, comic.SHA256, true); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(t.TempDir(), "outside.cbz")
	if err := os.Rename(comic.Path, outside); err != nil {
		t.Fatal(err)
	}
	if _, err := app.comicCovers.load(ctx, comic.Path, comic.SHA256, true); err == nil {
		t.Fatal("deleted file served")
	}
	comic.Path = outside
	r := httptest.NewRecorder()
	app.servePage(r, httptest.NewRequest("GET", "/pages/0", nil), comic, 0)
	if r.Code != 404 {
		t.Fatal("outside library", r.Code)
	}
}

func TestComicCoverCancellationAndBounds(t *testing.T) {
	var cache comicCoverCache
	ctx, cancel := context.WithCancel(context.Background())
	if err := cache.lock(context.Background()); err != nil {
		t.Fatal(err)
	}
	cancel()
	done := make(chan error, 1)
	go func() { _, err := cache.load(ctx, "unused", "hash", true); done <- err }()
	select {
	case err := <-done:
		if err != context.Canceled {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("canceled waiter blocked")
	}
	<-cache.gate
	if _, err := io.Copy(io.Discard, comicContextReader{ctx, bytes.NewReader([]byte("no read"))}); err != context.Canceled {
		t.Fatal(err)
	}
	if cache.hashes != 0 || len(cache.entries) != 0 {
		t.Fatal("canceled work cached")
	}
	// Shared backing memory keeps this bound test small.
	data := make([]byte, (maxComicCoverCacheBytes/2)+1)
	cache.entries["a"] = &comicCoverRevision{data: data, used: 1}
	cache.entries["b"] = &comicCoverRevision{data: data, used: 2}
	cache.bytes = len(data) * 2
	cache.trim()
	if cache.bytes > maxComicCoverCacheBytes || cache.entries["a"].data != nil || cache.entries["b"].data == nil {
		t.Fatal("LRU byte bound")
	}
	for i := 0; i < maxComicRevisions+1; i++ {
		cache.entries[string(rune(i))+"entry"] = &comicCoverRevision{used: uint64(i + 3)}
	}
	cache.trim()
	if len(cache.entries) > maxComicRevisions {
		t.Fatal("revision bound")
	}
}

type comicTestContext struct {
	context.Context
	onCheck func() error
}

func (c comicTestContext) Err() error { return c.onCheck() }

func TestComicCoverMutationDuringValidationAndMidReadCancel(t *testing.T) {
	for _, cancelRead := range []bool{false, true} {
		_, _, comic := testApp(t)
		data, err := os.ReadFile(comic.Path)
		if err != nil {
			t.Fatal(err)
		}
		newPath := comic.Path + ".replacement"
		if err := os.WriteFile(newPath, data, 0600); err != nil {
			t.Fatal(err)
		}
		var cache comicCoverCache
		checks := 0
		ctx := comicTestContext{Context: context.Background(), onCheck: func() error {
			checks++
			// Lock check, first read, then the EOF read, before publication.
			if checks == 3 {
				if cancelRead {
					return context.Canceled
				}
				// Windows permits moving an open delete-shared file, but
				// MoveFileEx cannot overwrite it while that handle is open.
				if err := os.Rename(comic.Path, comic.Path+".old"); err != nil {
					t.Fatal(err)
				}
				if err := os.Rename(newPath, comic.Path); err != nil {
					t.Fatal(err)
				}
			}
			return nil
		}}
		if _, err := cache.load(ctx, comic.Path, comic.SHA256, true); err == nil {
			t.Fatal("changed or canceled read was published")
		}
		if len(cache.entries) != 0 {
			t.Fatal("failed validation entered cache")
		}
	}
}

func TestComicCoverArchiveSafety(t *testing.T) {
	for _, tc := range []struct {
		name    string
		headers []zip.FileHeader
		payload []byte
	}{
		{"duplicate", []zip.FileHeader{{Name: "a.png"}, {Name: "a.png"}}, []byte("x")},
		{"encrypted", []zip.FileHeader{{Name: "a.png", Flags: 1}}, []byte("x")},
		{"ratio", []zip.FileHeader{{Name: "a.png", Method: zip.Deflate, CompressedSize64: 1, UncompressedSize64: 2000}}, []byte("x")},
		{"oversized", []zip.FileHeader{{Name: "a.png", UncompressedSize64: maxComicPageBytes + 1, CompressedSize64: 1}}, []byte("x")},
		{"empty", []zip.FileHeader{{Name: "a.txt"}}, []byte("x")},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "bad.cbz")
			file, err := os.Create(path)
			if err != nil {
				t.Fatal(err)
			}
			zw := zip.NewWriter(file)
			for _, header := range tc.headers {
				var w io.Writer
				var err error
				if tc.name == "ratio" || tc.name == "oversized" {
					w, err = zw.CreateRaw(&header)
				} else {
					w, err = zw.CreateHeader(&header)
				}
				if err != nil {
					t.Fatal(err)
				}
				if _, err := w.Write(tc.payload); err != nil {
					t.Fatal(err)
				}
			}
			if err := zw.Close(); err != nil {
				t.Fatal(err)
			}
			file.Close()
			var cache comicCoverCache
			rev, err := cache.load(context.Background(), path, "", false)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := cache.load(context.Background(), path, rev.hash, true); err == nil {
				t.Fatal("unsafe cover accepted")
			}
			if cache.entries[path].data != nil {
				t.Fatal("unsafe bytes cached")
			}
		})
	}
}

func TestComicArchiveIsNotRevalidatedAfterRestart(t *testing.T) {
	app, _, comic := testApp(t)
	restarted, err := New(app.cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { restarted.Close() })
	if restarted.comicCovers.hashes != 0 {
		t.Fatalf("restart rehashed the unchanged archive %d times", restarted.comicCovers.hashes)
	}
	again, err := restarted.itemByID(comic.ID)
	if err != nil || again.SHA256 != comic.SHA256 {
		t.Fatal("restart changed the archive revision", err)
	}
	r := request(t, restarted, "GET", "/api/v1/items/"+comic.ID+"/pages/0", map[string]string{"Authorization": "Bearer secret"})
	if r.Code != 200 || restarted.comicCovers.hashes != 0 {
		t.Fatalf("first page after restart: status %d, %d hashes", r.Code, restarted.comicCovers.hashes)
	}
}
