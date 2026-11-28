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
	maxNarrationManifestBytes = 8 << 20
	maxNarrationWords         = 2_000_000
	maxNarrationChapters      = 10_000
)

type narrationProvenance struct {
	Kind              string  `json:"kind"`
	SourceURL         string  `json:"sourceUrl,omitempty"`
	AlignmentProvider string  `json:"alignmentProvider,omitempty"`
	AlignmentLoss     float64 `json:"alignmentLoss,omitempty"`
}

type narrationAudio struct {
	File       string `json:"file"`
	MediaType  string `json:"mediaType"`
	Size       int64  `json:"size"`
	SHA256     string `json:"sha256"`
	DurationMS int64  `json:"durationMs"`
	URL        string `json:"url,omitempty"`
}

type narrationChapter struct {
	Index        int     `json:"index"`
	Href         string  `json:"href"`
	Title        string  `json:"title"`
	WordStartsMS []int64 `json:"wordStartsMs"`
	WordEndsMS   []int64 `json:"wordEndsMs"`
	SentenceEnds []int   `json:"sentenceEnds"`
}

type narrationQuality struct {
	WordCount             int     `json:"wordCount"`
	LossWarningThreshold  float64 `json:"lossWarningThreshold,omitempty"`
	WordsAboveLossWarning int     `json:"wordsAboveLossWarning,omitempty"`
}

type narrationManifest struct {
	Version      int                 `json:"version"`
	ItemID       string              `json:"itemId"`
	SourceSHA256 string              `json:"sourceSha256"`
	Title        string              `json:"title"`
	Narrator     string              `json:"narrator"`
	Provenance   narrationProvenance `json:"provenance"`
	Audio        narrationAudio      `json:"audio"`
	Chapters     []narrationChapter  `json:"chapters"`
	Quality      narrationQuality    `json:"quality"`
	manifestETag string
	manifestPath string
	audioPath    string
}

func (a *App) narrationRoot() string {
	return filepath.Join(filepath.Dir(a.configSnapshot().Database), "narrations")
}

func (a *App) loadNarration(item Item) (narrationManifest, error) {
	if item.Type != "book" || !configIDPattern.MatchString(item.ID) {
		return narrationManifest{}, os.ErrNotExist
	}
	directory := filepath.Join(a.narrationRoot(), item.ID)
	manifestPath := filepath.Join(directory, "manifest.json")
	info, err := os.Lstat(manifestPath)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxNarrationManifestBytes {
		return narrationManifest{}, os.ErrNotExist
	}
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return narrationManifest{}, err
	}
	var manifest narrationManifest
	if err = json.Unmarshal(data, &manifest); err != nil {
		return narrationManifest{}, fmt.Errorf("decode narration manifest: %w", err)
	}
	if err = validateNarrationManifest(manifest, item); err != nil {
		return narrationManifest{}, err
	}
	audioPath := filepath.Join(directory, manifest.Audio.File)
	resolvedDirectory, err := filepath.EvalSymlinks(directory)
	if err != nil {
		return narrationManifest{}, err
	}
	resolvedAudio, err := filepath.EvalSymlinks(audioPath)
	if err != nil || !pathWithin(resolvedDirectory, resolvedAudio) {
		return narrationManifest{}, os.ErrNotExist
	}
	audioInfo, err := os.Lstat(resolvedAudio)
	if err != nil || !audioInfo.Mode().IsRegular() || audioInfo.Size() != manifest.Audio.Size {
		return narrationManifest{}, os.ErrNotExist
	}
	sum := sha256.Sum256(data)
	manifest.manifestETag = `"narration-` + hex.EncodeToString(sum[:12]) + `"`
	manifest.manifestPath = manifestPath
	manifest.audioPath = resolvedAudio
	return manifest, nil
}

