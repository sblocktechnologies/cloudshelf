package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func testVideoApp(t *testing.T) (*App, Item) {
	t.Helper()
	root := t.TempDir()
	anime := filepath.Join(root, "anime")
	season := filepath.Join(anime, "Neon Genesis Evangelion (1995) {tvdb-70350}", "Season 01")
	if err := os.MkdirAll(season, 0o755); err != nil {
		t.Fatal(err)
	}
	name := "Neon Genesis Evangelion (1995) - S01E01"
	if err := os.WriteFile(filepath.Join(season, name+".mkv"), []byte("matroska-fixture"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(season, name+".srt"), []byte("1\n00:00:01,000 --> 00:00:02,000\nHello\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(season, "unrelated.ass"), []byte("not associated"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(season, "._"+name+".mkv"), []byte("appledouble"), 0o644); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Token: "secret", Libraries: []LibraryConfig{{ID: "anime", Name: "Anime", Type: "anime", Path: anime}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	item, err := app.itemByID(stableID("anime", filepath.ToSlash(filepath.Join("Neon Genesis Evangelion (1995) {tvdb-70350}", "Season 01", name+".mkv"))))
	if err != nil {
		t.Fatal(err)
	}
	return app, item
}

func TestFFprobeVideoStreamMetadata(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	tool := filepath.Join(t.TempDir(), "ffprobe")
	payload := `{"format":{"format_name":"matroska,webm","duration":"1404.4"},"streams":[{"index":0,"codec_type":"video","codec_name":"hevc","profile":"Main 10","width":1440,"height":1080,"display_aspect_ratio":"4:3","disposition":{"default":1}},{"index":1,"codec_type":"audio","codec_name":"aac","channels":6,"tags":{"language":"jpn","title":"5.1"},"disposition":{"default":1}},{"index":2,"codec_type":"subtitle","codec_name":"ass","tags":{"language":"eng","title":"Signs"},"disposition":{"default":1,"forced":1}}]}`
	script := "#!/bin/sh\nprintf '%s' '" + payload + "'\n"
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	video := extractVideoMetadata(tool, "episode.mkv")
	if video.DurationSeconds != 1404.4 || video.Container != "matroska" || len(video.VideoStreams) != 1 || video.VideoStreams[0].Codec != "hevc" || video.VideoStreams[0].DisplayAspectRatio != "4:3" || len(video.AudioStreams) != 1 || video.AudioStreams[0].Language != "ja" || video.AudioStreams[0].RawLanguage == nil || *video.AudioStreams[0].RawLanguage != "jpn" || len(video.SubtitleStreams) != 1 || !video.SubtitleStreams[0].Forced {
		t.Fatalf("video=%+v", video)
	}
}

func TestAnimeScanGroupsSubtitleAndPublishesStableIdentity(t *testing.T) {
	app, item := testVideoApp(t)
	var count int
	if err := app.db.QueryRow("SELECT count(*) FROM items WHERE type='anime'").Scan(&count); err != nil || count != 1 {
		t.Fatalf("count=%d err=%v", count, err)
	}
	if len(item.Files) != 2 || item.Files[0].Role != "primary" || item.Files[1].Role != "subtitle" {
		t.Fatalf("files=%+v", item.Files)
	}
	video := item.Media.Anime
	if video == nil || video.Kind != "episode" || video.Series != "Neon Genesis Evangelion" || video.Season != 1 || video.Episode != 1 || video.Year != 1995 || video.Provider != "tvdb" || video.ProviderID != "70350" || len(video.SeriesID) != 24 || len(video.SeasonID) != 24 {
		t.Fatalf("anime=%+v", video)
	}
	if item.MediaType != "video/x-matroska" || item.Files[1].MediaType != "application/x-subrip" {
		t.Fatalf("types=%q %q", item.MediaType, item.Files[1].MediaType)
	}
}

func TestVideoStateAuthenticationValidationAndRevision(t *testing.T) {
	app, item := testVideoApp(t)
	path := "/api/v1/video/progress/" + item.ID
	body := `{"fileSha256":"` + item.SHA256 + `","positionSeconds":12,"durationSeconds":100,"completed":false}`
	req := httptest.NewRequest(http.MethodPut, path, bytes.NewBufferString(body))
	req.Header.Set("Authorization", "Bearer secret")
	response := httptest.NewRecorder()
	app.Handler().ServeHTTP(response, req)
	if response.Code != 200 {
		t.Fatalf("put=%d %s", response.Code, response.Body.String())
	}
	var decoded struct {
		Data videoProgressDTO `json:"data"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &decoded); err != nil || decoded.Data.Revision != 1 {
		t.Fatalf("decoded=%+v err=%v", decoded, err)
	}
	retry := strings.TrimSuffix(body, "}") + `,"revision":0}`
	req = httptest.NewRequest(http.MethodPut, path, bytes.NewBufferString(retry))
	req.Header.Set("Authorization", "Bearer secret")
	response = httptest.NewRecorder()
	app.Handler().ServeHTTP(response, req)
	if response.Code != http.StatusOK {
		t.Fatalf("idempotent retry=%d %s", response.Code, response.Body.String())
	}
	stale := strings.Replace(retry, `"positionSeconds":12`, `"positionSeconds":13`, 1)
	req = httptest.NewRequest(http.MethodPut, path, bytes.NewBufferString(stale))
	req.Header.Set("Authorization", "Bearer secret")
	response = httptest.NewRecorder()
	app.Handler().ServeHTTP(response, req)
	if response.Code != http.StatusConflict {
		t.Fatalf("stale=%d %s", response.Code, response.Body.String())
	}
	unauthorized := request(t, app, http.MethodGet, "/api/v1/video/state", nil)
	if unauthorized.Code != http.StatusUnauthorized {
		t.Fatalf("unauthorized=%d", unauthorized.Code)
	}
	state := request(t, app, http.MethodGet, "/api/v1/video/state", map[string]string{"Authorization": "Bearer secret"})
	if state.Code != 200 || !strings.Contains(state.Body.String(), item.ID) {
		t.Fatalf("state=%d %s", state.Code, state.Body.String())
	}
}

func TestHLSGenerationCoalescesConcurrentRequestsAndPublishesAtomically(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	root := t.TempDir()
	count := filepath.Join(root, "count")
	tool := filepath.Join(root, "fake-ffmpeg")
	script := "#!/bin/sh\necho run >> '" + count + "'\nsleep .1\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"video-init.mp4\"\\n#EXTINF:6,\\nvideo00000.m4s\\n#EXT-X-ENDLIST\\n' > video.m3u8\nprintf init > video-init.mp4\nprintf segment > video00000.m4s\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"audio0-init.mp4\"\\n#EXTINF:6,\\naudio0-00000.m4s\\n#EXT-X-ENDLIST\\n' > audio0.m3u8\nprintf init > audio0-init.mp4\nprintf audio > audio0-00000.m4s\n"
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	cfg := Config{FFmpegPath: tool, TranscodeCache: filepath.Join(root, "cache"), TranscodeMaxConcurrent: 1, TranscodeTimeoutSeconds: 10, TranscodeCacheMaxBytes: 256 << 20, TranscodeCacheMaxAgeHours: 24}
	if err := os.MkdirAll(cfg.TranscodeCache, 0o700); err != nil {
		t.Fatal(err)
	}
	manager, err := newHLSManager(cfg)
	if err != nil {
		t.Fatal(err)
	}
	item := Item{ID: "episode", Type: "anime", Path: filepath.Join(root, "name;touch-pwned.mkv"), SHA256: strings.Repeat("a", 64), Media: MediaMetadata{Anime: &AnimeMetadata{VideoStreams: []VideoStreamMetadata{{Codec: "hevc"}}, AudioStreams: []AudioStreamMetadata{{Codec: "ac3"}}}}}
	var wg sync.WaitGroup
	errors := make(chan error, 2)
	for range 2 {
		wg.Add(1)
		go func() { defer wg.Done(); errors <- manager.ensure(context.Background(), item, hlsProfile) }()
	}
	wg.Wait()
	close(errors)
	for err := range errors {
		if err != nil {
			t.Fatal(err)
		}
	}
	data, err := os.ReadFile(count)
	if err != nil || strings.Count(string(data), "run") != 1 {
		t.Fatalf("count=%q err=%v", data, err)
	}
	dir := filepath.Join(cfg.TranscodeCache, item.SHA256+"-"+hlsProfile)
	if !validHLSDir(dir) {
		t.Fatalf("HLS not published in %s", dir)
	}
	if _, err := os.Stat(filepath.Join(root, "pwned")); !os.IsNotExist(err) {
		t.Fatal("source path was interpreted by a shell")
	}
}

func TestVideoPlaybackDescriptorAndSubtitleConversion(t *testing.T) {
	app, item := testVideoApp(t)
	headers := map[string]string{"Authorization": "Bearer secret"}
	playback := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/playback", headers)
	if playback.Code != 200 || !strings.Contains(playback.Body.String(), "directUrl") || !strings.Contains(playback.Body.String(), ".vtt") {
		t.Fatalf("playback=%d %s", playback.Code, playback.Body.String())
	}
	subtitle := request(t, app, http.MethodGet, "/api/v1/video/subtitles/"+item.ID+"/"+item.Files[1].ID+".vtt", headers)
	if subtitle.Code != 200 || !strings.HasPrefix(subtitle.Body.String(), "WEBVTT") || !strings.Contains(subtitle.Body.String(), "00:00:01.000") {
		t.Fatalf("subtitle=%d %q", subtitle.Code, subtitle.Body.String())
	}
}

func TestUnprobedVideoTriesDirectPlay(t *testing.T) {
	probed := Item{MediaType: "video/mp4", Media: MediaMetadata{Anime: &AnimeMetadata{VideoStreams: []VideoStreamMetadata{{Codec: "hevc"}}}}}
	cases := []struct {
		name string
		item Item
		want bool
	}{
		{"mp4 without ffprobe", Item{MediaType: "video/mp4"}, true},
		{"webm with only file-name metadata", Item{MediaType: "video/webm", Media: MediaMetadata{Anime: &AnimeMetadata{}}}, true},
		{"mkv without ffprobe", Item{MediaType: "video/x-matroska"}, false},
		{"probed hevc mp4", probed, false},
	}
	for _, c := range cases {
		if got := unprobedDirectVideo(c.item); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestAppleCopyCompatibleVideo(t *testing.T) {
	item := func(stream VideoStreamMetadata) Item {
		return Item{Media: MediaMetadata{Anime: &AnimeMetadata{VideoStreams: []VideoStreamMetadata{stream}}}}
	}
	cases := []struct {
		name   string
		stream VideoStreamMetadata
		want   bool
	}{
		{"hevc main10", VideoStreamMetadata{Codec: "hevc", PixelFormat: "yuv420p10le", Level: 120, Width: 1440, Height: 1080}, true},
		{"h264", VideoStreamMetadata{Codec: "h264", PixelFormat: "yuv420p", Level: 41, Width: 1920, Height: 1080}, true},
		{"hevc 444", VideoStreamMetadata{Codec: "hevc", PixelFormat: "yuv444p", Level: 120, Width: 1920, Height: 1080}, false},
		{"over 4k", VideoStreamMetadata{Codec: "hevc", PixelFormat: "yuv420p", Level: 153, Width: 7680, Height: 4320}, false},
		{"cover art", VideoStreamMetadata{Codec: "hevc", PixelFormat: "yuv420p", Width: 600, Height: 600, AttachedPicture: true}, false},
		{"av1", VideoStreamMetadata{Codec: "av1", PixelFormat: "yuv420p", Width: 1920, Height: 1080}, false},
	}
	for _, c := range cases {
		if got := appleCopyCompatibleVideo(item(c.stream)); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestAppleHLSProfileCopiesHEVCWithHvc1Tag(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	root := t.TempDir()
	argsFile := filepath.Join(root, "args")
	tool := filepath.Join(root, "fake-ffmpeg")
	script := "#!/bin/sh\necho \"$@\" >> '" + argsFile + "'\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"video-init.mp4\"\\n#EXTINF:6,\\nvideo00000.m4s\\n#EXT-X-ENDLIST\\n' > video.m3u8\nprintf init > video-init.mp4\nprintf segment > video00000.m4s\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"audio0-init.mp4\"\\n#EXTINF:6,\\naudio0-00000.m4s\\n#EXT-X-ENDLIST\\n' > audio0.m3u8\nprintf init > audio0-init.mp4\nprintf audio > audio0-00000.m4s\n"
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	cfg := Config{FFmpegPath: tool, TranscodeCache: filepath.Join(root, "cache"), TranscodeMaxConcurrent: 1, TranscodeTimeoutSeconds: 10, TranscodeCacheMaxBytes: 256 << 20, TranscodeCacheMaxAgeHours: 24}
	manager, err := newHLSManager(cfg)
	if err != nil {
		t.Fatal(err)
	}
	video := VideoStreamMetadata{Codec: "hevc", PixelFormat: "yuv420p10le", Level: 120, Width: 1440, Height: 1080}
	item := Item{ID: "episode", Type: "anime", Path: filepath.Join(root, "episode.mkv"), SHA256: strings.Repeat("b", 64), Media: MediaMetadata{Anime: &AnimeMetadata{VideoStreams: []VideoStreamMetadata{video}, AudioStreams: []AudioStreamMetadata{{Codec: "ac3"}}}}}
	if err := manager.ensure(context.Background(), item, hlsAppleProfile); err != nil {
		t.Fatal(err)
	}
	if !validHLSDir(filepath.Join(cfg.TranscodeCache, item.SHA256+"-"+hlsAppleProfile)) {
		t.Fatal("apple profile not published")
	}
	if err := manager.ensure(context.Background(), item, hlsProfile); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(argsFile)
	if err != nil {
		t.Fatal(err)
	}
	runs := strings.Split(strings.TrimSpace(string(data)), "\n")
	if len(runs) != 2 {
		t.Fatalf("runs=%d %q", len(runs), data)
	}
	if !strings.Contains(runs[0], "-c:v copy -tag:v hvc1") || strings.Contains(runs[0], "libx264") || !strings.Contains(runs[0], "-c:a copy") {
		t.Fatalf("apple profile args=%s", runs[0])
	}
	if !strings.Contains(runs[1], "libx264") || !strings.Contains(runs[1], "-c:a aac") {
		t.Fatalf("default profile must still transcode HEVC: %s", runs[1])
	}
	if !validHLSDir(filepath.Join(cfg.TranscodeCache, item.SHA256+"-"+hlsProfile)) {
		t.Fatal("default profile not published")
	}
}
