package server

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestConfigRejectsTranscodeCacheLibraryOverlap(t *testing.T) {
	root := t.TempDir()
	ffmpeg := filepath.Join(root, "ffmpeg")
	ffprobe := filepath.Join(root, "ffprobe")
	for _, path := range []string{ffmpeg, ffprobe} {
		if err := os.WriteFile(path, []byte("tool"), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	library := filepath.Join(root, "anime")
	if err := os.MkdirAll(library, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, cache := range map[string]string{
		"inside library":   filepath.Join(library, "cache"),
		"contains library": root,
		"same as library":  library,
	} {
		t.Run(name, func(t *testing.T) {
			cfg := Config{Database: filepath.Join(root, name+".db"), FFmpegPath: ffmpeg, FFprobePath: ffprobe, TranscodeCache: cache, Libraries: []LibraryConfig{{ID: "anime", Name: "Anime", Type: "anime", Path: library}}}
			if err := normalizeAndValidateConfig(&cfg); err == nil {
				t.Fatal("expected cache overlap rejection")
			}
		})
	}
}

func TestAnimeScannerDoesNotIndexSymlinkOutsideLibrary(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("creating symlinks can require Windows developer mode")
	}
	root := t.TempDir()
	library := filepath.Join(root, "anime")
	outside := filepath.Join(root, "outside.mkv")
	if err := os.MkdirAll(library, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(outside, []byte("outside"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(library, "S01E01.mkv")); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "anime", Name: "Anime", Type: "anime", Path: library}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	var count int
	if err := app.db.QueryRow("SELECT count(*) FROM items WHERE library_id='anime'").Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("indexed %d symlinked files", count)
	}
}

func TestBrowserCompatibilityRequiresValidatedAVCMetadata(t *testing.T) {
	compatible := Item{MediaType: "video/mp4", Media: MediaMetadata{Anime: &AnimeMetadata{
		VideoStreams: []VideoStreamMetadata{{Codec: "h264", PixelFormat: "yuv420p", Level: 40, Width: 1920, Height: 1080}},
		AudioStreams: []AudioStreamMetadata{{Codec: "aac", Default: true}},
	}}}
	if !browserCompatibleVideo(compatible) {
		t.Fatal("expected validated AVC/AAC MP4 to support direct browser playback")
	}
	for name, mutate := range map[string]func(*Item){
		"unknown pixel format": func(item *Item) { item.Media.Anime.VideoStreams[0].PixelFormat = "" },
		"ten bit":              func(item *Item) { item.Media.Anime.VideoStreams[0].PixelFormat = "yuv420p10le" },
		"unknown level":        func(item *Item) { item.Media.Anime.VideoStreams[0].Level = 0 },
		"unsupported audio":    func(item *Item) { item.Media.Anime.AudioStreams[0].Codec = "ac3" },
	} {
		t.Run(name, func(t *testing.T) {
			copy := compatible
			anime := *compatible.Media.Anime
			anime.VideoStreams = append([]VideoStreamMetadata(nil), compatible.Media.Anime.VideoStreams...)
			anime.AudioStreams = append([]AudioStreamMetadata(nil), compatible.Media.Anime.AudioStreams...)
			copy.Media.Anime = &anime
			mutate(&copy)
			if browserCompatibleVideo(copy) {
				t.Fatal("unsafe metadata was accepted")
			}
		})
	}
}

func TestHLSGenerationOutlivesCanceledManifestRequest(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("test helper is a POSIX shell script")
	}
	root := t.TempDir()
	count := filepath.Join(root, "count")
	tool := filepath.Join(root, "ffmpeg")
	script := "#!/bin/sh\necho run >> '" + count + "'\nsleep .2\nprintf '#EXTM3U\\n' > video.m3u8\nprintf init > video-init.mp4\nprintf segment > video00000.m4s\nprintf '#EXTM3U\\n' > audio0.m3u8\nprintf init > audio0-init.mp4\nprintf audio > audio0-00000.m4s\n"
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	cfg := Config{FFmpegPath: tool, TranscodeCache: filepath.Join(root, "cache"), TranscodeMaxConcurrent: 1, TranscodeTimeoutSeconds: 2, TranscodeCacheMaxBytes: 256 << 20, TranscodeCacheMaxAgeHours: 24}
	manager, err := newHLSManager(cfg)
	if err != nil {
		t.Fatal(err)
	}
	item := Item{SHA256: strings.Repeat("b", 64), Media: MediaMetadata{Anime: &AnimeMetadata{VideoStreams: []VideoStreamMetadata{{Codec: "hevc"}}, AudioStreams: []AudioStreamMetadata{{Codec: "ac3"}}}}}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	if err := manager.ensure(ctx, item, hlsProfile); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("expected request cancellation, got %v", err)
	}
	time.Sleep(300 * time.Millisecond)
	if err := manager.ensure(context.Background(), item, hlsProfile); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(count)
	if err != nil || strings.Count(string(data), "run") != 1 {
		t.Fatalf("generation count=%q err=%v", data, err)
	}
}

func TestHLSRejectsIncompleteProbeMetadata(t *testing.T) {
	root := t.TempDir()
	tool := filepath.Join(root, "ffmpeg")
	if err := os.WriteFile(tool, []byte("#!/bin/sh\nexit 0\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	cfg := Config{FFmpegPath: tool, TranscodeCache: filepath.Join(root, "cache"), TranscodeMaxConcurrent: 1, TranscodeTimeoutSeconds: 2, TranscodeCacheMaxBytes: 256 << 20, TranscodeCacheMaxAgeHours: 24}
	manager, err := newHLSManager(cfg)
	if err != nil {
		t.Fatal(err)
	}
	item := Item{SHA256: strings.Repeat("a", 64), Media: MediaMetadata{Anime: &AnimeMetadata{VideoStreams: []VideoStreamMetadata{{Codec: "hevc"}}}}}
	if err := manager.ensure(t.Context(), item, hlsProfile); err == nil || !strings.Contains(err.Error(), "ffprobe") {
		t.Fatalf("expected metadata error, got %v", err)
	}
}
