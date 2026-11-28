package server

import (
	"context"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// progressiveVideoApp scans one episode with fake ffprobe metadata and uses a fake FFmpeg
// that publishes one segment, pauses, then publishes a second and ends the playlists.
func progressiveVideoApp(t *testing.T, pause string) (*App, Item, string) {
	t.Helper()
	root := t.TempDir()
	season := filepath.Join(root, "anime", "Neon Genesis Evangelion (1995) {tvdb-70350}", "Season 01")
	if err := os.MkdirAll(season, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(season, "Neon Genesis Evangelion (1995) - S01E01.mkv"), []byte("matroska-fixture"), 0o644); err != nil {
		t.Fatal(err)
	}
	payload := `{"format":{"format_name":"matroska,webm","duration":"12"},"streams":[{"index":0,"codec_type":"video","codec_name":"hevc","pix_fmt":"yuv420p","level":120,"width":1440,"height":1080,"disposition":{"default":1}},{"index":1,"codec_type":"audio","codec_name":"aac","channels":2,"tags":{"language":"jpn"},"disposition":{"default":1}}]}`
	ffprobe := filepath.Join(root, "ffprobe")
	if err := os.WriteFile(ffprobe, []byte("#!/bin/sh\nprintf '%s' '"+payload+"'\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	finished := filepath.Join(root, "finished")
	playlist := func(kind, init string, segments []string, end bool) string {
		body := "#EXTM3U\\n#EXT-X-VERSION:7\\n#EXT-X-TARGETDURATION:6\\n#EXT-X-PLAYLIST-TYPE:EVENT\\n#EXT-X-MAP:URI=\\\"" + init + "\\\"\\n"
		for _, segment := range segments {
			body += "#EXTINF:6.0,\\n" + segment + "\\n"
		}
		if end {
			body += "#EXT-X-ENDLIST\\n"
		}
		return "printf '" + body + "' > " + kind + ".m3u8.tmp && mv " + kind + ".m3u8.tmp " + kind + ".m3u8\n"
	}
	script := "#!/bin/sh\n" +
		"printf init > video-init.mp4\nprintf init > audio0-init.mp4\n" +
		"printf seg0 > video00000.m4s.tmp && mv video00000.m4s.tmp video00000.m4s\nprintf seg0 > audio0-00000.m4s\n" +
		playlist("video", "video-init.mp4", []string{"video00000.m4s"}, false) +
		playlist("audio0", "audio0-init.mp4", []string{"audio0-00000.m4s"}, false) +
		"sleep 0.3\n" +
		"printf seg1 > video00001.m4s.tmp && mv video00001.m4s.tmp video00001.m4s\nprintf seg1 > audio0-00001.m4s\n" +
		playlist("video", "video-init.mp4", []string{"video00000.m4s", "video00001.m4s"}, false) +
		playlist("audio0", "audio0-init.mp4", []string{"audio0-00000.m4s", "audio0-00001.m4s"}, false) +
		"sleep " + pause + "\n" +
		"printf seg2 > video00002.m4s.tmp && mv video00002.m4s.tmp video00002.m4s\nprintf seg2 > audio0-00002.m4s\n" +
		playlist("video", "video-init.mp4", []string{"video00000.m4s", "video00001.m4s", "video00002.m4s"}, true) +
		playlist("audio0", "audio0-init.mp4", []string{"audio0-00000.m4s", "audio0-00001.m4s", "audio0-00002.m4s"}, true) +
		"touch '" + finished + "'\n"
	ffmpeg := filepath.Join(root, "ffmpeg")
	if err := os.WriteFile(ffmpeg, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Token: "secret", FFmpegPath: ffmpeg, FFprobePath: ffprobe,
		TranscodeCache: filepath.Join(root, "cache"), Libraries: []LibraryConfig{{ID: "anime", Name: "Anime", Type: "anime", Path: filepath.Join(root, "anime")}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	item, err := app.itemByID(stableID("anime", filepath.ToSlash(filepath.Join("Neon Genesis Evangelion (1995) {tvdb-70350}", "Season 01", "Neon Genesis Evangelion (1995) - S01E01.mkv"))))
	if err != nil {
		t.Fatal(err)
	}
	if item.Media.Anime == nil || len(item.Media.Anime.VideoStreams) == 0 {
		t.Fatalf("fixture has no stream metadata: %+v", item.Media.Anime)
	}
	return app, item, finished
}

func TestHLSServesPlaylistsAndSegmentsWhileGenerating(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	app, item, finished := progressiveVideoApp(t, "2")
	auth := map[string]string{"Authorization": "Bearer secret"}
	base := "/api/v1/video/hls/" + item.ID + "/" + item.SHA256 + "/"
	started := time.Now()

	master := request(t, app, http.MethodGet, base+"master.m3u8", auth)
	if master.Code != 200 || !strings.Contains(master.Body.String(), "video.m3u8") {
		t.Fatalf("master=%d %s", master.Code, master.Body.String())
	}
	video := request(t, app, http.MethodGet, base+"video.m3u8", auth)
	if video.Code != 200 || !strings.Contains(video.Body.String(), "video00001.m4s") || strings.Contains(video.Body.String(), "ENDLIST") {
		t.Fatalf("growing playlist=%d %s", video.Code, video.Body.String())
	}
	// The transcode profile forces keyframes every 6 s, so its playlists declare 7.
	if !strings.Contains(video.Body.String(), "#EXT-X-TARGETDURATION:7\n") {
		t.Fatalf("growing playlist must declare the stable target duration: %s", video.Body.String())
	}
	if video.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("growing playlist cache=%q", video.Header().Get("Cache-Control"))
	}
	segment := request(t, app, http.MethodGet, base+"video00000.m4s", auth)
	if segment.Code != 200 || segment.Body.String() != "seg0" {
		t.Fatalf("first segment=%d %q", segment.Code, segment.Body.String())
	}
	if _, err := os.Stat(finished); err == nil {
		t.Fatal("FFmpeg finished before the first segment was served; the test proves nothing")
	}
	if elapsed := time.Since(started); elapsed > 1500*time.Millisecond {
		t.Fatalf("first segment took %v", elapsed)
	}

	// A segment the playlist does not list yet waits until FFmpeg has completed it.
	next := request(t, app, http.MethodGet, base+"video00002.m4s", auth)
	if next.Code != 200 || next.Body.String() != "seg2" {
		t.Fatalf("second segment=%d %q", next.Code, next.Body.String())
	}

	// After the job the output is published and served as cacheable VOD files.
	if err := app.hls.ensure(t.Context(), item, hlsProfile); err != nil {
		t.Fatal(err)
	}
	if !validHLSDir(filepath.Join(app.hls.cfg.TranscodeCache, item.SHA256+"-"+hlsProfile)) {
		t.Fatal("output was not published")
	}
	done := request(t, app, http.MethodGet, base+"video.m3u8", auth)
	if done.Code != 200 || !strings.Contains(done.Body.String(), "#EXT-X-ENDLIST") || !strings.Contains(done.Body.String(), "#EXT-X-TARGETDURATION:7\n") || done.Header().Get("Cache-Control") == "no-store" {
		t.Fatalf("published playlist=%d %q %s", done.Code, done.Header().Get("Cache-Control"), done.Body.String())
	}
}

func TestHLSFileAvailabilityRequiresAListedSegment(t *testing.T) {
	dir := t.TempDir()
	write := func(name, body string) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if hlsFileAvailable(dir, "video.m3u8") {
		t.Fatal("missing playlist reported available")
	}
	write("video.m3u8", "#EXTM3U\n#EXT-X-MAP:URI=\"video-init.mp4\"\n")
	if hlsFileAvailable(dir, "video.m3u8") || hlsFileAvailable(dir, "video-init.mp4") == false {
		t.Fatal("a playlist without segments must wait; its init file is listed")
	}
	write("video.m3u8", "#EXTM3U\n#EXT-X-MAP:URI=\"video-init.mp4\"\n#EXTINF:6.0,\nvideo00000.m4s\n")
	write("video00001.m4s", "partial-but-unlisted")
	if hlsFileAvailable(dir, "video.m3u8") || !hlsFileAvailable(dir, "video00000.m4s") || hlsFileAvailable(dir, "video00001.m4s") {
		t.Fatal("a growing playlist waits for two segments; only listed segments may be served")
	}
	write("video.m3u8", "#EXTM3U\n#EXTINF:6.0,\nvideo00000.m4s\n#EXTINF:6.0,\nvideo00001.m4s\n")
	if !hlsFileAvailable(dir, "video.m3u8") || !hlsFileAvailable(dir, "video00001.m4s") {
		t.Fatal("two listed segments make the playlist available")
	}
	write("audio0.m3u8", "#EXTM3U\n#EXTINF:3.0,\naudio0-00000.m4s\n#EXT-X-ENDLIST\n")
	if !hlsFileAvailable(dir, "audio0.m3u8") {
		t.Fatal("a finished short playlist is available")
	}
	if hlsRenditionPlaylist("audio12-00003.m4s") != "audio12.m3u8" || hlsRenditionPlaylist("audio3-init.mp4") != "audio3.m3u8" || hlsRenditionPlaylist("subtitle0.vtt") != "" {
		t.Fatal("rendition mapping")
	}
}

func TestFailedProgressiveJobPublishesNothing(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	app, item, _ := progressiveVideoApp(t, "0")
	failing := "#!/bin/sh\nprintf init > video-init.mp4\nprintf seg0 > video00000.m4s\nprintf '#EXTM3U\\n#EXTINF:6.0,\\nvideo00000.m4s\\n' > video.m3u8\nexit 1\n"
	if err := os.WriteFile(app.hls.cfg.FFmpegPath, []byte(failing), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := app.hls.ensure(t.Context(), item, hlsProfile); err == nil {
		t.Fatal("expected FFmpeg failure")
	}
	if validHLSDir(filepath.Join(app.hls.cfg.TranscodeCache, item.SHA256+"-"+hlsProfile)) {
		t.Fatal("a failed job left a directory that looks valid")
	}
	entries, _ := os.ReadDir(app.hls.cfg.TranscodeCache)
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".hls-") {
			t.Fatalf("temporary directory %s left behind", entry.Name())
		}
	}
}

func TestCopiedTargetDurationBoundsSegments(t *testing.T) {
	csv := []byte("0.000000,K__\n0.041708,___\n5.900000,K__\n16.330000,K__\n20.000000,K__\nN/A,K__\n")
	gap, ok := longestKeyframeGap(csv)
	if !ok || gap < 10.42 || gap > 10.44 {
		t.Fatalf("gap=%v ok=%v", gap, ok)
	}
	if _, ok := longestKeyframeGap([]byte("0.0,K__\n")); ok {
		t.Fatal("one keyframe has no gap")
	}
	if got := stableTargetDuration([]byte("#EXTM3U\n#EXT-X-TARGETDURATION:6\n"), 17); string(got) != "#EXTM3U\n#EXT-X-TARGETDURATION:17\n" {
		t.Fatalf("raised=%q", got)
	}
	if got := stableTargetDuration([]byte("#EXT-X-TARGETDURATION:25\n"), 17); string(got) != "#EXT-X-TARGETDURATION:25\n" {
		t.Fatalf("a longer observed segment must win: %q", got)
	}
	if got := stableTargetDuration([]byte("#EXT-X-TARGETDURATION:6\n"), 0); string(got) != "#EXT-X-TARGETDURATION:20\n" {
		t.Fatalf("unknown target uses the fallback: %q", got)
	}
}

func TestHLSJobBudgetFollowsTheSource(t *testing.T) {
	ceiling := int64(20 << 30)
	if got := hlsJobBudget(1<<30, ceiling); got != 2<<30+512<<20 {
		t.Fatalf("1 GiB source budget=%d", got)
	}
	if got := hlsJobBudget(15<<30, ceiling); got != ceiling {
		t.Fatalf("large source should cap at the ceiling, got %d", got)
	}
	if got := hlsJobBudget(0, ceiling); got != ceiling {
		t.Fatalf("unknown size should use the ceiling, got %d", got)
	}
}

func TestRecentlyPlayedStreamDoesNotBlockTheNextEpisode(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	root := t.TempDir()
	tool := filepath.Join(root, "fake-ffmpeg")
	script := "#!/bin/sh\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"video-init.mp4\"\\n#EXTINF:6,\\nvideo00000.m4s\\n#EXT-X-ENDLIST\\n' > video.m3u8\nprintf init > video-init.mp4\nprintf segment > video00000.m4s\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"audio0-init.mp4\"\\n#EXTINF:6,\\naudio0-00000.m4s\\n#EXT-X-ENDLIST\\n' > audio0.m3u8\nprintf init > audio0-init.mp4\nprintf audio > audio0-00000.m4s\n"
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	manager, err := newHLSManager(Config{FFmpegPath: tool, TranscodeCache: filepath.Join(root, "cache"), TranscodeMaxConcurrent: 1, TranscodeTimeoutSeconds: 10, TranscodeCacheMaxBytes: 2 << 30, TranscodeCacheMaxAgeHours: 24})
	if err != nil {
		t.Fatal(err)
	}
	episode := func(sha string) Item {
		return Item{ID: "ep-" + sha[:1], Type: "anime", Path: filepath.Join(root, sha[:1]+".mkv"), SHA256: sha, Size: 1 << 20,
			Media: MediaMetadata{Anime: &AnimeMetadata{VideoStreams: []VideoStreamMetadata{{Codec: "h264"}}, AudioStreams: []AudioStreamMetadata{{Codec: "aac"}}}}}
	}
	first, second := episode(strings.Repeat("d", 64)), episode(strings.Repeat("e", 64))
	if err := manager.ensure(context.Background(), first, hlsProfile); err != nil {
		t.Fatal(err)
	}
	// Playing the first episode protects its output from cleanup for a few minutes.
	manager.acquire(first.SHA256 + "-" + hlsProfile)()
	if err := manager.ensure(context.Background(), second, hlsProfile); err != nil {
		t.Fatalf("a recently played episode blocked the next one: %v", err)
	}
}
