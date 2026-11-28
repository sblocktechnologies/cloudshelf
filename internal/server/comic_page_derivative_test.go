package server

import (
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestComicPageDerivativeIsCachedAndFallsBack(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	app, _, comic := testApp(t)
	root := t.TempDir()
	count := filepath.Join(root, "count")
	tool := filepath.Join(root, "fake-ffmpeg")
	// Writes a fixed JPEG-ish body to the last argument and counts runs.
	script := "#!/bin/sh\necho run >> '" + count + "'\nfor last; do :; done\nprintf 'JPEGDATA' > \"$last\"\n"
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	manager, err := newHLSManager(Config{FFmpegPath: tool, TranscodeCache: filepath.Join(root, "cache", "video-hls"), TranscodeMaxConcurrent: 1, TranscodeTimeoutSeconds: 10, TranscodeCacheMaxBytes: 1 << 20, TranscodeCacheMaxAgeHours: 1})
	if err != nil {
		t.Fatal(err)
	}
	app.hls = manager
	auth := map[string]string{"Authorization": "Bearer secret"}
	url := "/api/v1/items/" + comic.ID + "/pages/1?documentSha256=" + comic.SHA256 + "&maxEdge=2000"
	first := request(t, app, http.MethodGet, url, auth)
	if first.Code != 200 || first.Header().Get("Content-Type") != "image/jpeg" || first.Body.String() != "JPEGDATA" || !strings.HasSuffix(first.Header().Get("ETag"), `-e2048"`) {
		t.Fatalf("derivative=%d %q %q %q", first.Code, first.Header().Get("Content-Type"), first.Body.String(), first.Header().Get("ETag"))
	}
	second := request(t, app, http.MethodGet, url, auth)
	runs, _ := os.ReadFile(count)
	if second.Code != 200 || strings.Count(string(runs), "run") != 1 {
		t.Fatalf("cache not reused: runs=%q", runs)
	}
	if _, err := os.Stat(filepath.Join(root, "cache", "comic-pages", comic.SHA256, "1-2048.jpg")); err != nil {
		t.Fatal(err)
	}
	conditional := request(t, app, http.MethodGet, url, map[string]string{"Authorization": "Bearer secret", "If-None-Match": first.Header().Get("ETag")})
	if conditional.Code != http.StatusNotModified {
		t.Fatalf("conditional=%d", conditional.Code)
	}
	// Without maxEdge the original is served unchanged.
	original := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages/1?documentSha256="+comic.SHA256, auth)
	if original.Code != 200 || original.Header().Get("Content-Type") != "image/png" || original.Body.String() != "002.png" {
		t.Fatalf("original=%d %q", original.Code, original.Body.String())
	}
	// A failing converter falls back to the original page.
	if err := os.WriteFile(tool, []byte("#!/bin/sh\nexit 1\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	fallback := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages/2?documentSha256="+comic.SHA256+"&maxEdge=1200", auth)
	if fallback.Code != 200 || fallback.Header().Get("Content-Type") != "image/png" {
		t.Fatalf("fallback=%d %q", fallback.Code, fallback.Header().Get("Content-Type"))
	}
}

func TestPruneComicPageCacheRemovesOldestFirst(t *testing.T) {
	dir := t.TempDir()
	write := func(name string, size int, age time.Duration) string {
		path := filepath.Join(dir, "sha", name)
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, make([]byte, size), 0o600); err != nil {
			t.Fatal(err)
		}
		when := time.Now().Add(-age)
		if err := os.Chtimes(path, when, when); err != nil {
			t.Fatal(err)
		}
		return path
	}
	oldest := write("1-2048.jpg", 100, 3*time.Hour)
	middle := write("2-2048.jpg", 100, 2*time.Hour)
	newest := write("3-2048.jpg", 100, time.Hour)
	partial := write("4-2048.jpg.tmp.jpg", 500, 4*time.Hour)
	removed, err := pruneComicPageCache(dir, 150)
	if err != nil || removed != 2 {
		t.Fatalf("removed=%d err=%v", removed, err)
	}
	for path, want := range map[string]bool{oldest: false, middle: false, newest: true, partial: true} {
		if _, err := os.Stat(path); (err == nil) != want {
			t.Errorf("%s exists=%v want %v", filepath.Base(path), err == nil, want)
		}
	}
}
