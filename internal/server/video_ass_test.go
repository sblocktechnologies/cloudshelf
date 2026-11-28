package server

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const sampleASS = "\xef\xbb\xbf[Script Info]\nScriptType: v4.00+\n\n[V4+ Styles]\n" +
	"Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n" +
	"Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1\n" +
	"Style: Top,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,8,10,10,10,1\n\n" +
	"[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n" +
	"Dialogue: 0,0:00:05.00,0:00:07.50,Default,,0,0,0,,Hello, world\\NSecond line\n" +
	"Dialogue: 1,0:00:05.00,0:00:07.50,Default,,0,0,0,,{\\blur3}Hello, world\\NSecond line\n" +
	"Dialogue: 1,0:00:05.01,0:00:07.50,Default,,0,0,0,,{\\bord3}Hello, world\\NSecond line\n" +
	"Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\i1}Whispered{\\i0} <aside> & more\n" +
	"Dialogue: 0,0:00:03.00,0:00:04.00,Top,,0,0,0,,Over the top\n" +
	"Dialogue: 0,0:00:03.50,0:00:04.00,Default,,0,0,0,,{\\an8}Overridden top\n" +
	"Dialogue: 0,0:00:08.00,0:00:09.00,Default,,0,0,0,,{\\pos(720,446)}A sign\n" +
	"Dialogue: 0,0:00:08.00,0:00:09.00,Default,,0,0,0,,{\\k20}Ka{\\k30}ra\n" +
	"Dialogue: 0,0:00:08.00,0:00:09.00,Default,,0,0,0,,{\\p1}m 0 0 l 10 10{\\p0}\n" +
	"Dialogue: 0,0:00:08.00,0:00:09.00,Default,,0,0,0,,{\\move(1,2,3,4)}Moving\n" +
	"Comment: 0,0:00:08.00,0:00:09.00,Default,,0,0,0,,Note\n" +
	"Dialogue: 0,1:02:03.45,1:02:04.00,Default,,0,0,0,,{\\fad(200,200)}Late\n"

func TestASSToVTTKeepsDialogueAndDropsTypesetting(t *testing.T) {
	vtt, count := assToVTT([]byte(sampleASS))
	text := string(vtt)
	if count != 5 {
		t.Fatalf("count=%d\n%s", count, text)
	}
	for _, want := range []string{
		"WEBVTT\n",
		"00:00:01.000 --> 00:00:02.000\n<i>Whispered</i> &lt;aside&gt; &amp; more\n",
		"00:00:03.000 --> 00:00:04.000 line:5%\nOver the top\n",
		"00:00:03.500 --> 00:00:04.000 line:5%\nOverridden top\n",
		"00:00:05.000 --> 00:00:07.500\nHello, world\nSecond line\n",
		"01:02:03.450 --> 01:02:04.000\nLate\n",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("missing %q in\n%s", want, text)
		}
	}
	for _, unwanted := range []string{"A sign", "Ka", "m 0 0", "Moving", "Note"} {
		if strings.Contains(text, unwanted) {
			t.Errorf("kept %q", unwanted)
		}
	}
	if strings.Index(text, "Whispered") > strings.Index(text, "Hello") {
		t.Error("cues are not sorted by start time")
	}
}

func TestASSToVTTRealTrack(t *testing.T) {
	path := os.Getenv("CLOUDSHELF_ASS_SAMPLE")
	if path == "" {
		t.Skip("set CLOUDSHELF_ASS_SAMPLE to a real ASS file")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	vtt, count := assToVTT(data)
	t.Logf("%d cues\n%s", count, string(vtt[:min(len(vtt), 1200)]))
}

func TestAppleHLSPublishesPlainTextSubtitles(t *testing.T) {
	if testing.Short() {
		t.Skip("uses a local fake executable")
	}
	root := t.TempDir()
	sample := filepath.Join(root, "sample.ass")
	if err := os.WriteFile(sample, []byte(sampleASS), 0o600); err != nil {
		t.Fatal(err)
	}
	tool := filepath.Join(root, "fake-ffmpeg")
	script := "#!/bin/sh\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"video-init.mp4\"\\n#EXTINF:6,\\nvideo00000.m4s\\n#EXT-X-ENDLIST\\n' > video.m3u8\nprintf init > video-init.mp4\nprintf segment > video00000.m4s\nprintf '#EXTM3U\\n#EXT-X-MAP:URI=\"audio0-init.mp4\"\\n#EXTINF:6,\\naudio0-00000.m4s\\n#EXT-X-ENDLIST\\n' > audio0.m3u8\nprintf init > audio0-init.mp4\nprintf audio > audio0-00000.m4s\ncase \"$*\" in *subtitle0.ass*) cp '" + sample + "' subtitle0.ass ;; esac\n"
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	cfg := Config{FFmpegPath: tool, TranscodeCache: filepath.Join(root, "cache"), TranscodeMaxConcurrent: 1, TranscodeTimeoutSeconds: 10, TranscodeCacheMaxBytes: 256 << 20, TranscodeCacheMaxAgeHours: 24}
	manager, err := newHLSManager(cfg)
	if err != nil {
		t.Fatal(err)
	}
	video := VideoStreamMetadata{Codec: "hevc", PixelFormat: "yuv420p", Level: 120, Width: 1920, Height: 1080}
	anime := &AnimeMetadata{DurationSeconds: 1404.4, VideoStreams: []VideoStreamMetadata{video}, AudioStreams: []AudioStreamMetadata{{Codec: "aac"}},
		SubtitleStreams: []SubtitleStreamMetadata{{Index: 3, Codec: "ass", Language: "en", Title: "Full"}, {Index: 4, Codec: "hdmv_pgs_subtitle"}}}
	item := Item{ID: "episode", Type: "anime", Path: filepath.Join(root, "episode.mkv"), SHA256: strings.Repeat("c", 64), Media: MediaMetadata{Anime: anime}}
	if err := manager.ensure(context.Background(), item, hlsAppleProfile); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(cfg.TranscodeCache, item.SHA256+"-"+hlsAppleProfile)
	read := func(name string) string {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	master := read("master.m3u8")
	if !strings.Contains(master, `TYPE=SUBTITLES,GROUP-ID="subs",NAME="Full, plain text (1)"`) || !strings.Contains(master, `LANGUAGE="en"`) || !strings.Contains(master, `SUBTITLES="subs"`) {
		t.Fatalf("master=%s", master)
	}
	if playlist := read("subtitle0.m3u8"); !strings.Contains(playlist, "#EXT-X-TARGETDURATION:1405") || !strings.Contains(playlist, "#EXTINF:1404.400,\nsubtitle0.vtt") {
		t.Fatalf("playlist=%s", playlist)
	}
	if vtt := read("subtitle0.vtt"); !strings.HasPrefix(vtt, "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n") || !strings.Contains(vtt, "Hello, world") || strings.Contains(vtt, "A sign") {
		t.Fatalf("vtt=%s", vtt)
	}
	if _, err := os.Stat(filepath.Join(dir, "subtitle0.ass")); !os.IsNotExist(err) {
		t.Fatal("raw ASS left in the published cache")
	}
	if err := manager.ensure(context.Background(), item, hlsProfile); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(filepath.Join(cfg.TranscodeCache, item.SHA256+"-"+hlsProfile, "master.m3u8"))
	if strings.Contains(string(data), "SUBTITLES") {
		t.Fatal("browser profile must keep its original-only subtitle policy")
	}
}
