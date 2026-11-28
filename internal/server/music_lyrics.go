package server

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/dhowden/tag"
)

// Music lyrics come from a `<track basename>.lrc` sidecar beside the track or,
// failing that, from the unsynchronized lyrics tag embedded in the file (ID3v2
// USLT, Vorbis LYRICS, MP4 ©lyr). Either source is parsed as LRC: lines with
// `[mm:ss.xx]` tags are synced, anything else is plain text. The catalog item
// carries only the kind and source; the lyrics route serves the lines.
const (
	maxLyricsBytes = 1 << 20
	maxLyricsLines = 5000
)

type MusicLyricsSummary struct {
	Kind   string `json:"kind"`   // "synced" or "plain"
	Source string `json:"source"` // "sidecar" or "embedded"
}

type LyricsLine struct {
	TimeMs *int64 `json:"timeMs,omitempty"`
	Text   string `json:"text"`
}

type musicLyrics struct {
	Kind   string       `json:"kind"`
	Source string       `json:"source"`
	Lines  []LyricsLine `json:"lines"`
}

var (
	lrcTimeTag = regexp.MustCompile(`^\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]`)
	lrcMetaTag = regexp.MustCompile(`^\[([A-Za-z#][A-Za-z0-9_#-]*):(.*)\]$`)
	lrcWordTag = regexp.MustCompile(`<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>`)
)

// parseLRC turns LRC text into lines. When any line carries a time tag the
// result is synced: each tag yields one line, [offset:] is subtracted from the
// tag times as players do, and untagged text is dropped. Otherwise every
// non-empty line is a plain lyric line. Metadata tags such as [ar:] and [ti:]
// are never lyric lines.
func parseLRC(text string) ([]LyricsLine, bool) {
	text = strings.TrimPrefix(text, "\uFEFF")
	var timed, plain []LyricsLine
	var offset int64
	for _, raw := range strings.Split(text, "\n") {
		line := strings.TrimSpace(raw)
		if line == "" {
			continue
		}
		var times []int64
		rest := line
		for {
			match := lrcTimeTag.FindStringSubmatch(rest)
			if match == nil {
				break
			}
			if ms, ok := lrcTimestampMs(match[1], match[2]); ok {
				times = append(times, ms)
			}
			rest = rest[len(match[0]):]
		}
		if len(times) == 0 {
			if match := lrcMetaTag.FindStringSubmatch(line); match != nil {
				if strings.EqualFold(match[1], "offset") {
					if value, err := strconv.ParseInt(strings.TrimSpace(match[2]), 10, 64); err == nil {
						offset = value
					}
				}
				continue
			}
			if len(plain) < maxLyricsLines {
				plain = append(plain, LyricsLine{Text: line})
			}
			continue
		}
		value := strings.TrimSpace(lrcWordTag.ReplaceAllString(rest, ""))
		for _, ms := range times {
			if len(timed) >= maxLyricsLines {
				break
			}
			at := ms
			timed = append(timed, LyricsLine{TimeMs: &at, Text: value})
		}
	}
	if len(timed) == 0 {
		return plain, false
	}
	for _, line := range timed {
		*line.TimeMs = max(*line.TimeMs-offset, 0)
	}
	sort.SliceStable(timed, func(i, j int) bool { return *timed[i].TimeMs < *timed[j].TimeMs })
	return timed, true
}

func lrcTimestampMs(minutes, seconds string) (int64, bool) {
	m, err := strconv.ParseInt(minutes, 10, 64)
	if err != nil {
		return 0, false
	}
	whole, fraction := seconds, ""
	if index := strings.IndexAny(seconds, ".:"); index >= 0 {
		whole, fraction = seconds[:index], seconds[index+1:]
	}
	s, err := strconv.ParseInt(whole, 10, 64)
	if err != nil || s > 59 {
		return 0, false
	}
	ms := m*60_000 + s*1000
	if fraction != "" {
		value, err := strconv.ParseInt(fraction, 10, 64)
		if err != nil {
			return 0, false
		}
		switch len(fraction) {
		case 1:
			ms += value * 100
		case 2:
			ms += value * 10
		default:
			ms += value
		}
	}
	return ms, true
}

