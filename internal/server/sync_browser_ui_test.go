package server

import (
	"archive/zip"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Real product pages, not a replacement dialog. All media is disposable.
func TestSyncBrowserUserPathsFixture(t *testing.T) {
	dir := os.Getenv("CLOUDSHELF_SYNC_UI_FIXTURE_DIR")
	if dir == "" {
		t.Skip("explicit browser UI fixture was not requested")
	}
	comics := filepath.Join(dir, "comics")
	if err := os.Mkdir(comics, 0700); err != nil {
		t.Fatal(err)
	}
	file, err := os.Create(filepath.Join(comics, "Fixture.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	archive := zip.NewWriter(file)
	for i, name := range []string{"01.png", "02.png", "03.png", "04.png"} {
		entry, err := archive.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		page := image.NewRGBA(image.Rect(0, 0, 160, 240))
		for y := 0; y < 240; y++ {
			for x := 0; x < 160; x++ {
				page.SetRGBA(x, y, color.RGBA{uint8(40 + i*45), uint8(x), uint8(y), 255})
			}
		}
		if err := png.Encode(entry, page); err != nil {
			t.Fatal(err)
		}
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	file.Close()
	a, err := New(Config{Database: filepath.Join(dir, "catalog.db"), Token: "test-only", FFprobePath: "/opt/homebrew/bin/ffprobe", Libraries: []LibraryConfig{
		{ID: "comic", Name: "Disposable comic", Type: "comic", Path: comics},
		{ID: "video", Name: "Disposable video", Type: "anime", Path: filepath.Join(dir, "video")},
	}, SaveSync: &SyncConfig{Directory: filepath.Join(dir, "private-sync"), MaxBytes: 1 << 20, MaxBlobBytes: 1 << 20, MaxRecords: 1000}})
	if err != nil {
		t.Fatal(err)
	}
	defer a.Close()
	done := make(chan bool, 1)
	mux := http.NewServeMux()
	mux.HandleFunc("/ui-fixture/boot", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		io.WriteString(w, "<!doctype html><title>Disposable browser fixture</title>")
	})
	mux.HandleFunc("/ui-fixture/done", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" {
			http.Error(w, "method", 405)
			return
		}
		body, err := io.ReadAll(io.LimitReader(r.Body, 16384))
		if err != nil {
			http.Error(w, "body", 400)
			return
		}
		var value struct {
			OK bool `json:"ok"`
		}
		if json.Unmarshal(body, &value) != nil {
			http.Error(w, "json", 400)
			return
		}
		if os.WriteFile(filepath.Join(dir, "ui-result.json"), body, 0600) != nil {
			http.Error(w, "write", 500)
			return
		}
		select {
		case done <- value.OK:
		default:
		}
		w.WriteHeader(204)
	})
	mux.HandleFunc("/ui-fixture/replace", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" {
			http.Error(w, "method", 405)
			return
		}
		f, err := os.OpenFile(filepath.Join(comics, "Fixture.cbz"), os.O_APPEND|os.O_WRONLY, 0600)
		if err != nil {
			http.Error(w, "file", 500)
			return
		}
		_, err = f.Write([]byte("disposable edition change"))
		f.Close()
		if err != nil {
			http.Error(w, "write", 500)
			return
		}
		a.scanAll()
		w.WriteHeader(204)
	})
	mux.Handle("/", a.Handler())
	ts := httptest.NewTLSServer(mux)
	defer ts.Close()
	pin := sha256.Sum256(ts.Certificate().RawSubjectPublicKeyInfo)
	endpoint, _ := json.Marshal(map[string]string{"url": ts.URL, "spki": base64.StdEncoding.EncodeToString(pin[:])})
	if err := os.WriteFile(filepath.Join(dir, "endpoint.json"), endpoint, 0600); err != nil {
		t.Fatal(err)
	}
	select {
	case ok := <-done:
		if !ok {
			t.Fatal("product browser assertions failed")
		}
	case <-time.After(150 * time.Second):
		t.Fatal("product browser fixture timed out")
	}
	rows, err := a.saves.db.Query("SELECT body FROM records ORDER BY revision")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var comicPages, videoPositions []float64
	for rows.Next() {
		var body []byte
		if err := rows.Scan(&body); err != nil {
			t.Fatal(err)
		}
		var r SyncRecord
		if err := json.Unmarshal(body, &r); err != nil {
			t.Fatal(err)
		}
		if r.Kind == "comic" {
			comicPages = append(comicPages, float64(r.Locator.Page))
		}
		if r.Kind == "video" {
			videoPositions = append(videoPositions, r.Locator.Position)
		}
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	backward := func(values []float64) bool {
		for i := 1; i < len(values); i++ {
			if values[i] < values[i-1] {
				return true
			}
		}
		return false
	}
	if !backward(comicPages) || !backward(videoPositions) {
		t.Fatalf("missing actual backward reader/playback writes: comic=%v video=%v", comicPages, videoPositions)
	}
	t.Logf("Verified actual product-page retained progress: comic=%v video=%v", comicPages, videoPositions)
}
