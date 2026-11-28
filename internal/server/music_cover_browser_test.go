package server

import (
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

// Serves the real music page over a disposable library for
// tools/music-covers-browser.sh. Covers are <img> requests, so they reach the
// API only through the service worker's bearer token.
func TestMusicCoverBrowserFixture(t *testing.T) {
	dir := os.Getenv("CLOUDSHELF_MUSIC_COVER_FIXTURE_DIR")
	if dir == "" {
		t.Skip("music cover browser fixture was not requested")
	}
	album := filepath.Join(dir, "music", "Fixture Artist", "Fixture Album")
	if err := os.MkdirAll(album, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(album, "01 track.mp3"), taggedMP3(), 0o600); err != nil {
		t.Fatal(err)
	}
	cover := image.NewRGBA(image.Rect(0, 0, 64, 64))
	for y := 0; y < 64; y++ {
		for x := 0; x < 64; x++ {
			cover.SetRGBA(x, y, color.RGBA{uint8(x * 4), 90, uint8(y * 4), 255})
		}
	}
	file, err := os.Create(filepath.Join(album, "cover.png"))
	if err != nil {
		t.Fatal(err)
	}
	if err := png.Encode(file, cover); err != nil {
		t.Fatal(err)
	}
	file.Close()
	a, err := New(Config{Database: filepath.Join(dir, "catalog.db"), Token: "test-only", Libraries: []LibraryConfig{
		{ID: "music", Name: "Disposable music", Type: "music", Path: filepath.Join(dir, "music")},
	}})
	if err != nil {
		t.Fatal(err)
	}
	defer a.Close()
	done := make(chan bool, 1)
	mux := http.NewServeMux()
	mux.HandleFunc("/cover-fixture/boot", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		io.WriteString(w, "<!doctype html><title>Disposable browser fixture</title>")
	})
	mux.HandleFunc("/cover-fixture/done", func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(io.LimitReader(r.Body, 16384))
		if r.Method != "POST" || err != nil {
			http.Error(w, "bad request", 400)
			return
		}
		var value struct {
			OK bool `json:"ok"`
		}
		json.Unmarshal(body, &value)
		if os.WriteFile(filepath.Join(dir, "cover-result.json"), body, 0o600) != nil {
			http.Error(w, "write", 500)
			return
		}
		select {
		case done <- value.OK:
		default:
		}
		w.WriteHeader(204)
	})
	mux.Handle("/", a.Handler())
	ts := httptest.NewTLSServer(mux)
	defer ts.Close()
	pin := sha256.Sum256(ts.Certificate().RawSubjectPublicKeyInfo)
	endpoint, _ := json.Marshal(map[string]string{"url": ts.URL, "spki": base64.StdEncoding.EncodeToString(pin[:])})
	if err := os.WriteFile(filepath.Join(dir, "endpoint.json"), endpoint, 0o600); err != nil {
		t.Fatal(err)
	}
	select {
	case ok := <-done:
		if !ok {
			t.Fatal("music cover browser assertions failed")
		}
	case <-time.After(90 * time.Second):
		t.Fatal("music cover browser fixture timed out")
	}
}