func lyricsFromText(text, source string) (musicLyrics, bool) {
	lines, synced := parseLRC(strings.ReplaceAll(text, "\r", ""))
	if len(lines) == 0 {
		return musicLyrics{}, false
	}
	kind := "plain"
	if synced {
		kind = "synced"
	}
	return musicLyrics{Kind: kind, Source: source, Lines: lines}, true
}

// musicLyricsSidecarPath returns the `.lrc` beside a track when it is a
// regular file of acceptable size, without following symlinks.
func musicLyricsSidecarPath(trackPath string) (string, bool) {
	path := strings.TrimSuffix(trackPath, filepath.Ext(trackPath)) + ".lrc"
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxLyricsBytes {
		return "", false
	}
	return path, true
}

func readSidecarLyrics(trackPath string) (musicLyrics, bool) {
	path, ok := musicLyricsSidecarPath(trackPath)
	if !ok {
		return musicLyrics{}, false
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return musicLyrics{}, false
	}
	return lyricsFromText(string(data), "sidecar")
}

// embeddedLyricsText reads the unsynchronized lyrics tag the tag library
// exposes. A malformed frame must not take the scan down with it.
func embeddedLyricsText(metadata tag.Metadata) (text string) {
	defer func() {
		if recover() != nil {
			text = ""
		}
	}()
	if metadata == nil {
		return ""
	}
	text = strings.TrimSpace(metadata.Lyrics())
	if len(text) > maxLyricsBytes {
		return ""
	}
	return text
}

// musicLyricsSummary is published on the catalog item at scan time. The
// sidecar wins over the embedded tag so a hand-written file can replace one.
func musicLyricsSummary(trackPath, embeddedText string) *MusicLyricsSummary {
	if lyrics, ok := readSidecarLyrics(trackPath); ok {
		return &MusicLyricsSummary{Kind: lyrics.Kind, Source: lyrics.Source}
	}
	if lyrics, ok := lyricsFromText(embeddedText, "embedded"); ok {
		return &MusicLyricsSummary{Kind: lyrics.Kind, Source: lyrics.Source}
	}
	return nil
}

// loadMusicLyrics reads the current lyrics for a track, or os.ErrNotExist.
func (a *App) loadMusicLyrics(item Item) (musicLyrics, error) {
	if item.Type != "music" || !a.safeLibraryFile(item.LibraryID, item.Path) {
		return musicLyrics{}, os.ErrNotExist
	}
	if path, ok := musicLyricsSidecarPath(item.Path); ok && a.safeLibraryFile(item.LibraryID, path) {
		if lyrics, ok := readSidecarLyrics(item.Path); ok {
			return lyrics, nil
		}
	}
	metadata, err := readMusicTags(item.Path)
	if err != nil {
		return musicLyrics{}, os.ErrNotExist
	}
	if lyrics, ok := lyricsFromText(embeddedLyricsText(metadata), "embedded"); ok {
		return lyrics, nil
	}
	return musicLyrics{}, os.ErrNotExist
}

func (a *App) musicLyricsRoutes(w http.ResponseWriter, r *http.Request, item Item, parts []string) bool {
	if len(parts) != 2 || parts[1] != "lyrics" {
		return false
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return true
	}
	lyrics, err := a.loadMusicLyrics(item)
	if err != nil {
		http.NotFound(w, r)
		return true
	}
	data, err := json.Marshal(lyrics)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return true
	}
	sum := sha256.Sum256(data)
	etag := `"lyrics-` + hex.EncodeToString(sum[:12]) + `"`
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return true
	}
	w.Header().Set("ETag", etag)
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", json.RawMessage(data)})
	return true
}
