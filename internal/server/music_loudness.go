package server

import (
	"bufio"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"math"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Music loudness normalization. At scan time the server measures each track's
// EBU R128 integrated loudness and true peak with the configured ffmpeg and
// publishes gains against a -18 LUFS target as media.music.loudness. Album
// gain uses the duration-weighted power mean of the album's track loudness.
// Measurements are cached by file SHA-256, in memory and through the previous
// catalog row, so a rescan only measures new or changed bytes.
const (
	musicLoudnessTargetLUFS = -18.0
	musicLoudnessWorkers    = 2
	musicLoudnessTimeout    = 10 * time.Minute
	musicLoudnessSilence    = -70.0 // ffmpeg's integrated floor; nothing to normalize below it.
)

type MusicLoudness struct {
	TrackGainDb   float64  `json:"trackGainDb"`
	TrackPeakDbtp float64  `json:"trackPeakDbtp"`
	AlbumGainDb   *float64 `json:"albumGainDb,omitempty"`
	AlbumPeakDbtp *float64 `json:"albumPeakDbtp,omitempty"`
}

type loudnessMeasurement struct {
	integratedLUFS float64
	truePeakDBTP   float64
}

// measureMusicLoudness is replaced in tests that do not drive a real ffmpeg.
var measureMusicLoudness = measureLoudnessWithFFmpeg

func measureLoudnessWithFFmpeg(ffmpegPath, path string) (loudnessMeasurement, error) {
	ctx, cancel := context.WithTimeout(context.Background(), musicLoudnessTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, ffmpegPath, "-nostdin", "-hide_banner", "-nostats", "-i", path, "-vn", "-sn", "-dn", "-af", "ebur128=peak=true", "-f", "null", "-")
	stderr, err := cmd.StderrPipe()
	if err != nil {
		return loudnessMeasurement{}, err
	}
	if err = cmd.Start(); err != nil {
		return loudnessMeasurement{}, err
	}
	// The filter logs one line per 100 ms of audio before the summary, so keep
	// only the summary and a short tail for error messages.
	var summary strings.Builder
	var tail []string
	inSummary := false
	scanner := bufio.NewScanner(stderr)
	scanner.Buffer(make([]byte, 64<<10), 1<<20)
	for scanner.Scan() {
		line := scanner.Text()
		if strings.Contains(line, "Summary:") {
			inSummary = true
			summary.Reset()
		}
		if inSummary && summary.Len() < 16<<10 {
			summary.WriteString(line)
			summary.WriteByte('\n')
		}
		if len(tail) >= 8 {
			tail = tail[1:]
		}
		tail = append(tail, line)
	}
	if waitErr := cmd.Wait(); waitErr != nil {
		return loudnessMeasurement{}, fmt.Errorf("ffmpeg: %w: %.512s", waitErr, strings.Join(tail, " | "))
	}
	return parseEBUR128Summary(summary.String())
}

// parseEBUR128Summary reads the integrated loudness and true peak from the
// summary block that ffmpeg's ebur128 filter prints when the input ends.
func parseEBUR128Summary(output string) (loudnessMeasurement, error) {
	if index := strings.LastIndex(output, "Summary:"); index >= 0 {
		output = output[index:]
	}
	var result loudnessMeasurement
	var haveIntegrated, havePeak bool
	section := ""
	for _, line := range strings.Split(output, "\n") {
		line = strings.TrimSpace(line)
		switch {
		case strings.HasPrefix(line, "Integrated loudness:"):
			section = "integrated"
		case strings.HasPrefix(line, "Loudness range:"):
			section = "range"
		case strings.HasPrefix(line, "True peak:"):
			section = "peak"
		case strings.HasPrefix(line, "Sample peak:"):
			section = "sample"
		case section == "integrated" && strings.HasPrefix(line, "I:"):
			result.integratedLUFS, haveIntegrated = parseLoudnessValue(strings.TrimPrefix(line, "I:"))
		case section == "peak" && strings.HasPrefix(line, "Peak:"):
			result.truePeakDBTP, havePeak = parseLoudnessValue(strings.TrimPrefix(line, "Peak:"))
		}
	}
	if !haveIntegrated || !havePeak {
		return loudnessMeasurement{}, errors.New("ebur128 summary not found in ffmpeg output")
	}
	if result.integratedLUFS <= musicLoudnessSilence {
		return loudnessMeasurement{}, errors.New("no measurable loudness")
	}
	return result, nil
}

func parseLoudnessValue(text string) (float64, bool) {
	fields := strings.Fields(text)
	if len(fields) == 0 {
		return 0, false
	}
	value, err := strconv.ParseFloat(fields[0], 64)
	if err != nil || math.IsNaN(value) || math.IsInf(value, 0) {
		return 0, false
	}
	return value, true
}

type albumLoudnessTrack struct {
	measurement     loudnessMeasurement
	durationSeconds float64
}

// albumLoudness combines track measurements into the album's integrated
// loudness and true peak. Loudness is the power mean of the per-track values
// weighted by duration, which matches a whole-album measurement except for
// gating across tracks. When any duration is unknown, tracks weigh equally.
func albumLoudness(tracks []albumLoudnessTrack) (loudnessMeasurement, bool) {
	if len(tracks) == 0 {
		return loudnessMeasurement{}, false
	}
	weighted := true
	for _, track := range tracks {
		if !(track.durationSeconds > 0) {
			weighted = false
		}
	}
	var energy, weight float64
	peak := math.Inf(-1)
	for _, track := range tracks {
		w := 1.0
		if weighted {
			w = track.durationSeconds
		}
		energy += w * math.Pow(10, track.measurement.integratedLUFS/10)
		weight += w
		peak = max(peak, track.measurement.truePeakDBTP)
	}
	return loudnessMeasurement{integratedLUFS: 10 * math.Log10(energy/weight), truePeakDBTP: peak}, true
}

func loudnessGainDb(integratedLUFS float64) float64 {
	return roundLoudness(musicLoudnessTargetLUFS - integratedLUFS)
}

func roundLoudness(value float64) float64 {
	return math.Round(value*100) / 100
}

func trackLoudness(measurement loudnessMeasurement) *MusicLoudness {
	return &MusicLoudness{TrackGainDb: loudnessGainDb(measurement.integratedLUFS), TrackPeakDbtp: roundLoudness(measurement.truePeakDBTP)}
}

// measureLibraryLoudness returns measurements by file SHA-256 for every track
// it could measure, running at most musicLoudnessWorkers ffmpeg processes at
// once. Failures are logged once per file and never fail the scan.
func (a *App) measureLibraryLoudness(lib LibraryConfig, items []scannedItem) map[string]loudnessMeasurement {
	ffmpegPath := a.configSnapshot().FFmpegPath
	if ffmpegPath == "" {
		if !a.musicLoudnessWarned {
			a.musicLoudnessWarned = true
			log.Printf("music loudness: ffmpegPath is not configured; tracks are published without loudness metadata")
		}
		return nil
	}
	if a.musicLoudness == nil {
		a.musicLoudness = map[string]loudnessMeasurement{}
		a.musicLoudnessFailed = map[string]bool{}
	}
	a.seedMusicLoudness(lib.ID)
	type job struct{ hash, path string }
	var pending []job
	queued := map[string]bool{}
	for _, item := range items {
		hash := item.primary.sha256
		if _, ok := a.musicLoudness[hash]; ok || a.musicLoudnessFailed[hash] || queued[hash] {
			continue
		}
		queued[hash] = true
		pending = append(pending, job{hash, item.primary.path})
	}
	if len(pending) > 0 {
		if len(a.musicLoudnessFailed) > 4096 {
			a.musicLoudnessFailed = map[string]bool{}
		}
		jobs := make(chan job)
		var mu sync.Mutex
		var wg sync.WaitGroup
		for range min(musicLoudnessWorkers, len(pending)) {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for work := range jobs {
					measurement, err := measureMusicLoudness(ffmpegPath, work.path)
					mu.Lock()
					if err != nil {
						a.musicLoudnessFailed[work.hash] = true
						log.Printf("music loudness %s: %v", work.path, err)
					} else {
						a.musicLoudness[work.hash] = measurement
					}
					mu.Unlock()
				}
			}()
		}
		for _, work := range pending {
			jobs <- work
		}
		close(jobs)
		wg.Wait()
	}
	result := make(map[string]loudnessMeasurement, len(items))
	for _, item := range items {
		if measurement, ok := a.musicLoudness[item.primary.sha256]; ok {
			result[item.primary.sha256] = measurement
		}
	}
	return result
}

