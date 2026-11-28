package server

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeIllustrationTestPackage(t *testing.T, app *App, item Item) []byte {
	t.Helper()
	narration, err := app.loadNarration(item)
	if err != nil {
		t.Fatal(err)
	}
	image := []byte("test webp image bytes")
	sum := sha256.Sum256(image)
	manifest := bookIllustrationManifest{
		Version: 1, ItemID: item.ID, SourceSHA256: item.SHA256, AudioSHA256: narration.Audio.SHA256,
		AudioDuration: narration.Audio.DurationMS, Title: "Read Along illustrations",
		Images: []bookIllustration{{
			ID: "opening-scene", File: "opening.webp", MediaType: "image/webp", Size: int64(len(image)),
			SHA256: hex.EncodeToString(sum[:]), TimeMS: 100, ChapterIndex: 0, Alt: "A reader opens a book.",
		}},
	}
	directory := filepath.Join(app.illustrationRoot(), item.ID)
	if err = os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(directory, "opening.webp"), image, 0o600); err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(manifest)
	if err = os.WriteFile(filepath.Join(directory, "manifest.json"), data, 0o600); err != nil {
		t.Fatal(err)
	}
	return image
}

func TestBookIllustrationManifestAndAsset(t *testing.T) {
	app, item, _ := narrationTestApp(t)
	image := writeIllustrationTestPackage(t, app, item)
	headers := map[string]string{"Authorization": "Bearer secret"}
	manifest := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/illustrations", headers)
	if manifest.Code != http.StatusOK || manifest.Header().Get("ETag") == "" ||
		!strings.Contains(manifest.Body.String(), `"timeMs":100`) || !strings.Contains(manifest.Body.String(), `/illustrations/opening-scene`) {
		t.Fatalf("manifest status=%d etag=%q body=%s", manifest.Code, manifest.Header().Get("ETag"), manifest.Body.String())
	}
	conditional := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/illustrations", map[string]string{
		"Authorization": "Bearer secret", "If-None-Match": manifest.Header().Get("ETag"),
	})
	if conditional.Code != http.StatusNotModified {
		t.Fatalf("conditional status=%d", conditional.Code)
	}
	asset := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/illustrations/opening-scene", headers)
	if asset.Code != http.StatusOK || asset.Body.String() != string(image) || asset.Header().Get("ETag") == "" {
		t.Fatalf("asset status=%d body=%q", asset.Code, asset.Body.String())
	}
	anonymous := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/illustrations", nil)
	if anonymous.Code != http.StatusUnauthorized {
		t.Fatalf("anonymous status=%d", anonymous.Code)
	}
}

func TestBookIllustrationsRejectWrongAudio(t *testing.T) {
	app, item, _ := narrationTestApp(t)
	writeIllustrationTestPackage(t, app, item)
	path := filepath.Join(app.illustrationRoot(), item.ID, "manifest.json")
	var manifest bookIllustrationManifest
	data, _ := os.ReadFile(path)
	if err := json.Unmarshal(data, &manifest); err != nil {
		t.Fatal(err)
	}
	manifest.AudioSHA256 = strings.Repeat("0", 64)
	data, _ = json.Marshal(manifest)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	response := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/illustrations", map[string]string{"Authorization": "Bearer secret"})
	if response.Code != http.StatusNotFound {
		t.Fatalf("stale illustration status=%d body=%s", response.Code, response.Body.String())
	}
}
