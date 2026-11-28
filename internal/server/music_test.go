package server

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func id3Frame(id string, data []byte) []byte {
	frame := make([]byte, 10+len(data))
	copy(frame, id)
	binary.BigEndian.PutUint32(frame[4:8], uint32(len(data)))
	copy(frame[10:], data)
	return frame
}

func id3Text(value string) []byte { return append([]byte{3}, []byte(value)...) }

func synchsafe(value int) []byte {
	return []byte{byte(value >> 21 & 0x7f), byte(value >> 14 & 0x7f), byte(value >> 7 & 0x7f), byte(value & 0x7f)}
}

func taggedMP3() []byte {
	body := bytes.Join([][]byte{
		id3Frame("TIT2", id3Text("Tagged Track")),
		id3Frame("TPE1", id3Text("Track Artist")),
		id3Frame("TPE2", id3Text("Album Artist")),
		id3Frame("TALB", id3Text("Tagged Album")),
		id3Frame("TRCK", id3Text("3/12")),
		id3Frame("TCON", id3Text("Rock; Pop")),
		id3Frame("TYER", id3Text("2024")),
		id3Frame("APIC", append([]byte{3}, append([]byte("image/jpeg\x00\x03\x00"), []byte("picture-data")...)...)),
	}, nil)
	header := append([]byte("ID3\x03\x00\x00"), synchsafe(len(body))...)
	data := append(header, body...)
	frame := make([]byte, 417)
	copy(frame, []byte{0xff, 0xfb, 0x90, 0x64}) // MPEG-1 Layer III, 128 kbps, 44.1 kHz.
	for range 100 {
		data = append(data, frame...)
	}
	return data
}