// seedMusicLoudness recovers measurements published by an earlier scan so a
// restart does not re-run ffmpeg over unchanged files.
func (a *App) seedMusicLoudness(libraryID string) {
	if a.musicLoudnessSeeded == nil {
		a.musicLoudnessSeeded = map[string]bool{}
	}
	if a.musicLoudnessSeeded[libraryID] {
		return
	}
	a.musicLoudnessSeeded[libraryID] = true
	rows, err := a.db.Query(`SELECT f.sha256, json_extract(i.metadata_json,'$.music.loudness.trackGainDb'), json_extract(i.metadata_json,'$.music.loudness.trackPeakDbtp')
FROM items i JOIN item_files f ON f.item_id=i.id AND f.role='primary'
WHERE i.library_id=? AND i.type='music' AND json_extract(i.metadata_json,'$.music.loudness') IS NOT NULL`, libraryID)
	if err != nil {
		log.Printf("music loudness: load cached measurements: %v", err)
		return
	}
	defer rows.Close()
	for rows.Next() {
		var hash string
		var gain, peak sql.NullFloat64
		if rows.Scan(&hash, &gain, &peak) != nil || !gain.Valid || !peak.Valid {
			continue
		}
		if _, ok := a.musicLoudness[hash]; !ok {
			a.musicLoudness[hash] = loudnessMeasurement{integratedLUFS: musicLoudnessTargetLUFS - gain.Float64, truePeakDBTP: peak.Float64}
		}
	}
}

// applyMusicLoudness publishes track gains and album gains across all tracks
// that share an album ID in the library, then refreshes the media JSON.
func applyMusicLoudness(prepared []preparedScannedItem, measurements map[string]loudnessMeasurement) {
	albums := map[string][]int{}
	for index := range prepared {
		music := prepared[index].media.Music
		if music == nil {
			continue
		}
		measurement, ok := measurements[prepared[index].scanned.primary.sha256]
		if !ok {
			music.Loudness = nil
			continue
		}
		music.Loudness = trackLoudness(measurement)
		albums[music.AlbumID] = append(albums[music.AlbumID], index)
	}
	for _, indexes := range albums {
		tracks := make([]albumLoudnessTrack, 0, len(indexes))
		for _, index := range indexes {
			music := prepared[index].media.Music
			tracks = append(tracks, albumLoudnessTrack{measurements[prepared[index].scanned.primary.sha256], music.DurationSeconds})
		}
		album, ok := albumLoudness(tracks)
		if !ok {
			continue
		}
		for _, index := range indexes {
			gain, peak := loudnessGainDb(album.integratedLUFS), roundLoudness(album.truePeakDBTP)
			prepared[index].media.Music.Loudness.AlbumGainDb = &gain
			prepared[index].media.Music.Loudness.AlbumPeakDbtp = &peak
		}
	}
}
