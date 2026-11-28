package server

import (
	"bytes"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSourceSubtitlesPreserveBytesRangesAuthAndRevision(t *testing.T) {
	app, item := testVideoApp(t)
	path := strings.TrimSuffix(item.Path, filepath.Ext(item.Path)) + ".fr.release.ass"
	// Deliberate simultaneous positioned cues must not be merged, flattened or deduplicated.
	source := []byte("[Script Info]\r\nScriptType: v4.00+\r\n[Events]\r\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\\pos(10,20)}café\r\nDialogue: 1,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\\pos(100,200)}別\r\n")
	if err := os.WriteFile(path, source, 0600); err != nil {
		t.Fatal(err)
	}
	if err := app.scanLibrary(app.cfg.Libraries[0]); err != nil {
		t.Fatal(err)
	}
	fresh, err := app.itemByID(item.ID)
	if err != nil {
		t.Fatal(err)
	}
	var subtitle ItemFile
	for _, file := range fresh.Files {
		if file.Path == path {
			subtitle = file
		}
	}
	if subtitle.ID == "" {
		t.Fatal("ASS sidecar not associated")
	}
	url := "/api/v1/video/subtitles/" + item.ID + "/" + subtitle.ID + ".source?sha=" + subtitle.SHA256
	auth := map[string]string{"Authorization": "Bearer secret"}
	if response := request(t, app, "GET", url, nil); response.Code != 401 {
		t.Fatal("missing authentication")
	}
	response := request(t, app, "GET", url, auth)
	if response.Code != 200 || !bytes.Equal(source, response.Body.Bytes()) || response.Header().Get("Content-Type") != "text/x-ssa" {
		t.Fatalf("source changed: %d %q", response.Code, response.Body.Bytes())
	}
	rangeAuth := map[string]string{"Authorization": "Bearer secret", "Range": "bytes=5-19"}
	response = request(t, app, "GET", url, rangeAuth)
	if response.Code != 206 || !bytes.Equal(source[5:20], response.Body.Bytes()) {
		t.Fatal("incorrect subtitle range")
	}
	if response = request(t, app, "HEAD", url, auth); response.Code != 200 || response.Body.Len() != 0 {
		t.Fatal("HEAD failed")
	}
	if response = request(t, app, "GET", strings.Replace(url, subtitle.SHA256, "stale", 1), auth); response.Code != http.StatusConflict {
		t.Fatal("stale revision accepted")
	}
	file, err := os.OpenFile(path, os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	err = file.Truncate(maxSubtitleBytes + 1)
	_ = file.Close()
	if err != nil {
		t.Fatal(err)
	}
	if response = request(t, app, "GET", url, auth); response.Code != 422 {
		t.Fatal("oversized sidecar accepted")
	}
}

func TestBitmapSidecarPairIsOneTrackButBothFilesSurvive(t *testing.T) {
	paths := []string{"episode.mkv", "episode.ja.idx", "episode.ja.sub", "episode.fr.ssa", "episode.fr.release.srt"}
	candidates := map[string]scannedFile{}
	for _, p := range paths {
		candidates[p] = scannedFile{id: p, path: p, relativePath: p}
	}
	items := groupScannedFiles(LibraryConfig{Type: "anime"}, candidates)
	if len(items) != 1 || len(items[0].files) != 5 {
		t.Fatal("lost original files")
	}
	count := 0
	for _, role := range items[0].roles {
		if role == "subtitle" {
			count++
		}
	}
	if count != 3 {
		t.Fatalf("bitmap data became a second subtitle track: %v", items[0].roles)
	}
}