func validateNarrationManifest(manifest narrationManifest, item Item) error {
	if manifest.Version != 1 || manifest.ItemID != item.ID || !strings.EqualFold(manifest.SourceSHA256, item.SHA256) {
		return fmt.Errorf("narration does not match current book revision")
	}
	if manifest.Title == "" || len(manifest.Title) > 500 || len(manifest.Narrator) > 500 || len(manifest.Chapters) == 0 || len(manifest.Chapters) > maxNarrationChapters {
		return fmt.Errorf("invalid narration metadata")
	}
	if filepath.Base(manifest.Audio.File) != manifest.Audio.File || strings.ContainsAny(manifest.Audio.File, `/\\`) || manifest.Audio.MediaType != "audio/mp4" && manifest.Audio.MediaType != "audio/mpeg" || manifest.Audio.Size <= 0 || manifest.Audio.DurationMS <= 0 || !syncHash.MatchString(manifest.Audio.SHA256) {
		return fmt.Errorf("invalid narration audio")
	}
	words := 0
	lastTime := int64(0)
	seenIndexes := map[int]bool{}
	seenHrefs := map[string]bool{}
	for _, chapter := range manifest.Chapters {
		if chapter.Index < 0 || seenIndexes[chapter.Index] || chapter.Href == "" || len(chapter.Href) > 4096 || strings.HasPrefix(chapter.Href, "/") || strings.Contains(chapter.Href, "\\") || strings.ContainsAny(chapter.Href, "\x00\r\n") || seenHrefs[chapter.Href] {
			return fmt.Errorf("invalid narration chapter")
		}
		clean := filepath.ToSlash(filepath.Clean(chapter.Href))
		if clean == ".." || strings.HasPrefix(clean, "../") || clean != chapter.Href {
			return fmt.Errorf("invalid narration chapter path")
		}
		seenIndexes[chapter.Index], seenHrefs[chapter.Href] = true, true
		if len(chapter.WordStartsMS) != len(chapter.WordEndsMS) {
			return fmt.Errorf("narration word timing length mismatch")
		}
		for index := range chapter.WordStartsMS {
			start, end := chapter.WordStartsMS[index], chapter.WordEndsMS[index]
			if start < lastTime || end < start || end > manifest.Audio.DurationMS {
				return fmt.Errorf("invalid narration word timing")
			}
			lastTime = start
		}
		previousSentence := -1
		for _, end := range chapter.SentenceEnds {
			if end <= previousSentence || end < 0 || end >= len(chapter.WordStartsMS) {
				return fmt.Errorf("invalid narration sentence timing")
			}
			previousSentence = end
		}
		words += len(chapter.WordStartsMS)
		if words > maxNarrationWords {
			return fmt.Errorf("narration has too many words")
		}
	}
	if manifest.Quality.WordCount != 0 && manifest.Quality.WordCount != words {
		return fmt.Errorf("narration word count mismatch")
	}
	return nil
}

func (a *App) attachNarration(item *Item) {
	manifest, err := a.loadNarration(*item)
	if err != nil {
		return
	}
	file := ItemFile{
		ID:           "narration-" + manifest.Audio.SHA256[:24],
		Role:         "narration",
		Order:        len(item.Files),
		RelativePath: "narrations/" + item.ID + "/" + manifest.Audio.File,
		Name:         manifest.Audio.File,
		MediaType:    manifest.Audio.MediaType,
		Size:         manifest.Audio.Size,
		MTime:        0,
		SHA256:       manifest.Audio.SHA256,
		ETag:         `"sha256-` + manifest.Audio.SHA256 + `"`,
		ContentURL:   "/api/v1/items/" + item.ID + "/narration/audio",
		Path:         manifest.audioPath,
	}
	if info, statErr := os.Stat(manifest.audioPath); statErr == nil {
		file.MTime = info.ModTime().Unix()
	}
	item.Files = append(item.Files, file)
}

func (a *App) narrationRoutes(w http.ResponseWriter, r *http.Request, item Item, parts []string) bool {
	if len(parts) < 2 || parts[1] != "narration" {
		return false
	}
	manifest, err := a.loadNarration(item)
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
		manifest.Audio.URL = baseURL(r) + "/api/v1/items/" + item.ID + "/narration/audio"
		manifest.manifestETag, manifest.manifestPath, manifest.audioPath = "", "", ""
		w.Header().Set("ETag", etag)
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", manifest})
		return true
	}
	if len(parts) == 3 && parts[2] == "audio" {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			w.Header().Set("Allow", "GET, HEAD")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return true
		}
		a.serveFile(w, r, manifest.audioPath, manifest.Audio.MediaType, `"sha256-`+manifest.Audio.SHA256+`"`)
		return true
	}
	http.NotFound(w, r)
	return true
}
