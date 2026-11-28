package server

import (
	"bytes"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

func timesOf(lines []LyricsLine) []int64 {
	result := make([]int64, 0, len(lines))
	for _, line := range lines {
		if line.TimeMs == nil {
			result = append(result, -1)
		} else {
			result = append(result, *line.TimeMs)
		}
	}
	return result
}

func textsOf(lines []LyricsLine) []string {
	result := make([]string, 0, len(lines))
	for _, line := range lines {
		result = append(result, line.Text)
	}
	return result
}

func equalInt64(a, b []int64) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func equalStrings(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func TestParseLRCTimingTagsAndOffset(t *testing.T) {
	synced, isSynced := parseLRC("\uFEFF[ar:Artist]\r\n[ti:Title]\r\n[length: 03:20]\r\n[00:12.34]First line\r\n[00:01.5]Early\r\n[01:02:789]Colon fraction\r\n[00:20.123]Millis\r\n")
	if !isSynced {
		t.Fatal("expected synced lyrics")
	}
	if !equalInt64(timesOf(synced), []int64{1500, 12340, 20123, 62789}) || !equalStrings(textsOf(synced), []string{"Early", "First line", "Millis", "Colon fraction"}) {
		t.Fatalf("times=%v texts=%q", timesOf(synced), textsOf(synced))
	}

	multi, _ := parseLRC("[00:05.00][00:15.00]Chorus\n[00:10.00]Verse\n")
	if !equalInt64(timesOf(multi), []int64{5000, 10000, 15000}) || !equalStrings(textsOf(multi), []string{"Chorus", "Verse", "Chorus"}) {
		t.Fatalf("multi-tag times=%v texts=%q", timesOf(multi), textsOf(multi))
	}

	offset, _ := parseLRC("[00:00.20]Clamped\n[offset:+500]\n[00:02.00]Shifted\n")
	if !equalInt64(timesOf(offset), []int64{0, 1500}) {
		t.Fatalf("offset times=%v", timesOf(offset))
	}
	negative, _ := parseLRC("[offset:-250]\n[00:02.00]Later\n")
	if !equalInt64(timesOf(negative), []int64{2250}) {
		t.Fatalf("negative offset times=%v", timesOf(negative))
	}

	enhanced, _ := parseLRC("[00:01.00]<00:01.00>Word <00:01.50>by <00:02.00>word\n")
	if len(enhanced) != 1 || enhanced[0].Text != "Word by word" {
		t.Fatalf("enhanced lrc=%+v", enhanced)
	}
}

func TestParseLRCMalformedAndPlainLines(t *testing.T) {
	synced, isSynced := parseLRC("[00:01.00]Good\n[99:99.99]Bad seconds\n[xx:yy.zz]Bad digits\n[00:0\nStray credit line\n[00:03.00]\n[00:02.00]Also good\n")
	if !isSynced || !equalInt64(timesOf(synced), []int64{1000, 2000, 3000}) || !equalStrings(textsOf(synced), []string{"Good", "Also good", ""}) {
		t.Fatalf("malformed handling times=%v texts=%q", timesOf(synced), textsOf(synced))
	}

	plain, isSynced := parseLRC("[ar:Artist]\nVerse one\n\n  Verse two  \n[by:someone]\nVerse three\n")
	if isSynced || !equalStrings(textsOf(plain), []string{"Verse one", "Verse two", "Verse three"}) || !equalInt64(timesOf(plain), []int64{-1, -1, -1}) {
		t.Fatalf("plain lyrics=%+v synced=%v", plain, isSynced)
	}

	if none, _ := parseLRC("[ar:Artist]\n[ti:Title]\n\n"); len(none) != 0 {
		t.Fatalf("metadata-only file produced lines %+v", none)
	}
	if none, _ := parseLRC(""); len(none) != 0 {
		t.Fatalf("empty file produced lines %+v", none)
	}
	if lyrics, ok := lyricsFromText("[00:01.00]Line\r\n", "embedded"); !ok || lyrics.Kind != "synced" || lyrics.Source != "embedded" || len(lyrics.Lines) != 1 {
		t.Fatalf("lyricsFromText=%+v ok=%v", lyrics, ok)
	}
}

func taggedMP3WithLyrics(lyrics string) []byte {
	body := bytes.Join([][]byte{
		id3Frame("TIT2", id3Text("Lyric Track")),
		id3Frame("TPE1", id3Text("Track Artist")),
		id3Frame("TALB", id3Text("Tagged Album")),
		id3Frame("USLT", append([]byte("\x03eng\x00"), []byte(lyrics)...)),
	}, nil)
	header := append([]byte("ID3\x03\x00\x00"), synchsafe(len(body))...)
	data := append(header, body...)
	frame := make([]byte, 417)
	copy(frame, []byte{0xff, 0xfb, 0x90, 0x64})
	for range 100 {
		data = append(data, frame...)
	}
	return data
}

func TestMusicLyricsRouteAndCatalogSummary(t *testing.T) {
	root := t.TempDir()
	library := filepath.Join(root, "music")
	games := filepath.Join(root, "games", "gba")
	album := filepath.Join(library, "Artist", "Album")
	if err := os.MkdirAll(album, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(games, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(games, "Game.gba"), []byte("rom-data"), 0o644); err != nil {
		t.Fatal(err)
	}
	sidecarTrack := filepath.Join(album, "01 sidecar.mp3")
	embeddedTrack := filepath.Join(album, "02 embedded.mp3")
	bareTrack := filepath.Join(album, "03 bare.mp3")
	// The sidecar track also carries embedded lyrics, which the .lrc file must win over.
	if err := os.WriteFile(sidecarTrack, taggedMP3WithLyrics("Embedded text that loses"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(album, "01 sidecar.lrc"), []byte("[ti:Song]\n[offset:+1000]\n[00:03.00]Second\n[00:02.00]First\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(embeddedTrack, taggedMP3WithLyrics("Embedded one\r\nEmbedded two"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(bareTrack, taggedMP3(), 0o644); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Token: "secret", Libraries: []LibraryConfig{
		{ID: "music", Name: "Music", Type: "music", Path: library},
		{ID: "games", Name: "Games", Type: "game", Path: filepath.Join(root, "games")},
	}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	headers := map[string]string{"Authorization": "Bearer secret"}

	sidecar, err := app.itemByID(stableID("music", "Artist/Album/01 sidecar.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	if s := sidecar.Media.Music.Lyrics; s == nil || s.Kind != "synced" || s.Source != "sidecar" {
		t.Fatalf("sidecar summary=%+v", s)
	}
	embedded, err := app.itemByID(stableID("music", "Artist/Album/02 embedded.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	if s := embedded.Media.Music.Lyrics; s == nil || s.Kind != "plain" || s.Source != "embedded" {
		t.Fatalf("embedded summary=%+v", s)
	}
	bare, err := app.itemByID(stableID("music", "Artist/Album/03 bare.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	if bare.Media.Music.Lyrics != nil {
		t.Fatalf("bare track summary=%+v", bare.Media.Music.Lyrics)
	}

	if response := request(t, app, http.MethodGet, "/api/v1/items/"+sidecar.ID+"/lyrics", nil); response.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated lyrics status=%d", response.Code)
	}
	response := request(t, app, http.MethodGet, "/api/v1/items/"+sidecar.ID+"/lyrics", headers)
	if response.Code != http.StatusOK || response.Header().Get("ETag") == "" {
		t.Fatalf("sidecar lyrics status=%d body=%s", response.Code, response.Body.String())
	}
	var payload struct {
		APIVersion string      `json:"apiVersion"`
		Data       musicLyrics `json:"data"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	if payload.APIVersion != "cloudshelf/v1" || payload.Data.Kind != "synced" || payload.Data.Source != "sidecar" || !equalInt64(timesOf(payload.Data.Lines), []int64{1000, 2000}) || !equalStrings(textsOf(payload.Data.Lines), []string{"First", "Second"}) {
		t.Fatalf("sidecar lyrics payload=%s", response.Body.String())
	}
	etag := response.Header().Get("ETag")
	if response := request(t, app, http.MethodGet, "/api/v1/items/"+sidecar.ID+"/lyrics", map[string]string{"Authorization": "Bearer secret", "If-None-Match": etag}); response.Code != http.StatusNotModified {
		t.Fatalf("conditional lyrics status=%d", response.Code)
	}
	if response := request(t, app, http.MethodPut, "/api/v1/items/"+sidecar.ID+"/lyrics", headers); response.Code != http.StatusMethodNotAllowed {
		t.Fatalf("PUT lyrics status=%d", response.Code)
	}

	response = request(t, app, http.MethodGet, "/api/v1/items/"+embedded.ID+"/lyrics", headers)
	if response.Code != http.StatusOK || !bytes.Contains(response.Body.Bytes(), []byte(`"kind":"plain"`)) || !bytes.Contains(response.Body.Bytes(), []byte(`"source":"embedded"`)) || bytes.Contains(response.Body.Bytes(), []byte("timeMs")) {
		t.Fatalf("embedded lyrics status=%d body=%s", response.Code, response.Body.String())
	}
	if !bytes.Contains(response.Body.Bytes(), []byte(`{"text":"Embedded one"},{"text":"Embedded two"}`)) {
		t.Fatalf("embedded lines=%s", response.Body.String())
	}
	if response := request(t, app, http.MethodGet, "/api/v1/items/"+bare.ID+"/lyrics", headers); response.Code != http.StatusNotFound {
		t.Fatalf("bare track lyrics status=%d", response.Code)
	}
	game, err := app.itemByID(stableID("games", "gba/Game.gba"))
	if err != nil {
		t.Fatal(err)
	}
	if response := request(t, app, http.MethodGet, "/api/v1/items/"+game.ID+"/lyrics", headers); response.Code != http.StatusNotFound {
		t.Fatalf("game lyrics status=%d", response.Code)
	}

	// Editing the sidecar changes the served lines at once and the catalog summary on rescan;
	// removing it falls back to the embedded tag.
	if err := os.WriteFile(filepath.Join(album, "01 sidecar.lrc"), []byte("Plain only\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	response = request(t, app, http.MethodGet, "/api/v1/items/"+sidecar.ID+"/lyrics", headers)
	if response.Code != http.StatusOK || !bytes.Contains(response.Body.Bytes(), []byte(`"kind":"plain"`)) || response.Header().Get("ETag") == etag {
		t.Fatalf("edited sidecar status=%d body=%s", response.Code, response.Body.String())
	}
	app.scanAll()
	sidecar, err = app.itemByID(sidecar.ID)
	if err != nil {
		t.Fatal(err)
	}
	if s := sidecar.Media.Music.Lyrics; s == nil || s.Kind != "plain" || s.Source != "sidecar" {
		t.Fatalf("summary after sidecar edit=%+v", s)
	}
	if err := os.Remove(filepath.Join(album, "01 sidecar.lrc")); err != nil {
		t.Fatal(err)
	}
	app.scanAll()
	sidecar, err = app.itemByID(sidecar.ID)
	if err != nil {
		t.Fatal(err)
	}
	if s := sidecar.Media.Music.Lyrics; s == nil || s.Kind != "plain" || s.Source != "embedded" {
		t.Fatalf("summary after sidecar removal=%+v", s)
	}
	response = request(t, app, http.MethodGet, "/api/v1/items/"+sidecar.ID+"/lyrics", headers)
	if response.Code != http.StatusOK || !bytes.Contains(response.Body.Bytes(), []byte(`"text":"Embedded text that loses"`)) {
		t.Fatalf("fallback to embedded status=%d body=%s", response.Code, response.Body.String())
	}
}
