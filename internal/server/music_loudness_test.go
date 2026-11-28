package server

import (
	"encoding/binary"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// ffmpeg 8.0.1 output for `-af ebur128=peak=true -f null -` on a 3 s sine, trimmed to the tail.
const ebur128Fixture = `[Parsed_ebur128_0 @ 0xc4d418c00] t: 2.899977   TARGET:-23 LUFS    M: -21.8 S:-120.7     I: -21.8 LUFS       LRA:   0.0 LU  FTPK: -18.1 dBFS  TPK: -18.1 dBFS
[Parsed_ebur128_0 @ 0xc4d418c00] t: 2.999977   TARGET:-23 LUFS    M: -21.8 S: -21.8     I: -21.8 LUFS       LRA:  20.0 LU  FTPK: -18.1 dBFS  TPK: -18.1 dBFS
[Parsed_ebur128_0 @ 0xc4d418c00] Summary:

  Integrated loudness:
    I:         -21.8 LUFS
    Threshold: -31.8 LUFS

  Loudness range:
    LRA:        20.0 LU
    Threshold: -41.8 LUFS
    LRA low:   -41.8 LUFS
    LRA high:  -21.8 LUFS

  True peak:
    Peak:      -18.1 dBFS
[out#0/null @ 0xc4d418480] video:0KiB audio:258KiB subtitle:0KiB other streams:0KiB global headers:0KiB muxing overhead: unknown
size=N/A time=00:00:03.00 bitrate=N/A speed= 293x elapsed=0:00:00.01
`

func TestParseEBUR128Summary(t *testing.T) {
	measurement, err := parseEBUR128Summary(ebur128Fixture)
	if err != nil || measurement.integratedLUFS != -21.8 || measurement.truePeakDBTP != -18.1 {
		t.Fatalf("measurement=%+v err=%v", measurement, err)
	}
	if gain := trackLoudness(measurement); gain.TrackGainDb != 3.8 || gain.TrackPeakDbtp != -18.1 || gain.AlbumGainDb != nil {
		t.Fatalf("track loudness=%+v", gain)
	}
	silence := strings.NewReplacer("-21.8 LUFS\n    Threshold", "-70.0 LUFS\n    Threshold", "Peak:      -18.1 dBFS", "Peak:      -inf dBFS").Replace(ebur128Fixture)
	if _, err := parseEBUR128Summary(silence); err == nil {
		t.Fatal("silence must not produce a measurement")
	}
	if _, err := parseEBUR128Summary("Summary:\n  Integrated loudness:\n    I: nan LUFS\n  True peak:\n    Peak: -1.0 dBFS\n"); err == nil {
		t.Fatal("nan loudness must be rejected")
	}
	if _, err := parseEBUR128Summary("[in#0 @ 0x1] Error opening input: No such file or directory\n"); err == nil {
		t.Fatal("missing summary must be rejected")
	}
}

func TestAlbumLoudnessAggregation(t *testing.T) {
	loud := loudnessMeasurement{integratedLUFS: -10, truePeakDBTP: -1}
	quiet := loudnessMeasurement{integratedLUFS: -30, truePeakDBTP: -12}
	equal, ok := albumLoudness([]albumLoudnessTrack{{loud, 60}, {quiet, 60}})
	if !ok || math.Abs(equal.integratedLUFS-(-12.967)) > 0.01 || equal.truePeakDBTP != -1 {
		t.Fatalf("equal durations: %+v ok=%v", equal, ok)
	}
	weighted, _ := albumLoudness([]albumLoudnessTrack{{loud, 10}, {quiet, 90}})
	if math.Abs(weighted.integratedLUFS-(-19.626)) > 0.01 {
		t.Fatalf("weighted: %+v", weighted)
	}
	unknown, _ := albumLoudness([]albumLoudnessTrack{{loud, 10}, {quiet, 0}})
	if math.Abs(unknown.integratedLUFS-equal.integratedLUFS) > 1e-9 {
		t.Fatalf("unknown duration must weigh tracks equally: %+v", unknown)
	}
	single, _ := albumLoudness([]albumLoudnessTrack{{quiet, 0}})
	if single != quiet {
		t.Fatalf("single track album: %+v", single)
	}
	if _, ok := albumLoudness(nil); ok {
		t.Fatal("empty album must not aggregate")
	}
	if loudnessGainDb(-12.967) != -5.03 || loudnessGainDb(-30) != 12 {
		t.Fatalf("gain rounding: %v %v", loudnessGainDb(-12.967), loudnessGainDb(-30))
	}
}

func TestMusicScanPublishesLoudnessAndCachesByHash(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("test helper is a POSIX shell script")
	}
	root := t.TempDir()
	library := filepath.Join(root, "music")
	album := filepath.Join(library, "Artist", "Album")
	if err := os.MkdirAll(album, 0o755); err != nil {
		t.Fatal(err)
	}
	for index, name := range []string{"01 loud.mp3", "02 quiet.mp3", "03 broken.mp3"} {
		data := taggedMP3()
		data[len(data)-1] ^= byte(index + 1)
		if err := os.WriteFile(filepath.Join(album, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	runs := filepath.Join(root, "runs")
	tool := filepath.Join(root, "ffmpeg")
	script := `#!/bin/sh
echo run >> '` + runs + `'
prev=""; input=""
for arg in "$@"; do if [ "$prev" = "-i" ]; then input="$arg"; fi; prev="$arg"; done
case "$input" in
  *quiet*) I=-30.0; P=-12.0;;
  *broken*) echo "[in#0] Error opening input" >&2; exit 1;;
  *) I=-10.0; P=-1.0;;
esac
printf '[Parsed_ebur128_0 @ 0x1] t: 1.0 I: -99.0 LUFS\n[Parsed_ebur128_0 @ 0x1] Summary:\n\n  Integrated loudness:\n    I:         %s LUFS\n    Threshold: -40.0 LUFS\n\n  Loudness range:\n    LRA:        5.0 LU\n\n  True peak:\n    Peak:      %s dBFS\n' "$I" "$P" >&2
`
	if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	countRuns := func() int {
		data, _ := os.ReadFile(runs)
		return strings.Count(string(data), "run")
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), FFmpegPath: tool, FFprobePath: tool, TranscodeCache: filepath.Join(root, "cache"), Libraries: []LibraryConfig{{ID: "music", Name: "Music", Type: "music", Path: library}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if countRuns() != 3 {
		t.Fatalf("expected one ffmpeg run per track, got %d", countRuns())
	}
	loud, err := app.itemByID(stableID("music", "Artist/Album/01 loud.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	quiet, err := app.itemByID(stableID("music", "Artist/Album/02 quiet.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	broken, err := app.itemByID(stableID("music", "Artist/Album/03 broken.mp3"))
	if err != nil {
		t.Fatal(err)
	}
	if loud.Media.Music.AlbumID != quiet.Media.Music.AlbumID || broken.Media.Music.AlbumID != loud.Media.Music.AlbumID {
		t.Fatal("fixture tracks must share an album")
	}
	if l := loud.Media.Music.Loudness; l == nil || l.TrackGainDb != -8 || l.TrackPeakDbtp != -1 || l.AlbumGainDb == nil || *l.AlbumGainDb != -5.03 || l.AlbumPeakDbtp == nil || *l.AlbumPeakDbtp != -1 {
		t.Fatalf("loud track loudness=%+v", l)
	}
	if l := quiet.Media.Music.Loudness; l == nil || l.TrackGainDb != 12 || l.TrackPeakDbtp != -12 || l.AlbumGainDb == nil || *l.AlbumGainDb != -5.03 {
		t.Fatalf("quiet track loudness=%+v", l)
	}
	if broken.Media.Music.Loudness != nil {
		t.Fatalf("broken track must omit loudness, got %+v", broken.Media.Music.Loudness)
	}
	app.scanAll()
	if countRuns() != 3 {
		t.Fatalf("rescan must not re-measure unchanged or failed files, got %d runs", countRuns())
	}
	if err := app.Close(); err != nil {
		t.Fatal(err)
	}

	// A restart recovers the measurements from the previous catalog rows and
	// only retries the file that failed.
	app, err = New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	if countRuns() != 4 {
		t.Fatalf("restart must reuse published measurements, got %d runs", countRuns())
	}
	loud, err = app.itemByID(loud.ID)
	if err != nil {
		t.Fatal(err)
	}
	if l := loud.Media.Music.Loudness; l == nil || l.TrackGainDb != -8 || l.AlbumGainDb == nil || *l.AlbumGainDb != -5.03 {
		t.Fatalf("loudness after restart=%+v", l)
	}
}

func sineWAV(seconds float64, frequency float64) []byte {
	const rate = 44100
	frames := int(seconds * rate)
	data := make([]byte, 44+frames*2)
	copy(data[0:], "RIFF")
	binary.LittleEndian.PutUint32(data[4:], uint32(36+frames*2))
	copy(data[8:], "WAVEfmt ")
	binary.LittleEndian.PutUint32(data[16:], 16)
	binary.LittleEndian.PutUint16(data[20:], 1)
	binary.LittleEndian.PutUint16(data[22:], 1)
	binary.LittleEndian.PutUint32(data[24:], rate)
	binary.LittleEndian.PutUint32(data[28:], rate*2)
	binary.LittleEndian.PutUint16(data[32:], 2)
	binary.LittleEndian.PutUint16(data[34:], 16)
	copy(data[36:], "data")
	binary.LittleEndian.PutUint32(data[40:], uint32(frames*2))
	for i := range frames {
		sample := math.Sin(2 * math.Pi * frequency * float64(i) / rate)
		binary.LittleEndian.PutUint16(data[44+i*2:], uint16(int16(sample*32767)))
	}
	return data
}

func TestMeasureLoudnessWithRealFFmpeg(t *testing.T) {
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg is not installed")
	}
	path := filepath.Join(t.TempDir(), "sine.wav")
	if err := os.WriteFile(path, sineWAV(3, 440), 0o644); err != nil {
		t.Fatal(err)
	}
	measurement, err := measureLoudnessWithFFmpeg(ffmpeg, path)
	if err != nil {
		t.Fatal(err)
	}
	// A full-scale sine measures about -3.7 LUFS and peaks at 0 dBTP.
	if measurement.integratedLUFS < -5 || measurement.integratedLUFS > -2.5 || measurement.truePeakDBTP < -0.5 || measurement.truePeakDBTP > 0.5 {
		t.Fatalf("unexpected measurement %+v", measurement)
	}
	if _, err := measureLoudnessWithFFmpeg(ffmpeg, filepath.Join(t.TempDir(), "missing.wav")); err == nil {
		t.Fatal("missing file must fail")
	}
}
