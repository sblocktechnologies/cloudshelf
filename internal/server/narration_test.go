package server

import (
	"archive/zip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func narrationTestApp(t *testing.T) (*App, Item, []byte) {
	t.Helper()
	root := t.TempDir()
	books := filepath.Join(root, "books")
	if err := os.MkdirAll(books, 0o755); err != nil {
		t.Fatal(err)
	}
	epubPath := filepath.Join(books, "Read Along.epub")
	file, err := os.Create(epubPath)
	if err != nil {
		t.Fatal(err)
	}
	writer := zip.NewWriter(file)
	entries := map[string]string{
		"META-INF/container.xml": `<container><rootfiles><rootfile full-path="OPS/content.opf"/></rootfiles></container>`,
		"OPS/content.opf":        `<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:title>Read Along</dc:title><dc:creator>Narrator</dc:creator></metadata><manifest><item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="chapter"/></spine></package>`,
		"OPS/chapter.xhtml":      `<html xmlns="http://www.w3.org/1999/xhtml"><body><h1>Chapter</h1><p>Hello world.</p></body></html>`,
	}
	for name, value := range entries {
		entry, createErr := writer.Create(name)
		if createErr != nil {
			t.Fatal(createErr)
		}
		if _, createErr = entry.Write([]byte(value)); createErr != nil {
			t.Fatal(createErr)
		}
	}
	if err = writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err = file.Close(); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Token: "secret", Libraries: []LibraryConfig{{ID: "books", Name: "Books", Type: "book", Path: books}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	item, err := app.itemByID(stableID("books", "Read Along.epub"))
	if err != nil {
		t.Fatal(err)
	}
	audio := []byte("narrated audio bytes")
	audioSum := sha256.Sum256(audio)
	manifest := narrationManifest{
		Version: 1, ItemID: item.ID, SourceSHA256: item.SHA256, Title: "Read Along", Narrator: "Test Reader",
		Provenance: narrationProvenance{Kind: "imported", SourceURL: "https://example.test/audio"},
		Audio:      narrationAudio{File: "source.m4b", MediaType: "audio/mp4", Size: int64(len(audio)), SHA256: hex.EncodeToString(audioSum[:]), DurationMS: 1200},
		Chapters:   []narrationChapter{{Index: 0, Href: "chapter.xhtml", Title: "Chapter", WordStartsMS: []int64{100, 600}, WordEndsMS: []int64{500, 1100}, SentenceEnds: []int{1}}},
		Quality:    narrationQuality{WordCount: 2},
	}
	directory := filepath.Join(root, "narrations", item.ID)
	if err = os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(directory, "source.m4b"), audio, 0o600); err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(manifest)
	if err = os.WriteFile(filepath.Join(directory, "manifest.json"), data, 0o600); err != nil {
		t.Fatal(err)
	}
	item, err = app.itemByID(item.ID)
	if err != nil {
		t.Fatal(err)
	}
	return app, item, audio
}

func TestBookNarrationCatalogManifestAndRange(t *testing.T) {
	app, item, audio := narrationTestApp(t)
	if len(item.Files) != 2 || item.Files[1].Role != "narration" || !strings.HasSuffix(item.Files[1].ContentURL, "/narration/audio") {
		t.Fatalf("narration was not attached: %#v", item.Files)
	}
	headers := map[string]string{"Authorization": "Bearer secret"}
	catalog := request(t, app, http.MethodGet, "/api/v1/libraries/books/items", headers)
	if catalog.Code != http.StatusOK || !strings.Contains(catalog.Body.String(), `"role":"narration"`) || !strings.Contains(catalog.Body.String(), `/narration/audio`) {
		t.Fatalf("catalog status=%d body=%s", catalog.Code, catalog.Body.String())
	}
	manifest := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/narration", headers)
	if manifest.Code != http.StatusOK || manifest.Header().Get("ETag") == "" || !strings.Contains(manifest.Body.String(), `"wordStartsMs":[100,600]`) || !strings.Contains(manifest.Body.String(), `/narration/audio`) {
		t.Fatalf("manifest status=%d etag=%q body=%s", manifest.Code, manifest.Header().Get("ETag"), manifest.Body.String())
	}
	conditional := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/narration", map[string]string{"Authorization": "Bearer secret", "If-None-Match": manifest.Header().Get("ETag")})
	if conditional.Code != http.StatusNotModified {
		t.Fatalf("conditional manifest status=%d", conditional.Code)
	}
	ranged := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/narration/audio", map[string]string{"Authorization": "Bearer secret", "Range": "bytes=0-7"})
	if ranged.Code != http.StatusPartialContent || ranged.Body.String() != string(audio[:8]) {
		t.Fatalf("audio range status=%d body=%q", ranged.Code, ranged.Body.String())
	}
	canonical := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/files/"+item.Files[1].ID+"/content", map[string]string{"Authorization": "Bearer secret", "Range": "bytes=0-7"})
	if canonical.Code != http.StatusPartialContent || canonical.Body.String() != string(audio[:8]) {
		t.Fatalf("canonical narration range status=%d body=%q", canonical.Code, canonical.Body.String())
	}
}

func TestBookNarrationRejectsWrongBookRevision(t *testing.T) {
	app, item, _ := narrationTestApp(t)
	path := filepath.Join(app.narrationRoot(), item.ID, "manifest.json")
	var manifest narrationManifest
	data, _ := os.ReadFile(path)
	if err := json.Unmarshal(data, &manifest); err != nil {
		t.Fatal(err)
	}
	manifest.SourceSHA256 = strings.Repeat("0", 64)
	data, _ = json.Marshal(manifest)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	current, err := app.itemByID(item.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(current.Files) != 1 {
		t.Fatalf("stale narration remained attached: %#v", current.Files)
	}
	response := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/narration", map[string]string{"Authorization": "Bearer secret"})
	if response.Code != http.StatusNotFound {
		t.Fatalf("stale narration status=%d", response.Code)
	}
}
