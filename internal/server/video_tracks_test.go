package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestCompleteActualVideoInventories(t *testing.T) {
	raw, err := os.ReadFile("testdata/playback/inventory.json")
	if err != nil {
		t.Fatal(err)
	}
	var episodes []struct {
		Episode  int
		Revision string
		Streams  []json.RawMessage
	}
	if err = json.Unmarshal(raw, &episodes); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	tool := filepath.Join(dir, "probe")
	payload := filepath.Join(dir, "probe.json")
	if err = os.WriteFile(tool, []byte("#!/bin/sh\nexec /bin/cat '"+payload+"'\n"), 0700); err != nil {
		t.Fatal(err)
	}
	audio, subtitles, absent := 0, 0, 0
	languages := map[string]bool{}
	for _, episode := range episodes {
		b, _ := json.Marshal(map[string]any{"streams": episode.Streams})
		if err = os.WriteFile(payload, b, 0600); err != nil {
			t.Fatal(err)
		}
		metadata := extractVideoMetadata(tool, "unused.mkv")
		audio += len(metadata.AudioStreams)
		subtitles += len(metadata.SubtitleStreams)
		if len(metadata.AudioStreams) != 4 {
			t.Fatalf("E%d audio missing", episode.Episode)
		}
		expected := 14
		if episode.Episode == 6 || episode.Episode == 21 || episode.Episode == 24 {
			expected = 13
		}
		if len(metadata.SubtitleStreams) != expected {
			t.Fatalf("E%d subtitles missing", episode.Episode)
		}
		for _, s := range metadata.SubtitleStreams {
			if s.RawLanguage == nil {
				absent++
			} else {
				languages[*s.RawLanguage] = true
			}
			if !s.LanguageKnown || len(s.Dispositions) < 10 {
				t.Fatal("lost provenance or dispositions")
			}
		}
		item := Item{ID: "test", Type: "anime", SHA256: episode.Revision, FileURL: "/source", Media: MediaMetadata{Anime: metadata}}
		response := httptest.NewRecorder()
		(&App{}).videoPlayback(response, httptest.NewRequest(http.MethodGet, "/playback", nil), item)
		var decoded struct {
			Data struct {
				Audio     []AudioStreamMetadata    `json:"audioStreams"`
				Text      []SubtitleStreamMetadata `json:"subtitleStreams"`
				Converted []any                    `json:"textTracks"`
			}
		}
		if err = json.Unmarshal(response.Body.Bytes(), &decoded); err != nil {
			t.Fatal(err)
		}
		if !reflect.DeepEqual(decoded.Data.Audio, metadata.AudioStreams) || !reflect.DeepEqual(decoded.Data.Text, metadata.SubtitleStreams) {
			t.Fatal("descriptor lost source metadata")
		}
		if len(decoded.Data.Converted) != 0 {
			t.Fatal("unexpected converted embedded copies")
		}
	}
	if len(episodes) != 26 || audio != 104 || subtitles != 361 || absent != 2 || len(languages) != 10 {
		t.Fatalf("counts %d/%d/%d/%d/%d", len(episodes), audio, subtitles, absent, len(languages))
	}
}

func TestMetadataUnknownRolesAndRawTitle(t *testing.T) {
	tool := filepath.Join(t.TempDir(), "probe")
	payload := `{"streams":[{"index":9,"id":"0x2f","codec_type":"audio","codec_name":"aac","channel_layout":"5.1","sample_rate":"48000","channels":6,"tags":{"language":"und","title":"  Mix A  "},"disposition":{"default":1,"forced":1,"comment":1,"original":1,"new_role":1}},{"index":10,"codec_type":"subtitle","codec_name":"ass","tags":{}},{"index":11,"codec_type":"subtitle","codec_name":"ass","tags":{"language":"chi-Hant-TW"}}]}`
	if err := os.WriteFile(tool, []byte("#!/bin/sh\nprintf '%s' '"+payload+"'\n"), 0700); err != nil {
		t.Fatal(err)
	}
	value := extractVideoMetadata(tool, "unused.mkv")
	a := value.AudioStreams[0]
	if a.Language != "" || a.RawLanguage == nil || *a.RawLanguage != "und" || !a.Forced || a.Title != "  Mix A  " || a.StreamID != "0x2f" || a.ChannelLayout != "5.1" || a.SampleRate != "48000" || a.Dispositions["new_role"] != 1 {
		t.Fatalf("lossy audio %+v", a)
	}
	if value.SubtitleStreams[0].RawLanguage != nil || !value.SubtitleStreams[0].LanguageKnown || value.SubtitleStreams[1].Language != "zh-hant-tw" {
		t.Fatal("language provenance lost")
	}
}

func TestMultipleSidecarsUseExactOrDelimitedLongestStem(t *testing.T) {
	paths := []string{"series/ep1.mkv", "series/ep10.mkv", "series/ep1.srt", "series/ep1.fr-CA.sdh.releaseA.ass", "series/ep1.fr.releaseB.ssa", "series/ep10.ja.srt", "series/ep100.en.srt", "other/ep1.fr.srt"}
	candidates := map[string]scannedFile{}
	for _, p := range paths {
		candidates[p] = scannedFile{id: p, relativePath: p, path: p, sha256: "revision"}
	}
	result := associateVideoSidecars(paths, candidates)
	if len(result[paths[0]]) != 3 || len(result[paths[1]]) != 1 {
		t.Fatalf("associations %+v", result)
	}
	hint := sidecarMetadata(candidates[paths[0]], candidates[paths[3]], 2)
	if hint.RawLanguage != nil || hint.LanguageHint != "fr-ca" || hint.Title != "fr-CA.sdh.releaseA" || hint.FileSHA256 != "revision" {
		t.Fatalf("sidecar %+v", hint)
	}
	paths = append(paths, "series/ep1.mp4")
	if len(associateVideoSidecars(paths, candidates)["series/ep1.mkv"]) != 0 {
		t.Fatal("ambiguous container association")
	}
}

func TestASSConversionNotPublishedAsEquivalent(t *testing.T) {
	if convertibleSubtitleCodec("ass") || convertibleSubtitleCodec("ssa") || convertibleSubtitleCodec("hdmv_pgs_subtitle") {
		t.Fatal("lossy/bitmap conversion must not be offered")
	}
	if !convertibleSubtitleCodec("subrip") {
		t.Fatal("simple text compatibility missing")
	}
	app, item := testVideoApp(t)
	item.Media.Anime.SubtitleStreams = []SubtitleStreamMetadata{{Index: 5, Codec: "ass", Title: "Animated"}, {Index: 6, Codec: "hdmv_pgs_subtitle"}}
	item.Files = append(item.Files, ItemFile{ID: "ass", Role: "subtitle", Name: "release.ass", MediaType: "text/x-ssa", ContentURL: "/original.ass", SHA256: "ass-sha"})
	response := httptest.NewRecorder()
	app.videoPlayback(response, httptest.NewRequest("GET", "/playback", nil), item)
	if !strings.Contains(response.Body.String(), "sourceTextTracks") || !strings.Contains(response.Body.String(), "/ass.source?sha=ass-sha") || strings.Contains(response.Body.String(), "stream-5.vtt") {
		t.Fatal(response.Body.String())
	}
	if playlistTitle("A\"\nB\\C") != "ABC" {
		t.Fatal("unsafe playlist title")
	}
}
