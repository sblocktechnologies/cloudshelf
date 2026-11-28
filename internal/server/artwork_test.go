package server

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestArtworkURLsVersionImagesNotGameFiles(t *testing.T) {
	app, game, _ := testApp(t)
	cover := filepath.Join(filepath.Dir(game.Path), "cover.png")
	spine := filepath.Join(filepath.Dir(game.Path), "spine.png")
	for _, path := range []string{cover, spine} {
		if err := os.WriteFile(path, []byte("old image"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	assets, _ := json.Marshal(map[string][]string{"cover": {cover}, "spine": {spine}})
	if _, err := app.db.Exec("UPDATE items SET assets_json=? WHERE id=?", string(assets), game.ID); err != nil {
		t.Fatal(err)
	}
	readItem := func() Item {
		t.Helper()
		item, err := app.itemByID(game.ID)
		if err != nil {
			t.Fatal(err)
		}
		return item
	}
	before := readItem()
	coverURL, spineURL := before.Assets["cover"][0], before.Assets["spine"][0]
	if !strings.Contains(coverURL, "?artworkRevision=") || strings.Contains(coverURL, cover) {
		t.Fatalf("invalid public artwork URL: %q", coverURL)
	}
	if readItem().Assets["cover"][0] != coverURL {
		t.Fatal("unchanged artwork acquired another cache identity")
	}
	if _, err := app.db.Exec("UPDATE item_files SET sha256=? WHERE item_id=?", strings.Repeat("b", 64), game.ID); err != nil {
		t.Fatal(err)
	}
	before = readItem()
	if before.Assets["cover"][0] != coverURL {
		t.Fatal("changing the game checksum invalidated its artwork")
	}
	headers := map[string]string{"Authorization": "Bearer secret"}
	if got := request(t, app, "GET", coverURL, nil); got.Code != http.StatusUnauthorized {
		t.Fatalf("versioned artwork bypassed authentication: %d", got.Code)
	}
	first := request(t, app, "GET", coverURL, headers)
	if first.Code != http.StatusOK || first.Body.String() != "old image" || !strings.Contains(first.Header().Get("Cache-Control"), "immutable") {
		t.Fatalf("versioned artwork response: %d %v", first.Code, first.Header())
	}
	info, err := os.Stat(cover)
	if err != nil {
		t.Fatal(err)
	}
	// Same size and, on Mac/Linux, restored mtime. The change identity still
	// detects replacement without rehashing images or rescanning game files.
	if err := os.WriteFile(cover, []byte("new image"), 0600); err != nil {
		t.Fatal(err)
	}
	mtime := info.ModTime().Add(time.Second)
	if runtime.GOOS == "darwin" || runtime.GOOS == "linux" {
		mtime = info.ModTime()
	}
	if err := os.Chtimes(cover, mtime, mtime); err != nil {
		t.Fatal(err)
	}
	after := readItem()
	if after.Assets["cover"][0] == coverURL || after.Assets["spine"][0] != spineURL {
		t.Fatal("replacement must invalidate only the changed image")
	}
	beforeRevision, _ := catalogRevision(libraryDTO{ID: game.LibraryID}, []Item{before})
	afterRevision, _ := catalogRevision(libraryDTO{ID: game.LibraryID}, []Item{after})
	if beforeRevision == afterRevision {
		t.Fatal("catalog revision missed the artwork change")
	}
	headers["If-None-Match"] = first.Header().Get("ETag")
	stale := request(t, app, "GET", coverURL, headers)
	if stale.Code != http.StatusConflict || stale.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("old identity accepted replacement bytes: %d", stale.Code)
	}
	fresh := request(t, app, "GET", after.Assets["cover"][0], headers)
	if fresh.Code != http.StatusOK || fresh.Body.String() != "new image" {
		t.Fatalf("replacement artwork: %d %q", fresh.Code, fresh.Body.String())
	}
	legacy := request(t, app, "GET", strings.Split(coverURL, "?")[0], headers)
	if legacy.Code != http.StatusOK || legacy.Header().Get("Cache-Control") != "private, no-cache" {
		t.Fatalf("legacy URL did not remain usable: %d", legacy.Code)
	}
}

func TestComicArtworkRevisionRejectsStaleURLs(t *testing.T) {
	app, _, comic := testApp(t)
	url := comic.Assets["cover"][0]
	headers := map[string]string{"Authorization": "Bearer secret"}
	first := request(t, app, "GET", url, headers)
	if first.Code != http.StatusOK || !strings.Contains(first.Header().Get("Cache-Control"), "immutable") {
		t.Fatalf("versioned comic cover failed: %d", first.Code)
	}
	headers["If-None-Match"] = first.Header().Get("ETag")
	if got := request(t, app, "GET", url, headers); got.Code != http.StatusNotModified {
		t.Fatalf("unchanged version conditional request: %d", got.Code)
	}
	stale := strings.Split(url, "?")[0] + "?artworkRevision=" + strings.Repeat("0", 32)
	if got := request(t, app, "GET", stale, headers); got.Code != http.StatusConflict {
		t.Fatalf("stale comic revision accepted: %d", got.Code)
	}
}

func TestNotebookArtworkIgnoresPageAndMetadataRevision(t *testing.T) {
	path := filepath.Join(t.TempDir(), "cover.png")
	if err := os.WriteFile(path, []byte("cover"), 0600); err != nil {
		t.Fatal(err)
	}
	notebook := notebookRecord{ID: "notebook", CoverImagePath: path, Revision: 1}
	first := notebookItem(notebook).Assets["cover"][0]
	notebook.Revision++
	notebook.Title = "New title"
	if notebookItem(notebook).Assets["cover"][0] != first {
		t.Fatal("notebook content invalidated unchanged cover")
	}
	if err := os.WriteFile(path, []byte("replacement cover"), 0600); err != nil {
		t.Fatal(err)
	}
	if notebookItem(notebook).Assets["cover"][0] == first {
		t.Fatal("notebook cover replacement retained old identity")
	}
}
