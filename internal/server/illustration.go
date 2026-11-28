package server

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

const (
	maxIllustrationManifestBytes = 2 << 20
	maxIllustrations             = 10_000
	maxIllustrationBytes         = 32 << 20
	maxIllustrationPackageBytes  = 1 << 30
)

type bookIllustration struct {
	ID           string `json:"id"`
	File         string `json:"file"`
	MediaType    string `json:"mediaType"`
	Size         int64  `json:"size"`
	SHA256       string `json:"sha256"`
	TimeMS       int64  `json:"timeMs"`
	ChapterIndex int    `json:"chapterIndex"`
	Alt          string `json:"alt"`
	URL          string `json:"url,omitempty"`
	path         string
}

type bookIllustrationManifest struct {
	Version       int                `json:"version"`
	ItemID        string             `json:"itemId"`
	SourceSHA256  string             `json:"sourceSha256"`
	AudioSHA256   string             `json:"audioSha256"`
	AudioDuration int64              `json:"audioDurationMs"`
	Title         string             `json:"title"`
	Images        []bookIllustration `json:"images"`
	manifestETag  string
}

func (a *App) illustrationRoot() string {
	return filepath.Join(filepath.Dir(a.configSnapshot().Database), "illustrations")
}

func (a *App) loadBookIllustrations(item Item) (bookIllustrationManifest, error) {
	if item.Type != "book" || !configIDPattern.MatchString(item.ID) {
		return bookIllustrationManifest{}, os.ErrNotExist
	}
	narration, err := a.loadNarration(item)
	if err != nil {
		return bookIllustrationManifest{}, os.ErrNotExist
	}
	directory := filepath.Join(a.illustrationRoot(), item.ID)
	manifestPath := filepath.Join(directory, "manifest.json")
	info, err := os.Lstat(manifestPath)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxIllustrationManifestBytes {
		return bookIllustrationManifest{}, os.ErrNotExist
	}
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return bookIllustrationManifest{}, err
	}
	var manifest bookIllustrationManifest
	if err = json.Unmarshal(data, &manifest); err != nil {
		return bookIllustrationManifest{}, fmt.Errorf("decode illustration manifest: %w", err)
	}
	if err = validateBookIllustrations(manifest, item, narration); err != nil {
		return bookIllustrationManifest{}, err
	}
	resolvedDirectory, err := filepath.EvalSymlinks(directory)
	if err != nil {
		return bookIllustrationManifest{}, err
	}
	var packageBytes int64
	for index := range manifest.Images {
		image := &manifest.Images[index]
		resolved, resolveErr := filepath.EvalSymlinks(filepath.Join(directory, image.File))
		if resolveErr != nil || !pathWithin(resolvedDirectory, resolved) {
			return bookIllustrationManifest{}, os.ErrNotExist
		}
		assetInfo, statErr := os.Lstat(resolved)
		if statErr != nil || !assetInfo.Mode().IsRegular() || assetInfo.Size() != image.Size {
			return bookIllustrationManifest{}, os.ErrNotExist
		}
		packageBytes += image.Size
		if packageBytes > maxIllustrationPackageBytes {
			return bookIllustrationManifest{}, fmt.Errorf("illustration package is too large")
		}
		image.path = resolved
	}
	sum := sha256.Sum256(data)
	manifest.manifestETag = `"illustrations-` + hex.EncodeToString(sum[:12]) + `"`
	return manifest, nil
}

func validateBookIllustrations(manifest bookIllustrationManifest, item Item, narration narrationManifest) error {
	if manifest.Version != 1 || manifest.ItemID != item.ID || !strings.EqualFold(manifest.SourceSHA256, item.SHA256) ||
		!strings.EqualFold(manifest.AudioSHA256, narration.Audio.SHA256) || manifest.AudioDuration != narration.Audio.DurationMS {
		return fmt.Errorf("illustrations do not match current book narration")
	}
	if manifest.Title == "" || len(manifest.Title) > 500 || len(manifest.Images) == 0 || len(manifest.Images) > maxIllustrations {
		return fmt.Errorf("invalid illustration metadata")
	}
	chapters := make(map[int]bool, len(narration.Chapters))
	for _, chapter := range narration.Chapters {
		chapters[chapter.Index] = true
	}
	seenIDs := map[string]bool{}
	seenFiles := map[string]bool{}
	lastTime := int64(-1)
	for _, image := range manifest.Images {
		if !configIDPattern.MatchString(image.ID) || seenIDs[image.ID] || filepath.Base(image.File) != image.File ||
			strings.ContainsAny(image.File, `/\\`) || seenFiles[image.File] || image.Size <= 0 || image.Size > maxIllustrationBytes ||
			!syncHash.MatchString(image.SHA256) || len(image.Alt) == 0 || len(image.Alt) > 2_000 {
			return fmt.Errorf("invalid illustration asset")
		}
		if image.MediaType != "image/jpeg" && image.MediaType != "image/png" && image.MediaType != "image/webp" {
			return fmt.Errorf("unsupported illustration media type")
		}
		if image.TimeMS <= lastTime || image.TimeMS < 0 || image.TimeMS >= narration.Audio.DurationMS || !chapters[image.ChapterIndex] {
			return fmt.Errorf("invalid illustration timing")
		}
		seenIDs[image.ID], seenFiles[image.File] = true, true
		lastTime = image.TimeMS
	}
	return nil
}

func (a *App) illustrationRoutes(w http.ResponseWriter, r *http.Request, item Item, parts []string) bool {
	if len(parts) < 2 || parts[1] != "illustrations" {
		return false
	}
	manifest, err := a.loadBookIllustrations(item)
	if err != nil {
		http.NotFound(w, r)
		return true
	}
	if len(parts) == 2 {
		if r.Method != http.MethodGet {
			w.Header().Set("Allow", http.MethodGet)
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return true
		}
		if r.Header.Get("If-None-Match") == manifest.manifestETag {
			w.WriteHeader(http.StatusNotModified)
			return true
		}
		etag := manifest.manifestETag
		for index := range manifest.Images {
			manifest.Images[index].URL = baseURL(r) + "/api/v1/items/" + item.ID + "/illustrations/" + manifest.Images[index].ID
			manifest.Images[index].path = ""
		}
		manifest.manifestETag = ""
		w.Header().Set("ETag", etag)
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", manifest})
		return true
	}
	if len(parts) == 3 {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			w.Header().Set("Allow", "GET, HEAD")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return true
		}
		for _, image := range manifest.Images {
			if image.ID == parts[2] {
				a.serveFile(w, r, image.path, image.MediaType, `"sha256-`+image.SHA256+`"`)
				return true
			}
		}
	}
	http.NotFound(w, r)
	return true
}