func TestMusicScanReadsTagsIgnoresAppleDoubleAndPublishesArtwork(t *testing.T) {
	root := t.TempDir()
	library := filepath.Join(root, "music")
	album := filepath.Join(library, "Folder Artist", "Folder Album")
	if err := os.MkdirAll(album, 0o755); err != nil {
		t.Fatal(err)
	}
	track := filepath.Join(album, "03 track.mp3")
	if err := os.WriteFile(track, taggedMP3(), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(album, "._03 track.mp3"), taggedMP3(), 0o644); err != nil {
		t.Fatal(err)
	}
	for name, data := range map[string]string{
		"cover.jpg":       "folder-cover",
		"spine.png":       "album-spine",
		"back cover.webp": "album-back",
		"booklet.jpeg":    "album-booklet",
		"disc.jpg":        "album-disc",
	} {
		if err := os.WriteFile(filepath.Join(album, name), []byte(data), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(library, "Folder Artist", "artist poster.jpg"), []byte("artist-poster"), 0o644); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "music", Name: "Music", Type: "music", Path: library}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()

	var count int
	if err := app.db.QueryRow("SELECT count(*) FROM items WHERE type='music'").Scan(&count); err != nil || count != 1 {
		t.Fatalf("music item count=%d err=%v", count, err)
	}
	item, err := app.itemByID(stableID("music", "Folder Artist/Folder Album/03 track.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	music := item.Media.Music
	if item.Title != "Tagged Track" || music == nil || music.Artist != "Track Artist" || music.AlbumArtist != "Album Artist" || music.Album != "Tagged Album" || music.TrackNumber != 3 || music.TrackTotal != 12 || music.Year != 2024 || music.DurationSeconds < 2.5 || music.ArtistID == "" || music.AlbumID == "" {
		t.Fatalf("unexpected music item: %#v music=%#v", item, music)
	}
	if len(item.Assets["cover"]) != 2 || len(item.Assets["background"]) != 1 || len(item.Assets["spine"]) != 1 || len(item.Assets["back"]) != 1 || len(item.Assets["booklet"]) != 1 || len(item.Assets["disc"]) != 1 {
		t.Fatalf("music assets=%#v", item.Assets)
	}

	request := httptest.NewRequest(http.MethodGet, item.Assets["cover"][1], nil)
	recorder := httptest.NewRecorder()
	app.Handler().ServeHTTP(recorder, request)
	response := recorder.Result()
	defer response.Body.Close()
	data, _ := io.ReadAll(response.Body)
	if response.StatusCode != http.StatusOK || response.Header.Get("Content-Type") != "image/jpeg" || string(data) != "picture-data" {
		t.Fatalf("embedded cover status=%d type=%q body=%q", response.StatusCode, response.Header.Get("Content-Type"), data)
	}
}

func TestMusicRescanRehashesSameSizeSameMTimeReplacement(t *testing.T) {
	root := t.TempDir()
	library := filepath.Join(root, "music")
	album := filepath.Join(library, "Artist", "Album")
	if err := os.MkdirAll(album, 0o755); err != nil {
		t.Fatal(err)
	}
	track := filepath.Join(album, "track.mp3")
	original := taggedMP3()
	mtime := time.Unix(1_700_000_000, 0)
	if err := os.WriteFile(track, original, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(track, mtime, mtime); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "music", Name: "Music", Type: "music", Path: library}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	id := stableID("music", "Artist/Album/track.mp3")
	first, err := app.itemByID(id)
	if err != nil {
		t.Fatal(err)
	}
	replacement := append([]byte(nil), original...)
	replacement[len(replacement)-1] ^= 0xff
	if err := os.WriteFile(track, replacement, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(track, mtime, mtime); err != nil {
		t.Fatal(err)
	}
	app.scanAll()
	second, err := app.itemByID(id)
	if err != nil {
		t.Fatal(err)
	}
	if first.Size != second.Size || first.MTime != second.MTime || first.SHA256 == second.SHA256 {
		t.Fatalf("music revision first=%+v second=%+v", first.Files[0], second.Files[0])
	}
}

func TestMusicArtworkStaysInsideLibraryAndRejectsSymlinks(t *testing.T) {
	root := t.TempDir()
	library := filepath.Join(root, "music")
	if err := os.MkdirAll(library, 0o755); err != nil {
		t.Fatal(err)
	}
	track := filepath.Join(library, "track.mp3")
	if err := os.WriteFile(track, taggedMP3(), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "poster.jpg"), []byte("outside"), 0o644); err != nil {
		t.Fatal(err)
	}
	assets := discoverAssetPaths(LibraryConfig{Type: "music", Path: library}, track, "", false)
	if len(assets["background"]) != 0 {
		t.Fatalf("root track exposed parent artwork: %#v", assets)
	}
	outside := filepath.Join(root, "outside.jpg")
	if err := os.WriteFile(outside, []byte("outside"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(library, "cover.jpg")); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}
	assets = discoverAssetPaths(LibraryConfig{Type: "music", Path: library}, track, "", false)
	if len(assets["cover"]) != 0 {
		t.Fatalf("symlink artwork was published: %#v", assets)
	}
}

func TestMalformedWAVAndOggCodecDetection(t *testing.T) {
	wav := filepath.Join(t.TempDir(), "malformed.wav")
	data := make([]byte, 20)
	copy(data, "RIFF")
	copy(data[8:], "WAVEfmt ")
	binary.LittleEndian.PutUint32(data[16:], ^uint32(0))
	if err := os.WriteFile(wav, data, 0o644); err != nil {
		t.Fatal(err)
	}
	if duration := wavDuration(wav); duration != 0 {
		t.Fatalf("malformed WAV duration=%v", duration)
	}
	opus := filepath.Join(t.TempDir(), "track.ogg")
	if err := os.WriteFile(opus, append([]byte("OggS"), []byte("OpusHead")...), 0o644); err != nil {
		t.Fatal(err)
	}
	if codec := musicCodec(opus); codec != "opus" {
		t.Fatalf("Ogg Opus codec=%q", codec)
	}
	vorbis := filepath.Join(t.TempDir(), "track.ogg")
	if err := os.WriteFile(vorbis, append([]byte("OggS"), []byte("\x01vorbis")...), 0o644); err != nil {
		t.Fatal(err)
	}
	if codec := musicCodec(vorbis); codec != "vorbis" {
		t.Fatalf("Ogg Vorbis codec=%q", codec)
	}
}

func TestAudioContainerDurationsAndMusicSidecarOverride(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tone.wav")
	data := make([]byte, 44+8000)
	copy(data, "RIFF")
	binary.LittleEndian.PutUint32(data[4:8], uint32(len(data)-8))
	copy(data[8:], "WAVEfmt ")
	binary.LittleEndian.PutUint32(data[16:20], 16)
	binary.LittleEndian.PutUint16(data[20:22], 1)
	binary.LittleEndian.PutUint16(data[22:24], 1)
	binary.LittleEndian.PutUint32(data[24:28], 8000)
	binary.LittleEndian.PutUint32(data[28:32], 8000)
	binary.LittleEndian.PutUint16(data[32:34], 1)
	binary.LittleEndian.PutUint16(data[34:36], 8)
	copy(data[36:], "data")
	binary.LittleEndian.PutUint32(data[40:44], 8000)
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
	if got := musicDuration(path); got != 1 {
		t.Fatalf("WAV duration=%v", got)
	}
	flacPath := filepath.Join(t.TempDir(), "tone.flac")
	flac := make([]byte, 42)
	copy(flac, "fLaC")
	flac[4], flac[7] = 0x80, 34
	streamInfo := uint64(44100)<<44 | uint64(1-1)<<41 | uint64(16-1)<<36 | uint64(88200)
	binary.BigEndian.PutUint64(flac[18:26], streamInfo)
	if err := os.WriteFile(flacPath, flac, 0o644); err != nil {
		t.Fatal(err)
	}
	if got := musicDuration(flacPath); got != 2 {
		t.Fatalf("FLAC duration=%v", got)
	}
	base := MediaMetadata{Music: &MusicMetadata{Artist: "Embedded", Album: "Album"}}
	got := mergeMediaMetadata("music", base, sidecar{Artist: "Override", AlbumArtist: "Various", Album: "Compilation", Genres: []string{"Jazz"}, TrackNumber: 4}, "", 0).Music
	encoded, _ := json.Marshal(got)
	if got.Artist != "Override" || got.AlbumArtist != "Various" || got.Album != "Compilation" || got.TrackNumber != 4 || got.ArtistID == "" || got.AlbumID == "" || !bytes.Contains(encoded, []byte(`"genres":["Jazz"]`)) {
		t.Fatalf("music sidecar merge=%s", encoded)
	}
}

func TestMusicMetadataIsReusedAfterRestartAndDroppedWithItsFile(t *testing.T) {
	root := t.TempDir()
	library := filepath.Join(root, "music")
	album := filepath.Join(library, "Artist", "Album")
	if err := os.MkdirAll(album, 0o755); err != nil {
		t.Fatal(err)
	}
	track := filepath.Join(album, "track.mp3")
	if err := os.WriteFile(track, taggedMP3(), 0o644); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "music", Name: "Music", Type: "music", Path: library}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	// Mark the stored extraction so a restart that reads the file again would show.
	if _, err := app.db.Exec("UPDATE file_metadata SET value_json=json_set(value_json,'$.Media.music.album','Stored Album')"); err != nil {
		t.Fatal(err)
	}
	app.Close()
	restarted, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer restarted.Close()
	item, err := restarted.itemByID(stableID("music", "Artist/Album/track.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	if item.Media.Music == nil || item.Media.Music.Album != "Stored Album" {
		t.Fatalf("restart re-extracted the unchanged track: %+v", item.Media.Music)
	}
	if err := os.Remove(track); err != nil {
		t.Fatal(err)
	}
	restarted.scanAll()
	var rows int
	if err := restarted.db.QueryRow("SELECT COUNT(*) FROM file_metadata").Scan(&rows); err != nil || rows != 0 {
		t.Fatalf("stored metadata for a removed file: %d rows, %v", rows, err)
	}
}
