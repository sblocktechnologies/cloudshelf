package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	maxVideoStateBody = 32 << 10
	maxVideoHistory   = 500
	maxSubtitleBytes  = 16 << 20
	hlsProfile        = "h264-aac-fmp4-v3"
	// hlsAppleProfile copies HEVC or H.264 video unchanged for AVFoundation clients,
	// which play HEVC in fragmented MP4 but cannot open Matroska directly.
	hlsAppleProfile = "apple-copy-fmp4-v4"
)

type videoProgressDTO struct {
	ItemID          string  `json:"itemId"`
	FileSHA256      string  `json:"fileSha256"`
	PositionSeconds float64 `json:"positionSeconds"`
	DurationSeconds float64 `json:"durationSeconds"`
	Completed       bool    `json:"completed"`
	Revision        int64   `json:"revision"`
	UpdatedAt       string  `json:"updatedAt"`
}

type videoHistoryDTO struct {
	ItemID    string `json:"itemId"`
	WatchedAt string `json:"watchedAt"`
}
type videoStateDTO struct {
	Items     []videoProgressDTO `json:"items"`
	History   []videoHistoryDTO  `json:"history"`
	Favorites []string           `json:"favorites"`
}

type progressWrite struct {
	FileSHA256      string  `json:"fileSha256"`
	PositionSeconds float64 `json:"positionSeconds"`
	DurationSeconds float64 `json:"durationSeconds"`
	Completed       bool    `json:"completed"`
	Revision        *int64  `json:"revision,omitempty"`
}

func (a *App) videoRoutes(w http.ResponseWriter, r *http.Request) {
	rest := strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/v1/video/"), "/")
	parts := strings.Split(rest, "/")
	if rest == "state" && r.Method == http.MethodGet {
		a.writeVideoState(w)
		return
	}
	if len(parts) == 2 && parts[0] == "progress" && r.Method == http.MethodPut {
		a.putVideoProgress(w, r, parts[1])
		return
	}
	if len(parts) == 2 && parts[0] == "progress" && r.Method == http.MethodDelete {
		_, err := a.db.Exec("DELETE FROM video_watch_state WHERE item_id=?", parts[1])
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		w.WriteHeader(204)
		return
	}
	if len(parts) == 2 && parts[0] == "favorites" && (r.Method == http.MethodPut || r.Method == http.MethodDelete) {
		a.videoFavorite(w, r, parts[1])
		return
	}
	if len(parts) == 4 && parts[0] == "hls" {
		a.serveHLS(w, r, parts[1], parts[2], hlsProfile, parts[3])
		return
	}
	if len(parts) == 5 && parts[0] == "hls" && parts[3] == "apple" {
		a.serveHLS(w, r, parts[1], parts[2], hlsAppleProfile, parts[4])
		return
	}
	if len(parts) == 3 && parts[0] == "subtitles" {
		a.serveVideoSubtitle(w, r, parts[1], parts[2])
		return
	}
	http.NotFound(w, r)
}

func (a *App) videoState() (videoStateDTO, error) {
	state := videoStateDTO{Items: []videoProgressDTO{}, History: []videoHistoryDTO{}, Favorites: []string{}}
	rows, err := a.db.Query("SELECT item_id,file_sha256,position_seconds,duration_seconds,completed,revision,updated_at FROM video_watch_state ORDER BY updated_at DESC,item_id")
	if err != nil {
		return state, err
	}
	for rows.Next() {
		var v videoProgressDTO
		if err := rows.Scan(&v.ItemID, &v.FileSHA256, &v.PositionSeconds, &v.DurationSeconds, &v.Completed, &v.Revision, &v.UpdatedAt); err != nil {
			rows.Close()
			return state, err
		}
		state.Items = append(state.Items, v)
	}
	if err = rows.Close(); err != nil {
		return state, err
	}
	rows, err = a.db.Query("SELECT item_id,watched_at FROM video_watch_history ORDER BY watched_at DESC,item_id LIMIT ?", maxVideoHistory)
	if err != nil {
		return state, err
	}
	for rows.Next() {
		var v videoHistoryDTO
		if err := rows.Scan(&v.ItemID, &v.WatchedAt); err != nil {
			rows.Close()
			return state, err
		}
		state.History = append(state.History, v)
	}
	if err = rows.Close(); err != nil {
		return state, err
	}
	rows, err = a.db.Query("SELECT series_id FROM video_series_favorites ORDER BY created_at DESC,series_id")
	if err != nil {
		return state, err
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return state, err
		}
		state.Favorites = append(state.Favorites, id)
	}
	return state, rows.Err()
}
func (a *App) writeVideoState(w http.ResponseWriter) {
	state, err := a.videoState()
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	writeJSON(w, 200, envelope{"cloudshelf/v1", state})
}

func decodeVideoBody(w http.ResponseWriter, r *http.Request, target any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxVideoStateBody)
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(target); err != nil {
		return fmt.Errorf("invalid JSON: %w", err)
	}
	if decoder.Decode(&struct{}{}) == nil {
		return errors.New("invalid JSON: multiple values")
	}
	return nil
}
func (a *App) putVideoProgress(w http.ResponseWriter, r *http.Request, itemID string) {
	var body progressWrite
	if err := decodeVideoBody(w, r, &body); err != nil {
		writeJSON(w, 400, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}
	if !finite(body.PositionSeconds) || !finite(body.DurationSeconds) || body.PositionSeconds < 0 || body.DurationSeconds <= 0 || body.DurationSeconds > 7*24*60*60 || body.PositionSeconds > body.DurationSeconds+30 {
		writeJSON(w, 400, envelope{"cloudshelf/v1", map[string]string{"error": "invalid playback progress"}})
		return
	}
	tx, err := a.db.Begin()
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	defer tx.Rollback()
	var itemType, currentSHA string
	err = tx.QueryRow("SELECT i.type,f.sha256 FROM items i JOIN item_files f ON f.item_id=i.id AND f.role='primary' WHERE i.id=?", itemID).Scan(&itemType, &currentSHA)
	if errors.Is(err, sql.ErrNoRows) {
		http.NotFound(w, r)
		return
	}
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	if itemType != "anime" {
		writeJSON(w, 400, envelope{"cloudshelf/v1", map[string]string{"error": "item is not video"}})
		return
	}
	if !strings.EqualFold(body.FileSHA256, currentSHA) {
		writeJSON(w, 409, envelope{"cloudshelf/v1", map[string]string{"error": "video revision changed"}})
		return
	}
	var current videoProgressDTO
	err = tx.QueryRow("SELECT item_id,file_sha256,position_seconds,duration_seconds,completed,revision,updated_at FROM video_watch_state WHERE item_id=?", itemID).Scan(&current.ItemID, &current.FileSHA256, &current.PositionSeconds, &current.DurationSeconds, &current.Completed, &current.Revision, &current.UpdatedAt)
	if err != nil && err != sql.ErrNoRows {
		http.Error(w, err.Error(), 500)
		return
	}
	if err == nil && current.FileSHA256 == body.FileSHA256 && current.PositionSeconds == body.PositionSeconds && current.DurationSeconds == body.DurationSeconds && current.Completed == body.Completed {
		writeJSON(w, 200, envelope{"cloudshelf/v1", current})
		return
	}
	if err == nil && body.Revision != nil && *body.Revision != current.Revision {
		writeJSON(w, 409, envelope{"cloudshelf/v1", map[string]string{"error": "watch state revision changed"}})
		return
	}
	revision := int64(1)
	if err == nil {
		revision = current.Revision + 1
	}
	now := time.Now().UTC().Format(time.RFC3339Nano)
	_, err = tx.Exec(`INSERT INTO video_watch_state(item_id,file_sha256,position_seconds,duration_seconds,completed,revision,updated_at) VALUES(?,?,?,?,?,?,?) ON CONFLICT(item_id) DO UPDATE SET file_sha256=excluded.file_sha256,position_seconds=excluded.position_seconds,duration_seconds=excluded.duration_seconds,completed=excluded.completed,revision=excluded.revision,updated_at=excluded.updated_at`, itemID, currentSHA, body.PositionSeconds, body.DurationSeconds, body.Completed, revision, now)
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	if body.PositionSeconds > 0 || body.Completed {
		_, err = tx.Exec(`INSERT INTO video_watch_history(item_id,watched_at) VALUES(?,?) ON CONFLICT(item_id) DO UPDATE SET watched_at=excluded.watched_at`, itemID, now)
	}
	if err == nil {
		_, err = tx.Exec("DELETE FROM video_watch_history WHERE item_id NOT IN (SELECT item_id FROM video_watch_history ORDER BY watched_at DESC,item_id LIMIT ?)", maxVideoHistory)
	}
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	if err = tx.Commit(); err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	writeJSON(w, 200, envelope{"cloudshelf/v1", videoProgressDTO{itemID, currentSHA, body.PositionSeconds, body.DurationSeconds, body.Completed, revision, now}})
}
func finite(v float64) bool { return !math.IsNaN(v) && !math.IsInf(v, 0) }

func (a *App) videoFavorite(w http.ResponseWriter, r *http.Request, seriesID string) {
	if len(seriesID) != 24 {
		http.NotFound(w, r)
		return
	}
	if r.Method == http.MethodPut {
		rows, err := a.db.Query("SELECT metadata_json FROM items WHERE type='anime'")
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		found := false
		for rows.Next() {
			var raw string
			_ = rows.Scan(&raw)
			var media MediaMetadata
			if json.Unmarshal([]byte(raw), &media) == nil && media.Anime != nil && media.Anime.SeriesID == seriesID {
				found = true
				break
			}
		}
		rows.Close()
		if !found {
			http.NotFound(w, r)
			return
		}
		_, err = a.db.Exec("INSERT INTO video_series_favorites(series_id,created_at) VALUES(?,?) ON CONFLICT(series_id) DO NOTHING", seriesID, time.Now().UTC().Format(time.RFC3339Nano))
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
	} else {
		_, err := a.db.Exec("DELETE FROM video_series_favorites WHERE series_id=?", seriesID)
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
	}
	w.WriteHeader(204)
}

func (a *App) videoPlayback(w http.ResponseWriter, r *http.Request, item Item) {
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		http.Error(w, "method not allowed", 405)
		return
	}
	if item.Type != "anime" {
		http.NotFound(w, r)
		return
	}
	direct := item.FileURL
	if strings.HasPrefix(direct, "/") {
		direct = baseURL(r) + direct
	}
	audioStreams, subtitleStreams := []AudioStreamMetadata{}, []SubtitleStreamMetadata{}
	if item.Media.Anime != nil {
		audioStreams, subtitleStreams = item.Media.Anime.AudioStreams, item.Media.Anime.SubtitleStreams
	}
	data := map[string]any{"itemId": item.ID, "fileSha256": item.SHA256, "directUrl": direct, "directMediaType": item.MediaType, "directPlaySupported": browserCompatibleVideo(item) || unprobedDirectVideo(item), "hlsAvailable": a.hls != nil, "audioStreams": audioStreams, "subtitleStreams": subtitleStreams}
	if a.hls != nil {
		data["hlsAudioTrackCount"] = min(len(audioStreams), 16)
		data["hlsMasterUrl"] = fmt.Sprintf("%s/api/v1/video/hls/%s/%s/master.m3u8", baseURL(r), item.ID, item.SHA256)
		if appleCopyCompatibleVideo(item) {
			data["hlsAppleMasterUrl"] = fmt.Sprintf("%s/api/v1/video/hls/%s/%s/apple/master.m3u8", baseURL(r), item.ID, item.SHA256)
		}
	}
	data["hlsLimitations"] = []string{"At most 16 audio tracks", "Embedded subtitles and fonts are omitted", "Video may be transcoded; non-AAC audio is converted to AAC"}
	data["hlsAudioStreams"] = audioStreams[:min(len(audioStreams), 16)]
	renditions := []map[string]any{}
	for index, stream := range audioStreams[:min(len(audioStreams), 16)] {
		renditions = append(renditions, map[string]any{"rendition": fmt.Sprintf("audio%d.m3u8", index), "source": stream, "deliveredCodec": "aac", "converted": stream.Codec != "aac"})
	}
	data["hlsAudioRenditions"] = renditions
	tracks := []map[string]any{}
	sourceTracks := []map[string]any{}
	for _, f := range item.Files {
		if f.Role == "primary" {
			data["fileId"] = f.ID
		}
		if f.Role == "subtitle" {
			url := fmt.Sprintf("%s/api/v1/video/subtitles/%s/%s.source?sha=%s", baseURL(r), item.ID, f.ID, f.SHA256)
			sourceTracks = append(sourceTracks, map[string]any{"fileId": f.ID, "fileSha256": f.SHA256, "name": f.Name, "url": url, "mediaType": f.MediaType, "origin": "external"})
		}
		if f.Role == "subtitle" && (f.MediaType == "text/vtt" || f.MediaType == "application/x-subrip") {
			tracks = append(tracks, map[string]any{"fileId": f.ID, "name": f.Name, "url": fmt.Sprintf("%s/api/v1/video/subtitles/%s/%s.vtt?sha=%s", baseURL(r), item.ID, f.ID, f.SHA256)})
		}
	}
	if a.hls != nil {
		for _, stream := range subtitleStreams {
			if !stream.External && convertibleSubtitleCodec(stream.Codec) {
				name := firstValue(stream.Title, stream.Language, fmt.Sprintf("Subtitle %d", stream.Index))
				tracks = append(tracks, map[string]any{"fileId": fmt.Sprintf("stream-%d", stream.Index), "name": name, "url": fmt.Sprintf("%s/api/v1/video/subtitles/%s/stream-%d.vtt?sha=%s", baseURL(r), item.ID, stream.Index, item.SHA256)})
			}
		}
	}
	data["sourceTextTracks"] = sourceTracks
	data["textTracks"] = tracks
	data["textTrackProvenance"] = "Compatibility representations only. Prefer embedded tracks or sourceTextTracks for direct playback."
	writeJSON(w, 200, envelope{"cloudshelf/v1", data})
}

func browserCompatibleVideo(item Item) bool {
	if item.MediaType != "video/mp4" || !hlsCopyCompatibleVideo(item) {
		return false
	}
	audioStreams := item.Media.Anime.AudioStreams
	for index, audio := range audioStreams {
		selected := audio.Default || index == 0 && !hasDefaultAudio(audioStreams)
		if selected && audio.Codec != "aac" && audio.Codec != "mp3" {
			return false
		}
	}
	return true
}

// unprobedDirectVideo lets the browser try an MP4 or WebM file directly when the
// server has no ffprobe metadata for it, so video plays without FFmpeg installed.
// The player falls back to HLS, when there is one, if the browser can't play it.
func unprobedDirectVideo(item Item) bool {
	if item.MediaType != "video/mp4" && item.MediaType != "video/webm" {
		return false
	}
	return item.Media.Anime == nil || len(item.Media.Anime.VideoStreams) == 0
}

func hlsCopyCompatibleVideo(item Item) bool {
	if item.Media.Anime == nil || len(item.Media.Anime.VideoStreams) != 1 {
		return false
	}
	video := item.Media.Anime.VideoStreams[0]
	return video.Codec == "h264" && !video.AttachedPicture && video.PixelFormat == "yuv420p" && video.Width > 0 && video.Height > 0 && video.Width <= 3840 && video.Height <= 2160 && video.Level > 0 && video.Level <= 52
}

// appleCopyCompatibleVideo reports whether the first video stream can be copied into
// fragmented MP4 HLS for Apple players without re-encoding.
func appleCopyCompatibleVideo(item Item) bool {
	if item.Media.Anime == nil || len(item.Media.Anime.VideoStreams) == 0 {
		return false
	}
	video := item.Media.Anime.VideoStreams[0]
	if video.AttachedPicture || video.Width <= 0 || video.Height <= 0 || video.Width > 3840 || video.Height > 2160 {
		return false
	}
	switch video.Codec {
	case "h264":
		return video.PixelFormat == "yuv420p" && video.Level > 0 && video.Level <= 52
	case "hevc":
		return (video.PixelFormat == "yuv420p" || video.PixelFormat == "yuv420p10le") && video.Level <= 153
	default:
		return false
	}
}

// hlsCopyCompatibleAudio reports whether an audio stream can be copied. Apple players
// also decode AC-3 and E-AC-3 in fragmented MP4, so that profile avoids re-encoding them.
func hlsCopyCompatibleAudio(codec, profile string) bool {
	switch codec {
	case "aac":
		return true
	case "ac3", "eac3":
		return profile == hlsAppleProfile
	default:
		return false
	}
}

func convertibleSubtitleCodec(codec string) bool {
	switch strings.ToLower(codec) {
	case "subrip", "srt", "webvtt":
		return true
	default:
		return false
	}
}

func (a *App) serveVideoSubtitle(w http.ResponseWriter, r *http.Request, itemID, fileName string) {
	if strings.HasSuffix(fileName, ".source") && (r.Method == http.MethodGet || r.Method == http.MethodHead) {
		a.serveSourceSubtitle(w, r, itemID, strings.TrimSuffix(fileName, ".source"))
		return
	}
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", 405)
		return
	}
	fileID := strings.TrimSuffix(fileName, ".vtt")
	if fileID == fileName {
		http.NotFound(w, r)
		return
	}
	item, err := a.itemByID(itemID)
	if err != nil || item.Type != "anime" {
		http.NotFound(w, r)
		return
	}
	if strings.HasPrefix(fileID, "stream-") {
		a.serveEmbeddedVideoSubtitle(w, r, item, strings.TrimPrefix(fileID, "stream-"))
		return
	}
	file, err := a.fileByID(itemID, fileID)
	if err != nil || file.Role != "subtitle" || !a.safeLibraryFile(item.LibraryID, file.Path) {
		http.NotFound(w, r)
		return
	}
	stream, err := os.Open(file.Path)
	if err != nil {
		http.Error(w, "subtitle unavailable", 422)
		return
	}
	defer stream.Close()
	info, err := stream.Stat()
	if err != nil || info.Size() > maxSubtitleBytes {
		http.Error(w, "subtitle unavailable", 422)
		return
	}
	data, err := io.ReadAll(io.LimitReader(stream, maxSubtitleBytes+1))
	if err != nil || len(data) > maxSubtitleBytes {
		http.Error(w, "subtitle unavailable", 422)
		return
	}
	ext := strings.ToLower(filepath.Ext(file.Path))
	if ext == ".srt" {
		data = srtToVTT(data)
	} else if ext != ".vtt" {
		http.Error(w, "subtitle format cannot be converted safely", 415)
		return
	}
	w.Header().Set("Content-Type", "text/vtt; charset=utf-8")
	w.Header().Set("ETag", file.ETag)
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	_, _ = w.Write(data)
}
func (a *App) serveEmbeddedVideoSubtitle(w http.ResponseWriter, r *http.Request, item Item, indexValue string) {
	if a.hls == nil || item.Media.Anime == nil || !a.safeLibraryFile(item.LibraryID, item.Path) {
		http.NotFound(w, r)
		return
	}
	index, err := strconv.Atoi(indexValue)
	if err != nil || index < 0 {
		http.NotFound(w, r)
		return
	}
	found := false
	for _, stream := range item.Media.Anime.SubtitleStreams {
		if stream.Index == index && !stream.External {
			if !convertibleSubtitleCodec(stream.Codec) {
				http.Error(w, "Original subtitle required: this conversion cannot preserve styling, overlapping positioned cues, or bitmap content", http.StatusUnsupportedMediaType)
				return
			}
			found = true
			break
		}
	}
	if !found {
		http.NotFound(w, r)
		return
	}
	timeout := time.Duration(a.hls.cfg.TranscodeTimeoutSeconds) * time.Second
	if timeout > 5*time.Minute {
		timeout = 5 * time.Minute
	}
	ctx, cancel := context.WithTimeout(r.Context(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, a.hls.cfg.FFmpegPath, "-nostdin", "-hide_banner", "-loglevel", "error", "-i", item.Path, "-map", fmt.Sprintf("0:%d", index), "-vn", "-an", "-c:s", "webvtt", "-f", "webvtt", "pipe:1")
	output := &boundedOutput{max: maxSubtitleBytes}
	errorsOutput := &boundedOutput{max: 64 << 10}
	cmd.Stdout, cmd.Stderr = output, errorsOutput
	if err := cmd.Run(); err != nil {
		http.Error(w, "subtitle conversion failed", 422)
		return
	}
	w.Header().Set("Content-Type", "text/vtt; charset=utf-8")
	w.Header().Set("ETag", `"subtitle-`+item.SHA256+`-`+strconv.Itoa(index)+`"`)
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	_, _ = w.Write(output.Bytes())
}

func srtToVTT(data []byte) []byte {
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	lines := strings.Split(text, "\n")
	for i, line := range lines {
		if strings.Contains(line, " --> ") {
			lines[i] = strings.ReplaceAll(line, ",", ".")
		}
	}
	return []byte("WEBVTT\n\n" + strings.Join(lines, "\n"))
}

// hlsJob is one running generation. Its directory starts as a private temporary
// directory and becomes the published cache directory when the job succeeds; dir is
// read and updated only under hlsManager.mu so a request never sees a moved file.
type hlsJob struct {
	done      chan struct{}
	ready     chan struct{}
	readyOnce sync.Once
	dir       string
	// targetDuration is the EXT-X-TARGETDURATION every media playlist of the job declares.
	targetDuration int
	err            error
}

func (j *hlsJob) markReady() { j.readyOnce.Do(func() { close(j.ready) }) }

type hlsManager struct {
	cfg      Config
	sem      chan struct{}
	mu       sync.Mutex
	jobs     map[string]*hlsJob
	active   map[string]int
	recent   map[string]time.Time
	reserved int64
}

func newHLSManager(cfg Config) (*hlsManager, error) {
	if err := os.MkdirAll(cfg.TranscodeCache, 0o700); err != nil {
		return nil, err
	}
	info, err := os.Lstat(cfg.TranscodeCache)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return nil, errors.New("transcode cache must be a real directory")
	}
	if runtime.GOOS != "windows" && info.Mode().Perm()&0o077 != 0 {
		return nil, errors.New("transcode cache must not be accessible by group or other users")
	}
	manager := &hlsManager{cfg: cfg, sem: make(chan struct{}, cfg.TranscodeMaxConcurrent), jobs: map[string]*hlsJob{}, active: map[string]int{}, recent: map[string]time.Time{}}
	if _, err := manager.cleanup("", cfg.TranscodeCacheMaxBytes); err != nil {
		return nil, err
	}
	return manager, nil
}

func (m *hlsManager) acquire(key string) func() {
	m.mu.Lock()
	m.active[key]++
	m.recent[key] = time.Now()
	m.mu.Unlock()
	return func() {
		m.mu.Lock()
		m.active[key]--
		if m.active[key] == 0 {
			delete(m.active, key)
			m.recent[key] = time.Now()
		}
		m.mu.Unlock()
	}
}

// ensure waits until the profile's output is completely published.
func (m *hlsManager) ensure(ctx context.Context, item Item, profile string) error {
	job := m.start(item, profile)
	if job == nil {
		return nil
	}
	select {
	case <-job.done:
		return job.err
	case <-ctx.Done():
		return ctx.Err()
	}
}

// start returns the running job for the profile, starting one when the output is not
// already published. It returns nil when a complete cache directory exists. Generation
// runs detached from the request so a closed player does not abandon the work.
func (m *hlsManager) start(item Item, profile string) *hlsJob {
	key := item.SHA256 + "-" + profile
	dir := filepath.Join(m.cfg.TranscodeCache, key)
	m.mu.Lock()
	defer m.mu.Unlock()
	if job := m.jobs[key]; job != nil {
		return job
	}
	if validHLSDir(dir) {
		return nil
	}
	job := &hlsJob{done: make(chan struct{}), ready: make(chan struct{})}
	m.jobs[key] = job
	go func() {
		job.err = m.generate(context.Background(), item, dir, profile, job)
		m.mu.Lock()
		delete(m.jobs, key)
		m.mu.Unlock()
		close(job.done)
		// A job that failed before writing its master playlist releases waiting requests
		// only after done is closed, so they see the error.
		job.markReady()
	}()
	return job
}

// location returns the directory to read the profile's files from and whether that
// directory is still being written.
func (m *hlsManager) location(key string) (string, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if job := m.jobs[key]; job != nil && job.dir != "" {
		return job.dir, true
	}
	return filepath.Join(m.cfg.TranscodeCache, key), false
}

func validHLSDir(dir string) bool {
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return false
	}
	for _, name := range []string{"master.m3u8", "video.m3u8"} {
		info, err := os.Lstat(filepath.Join(dir, name))
		if err != nil || !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0 {
			return false
		}
	}
	return true
}
func (m *hlsManager) generate(requestContext context.Context, item Item, final, profile string, job *hlsJob) error {
	select {
	case m.sem <- struct{}{}:
		defer func() { <-m.sem }()
	case <-requestContext.Done():
		return requestContext.Err()
	case <-time.After(30 * time.Second):
		return errors.New("transcode queue is busy")
	}
	jobLimit := hlsJobBudget(item.Size, m.cfg.TranscodeCacheMaxBytes/int64(m.cfg.TranscodeMaxConcurrent))
	m.mu.Lock()
	if m.reserved+jobLimit > m.cfg.TranscodeCacheMaxBytes {
		m.mu.Unlock()
		return errors.New("transcode cache capacity is busy")
	}
	m.reserved += jobLimit
	target := m.cfg.TranscodeCacheMaxBytes - m.reserved
	m.mu.Unlock()
	reserved := true
	defer func() {
		if reserved {
			m.mu.Lock()
			m.reserved -= jobLimit
			m.mu.Unlock()
		}
	}()
	retained, cleanupErr := m.cleanup("", target)
	if cleanupErr != nil {
		return fmt.Errorf("clean transcode cache: %w", cleanupErr)
	}
	if retained > target {
		return errors.New("active streams prevent reserving bounded transcode cache space")
	}
	parent := m.cfg.TranscodeCache
	tmp, err := os.MkdirTemp(parent, ".hls-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	m.mu.Lock()
	job.dir = tmp
	m.mu.Unlock()
	ctx, cancel := context.WithTimeout(requestContext, time.Duration(m.cfg.TranscodeTimeoutSeconds)*time.Second)
	defer cancel()
	if item.Media.Anime == nil || len(item.Media.Anime.VideoStreams) == 0 || len(item.Media.Anime.AudioStreams) == 0 {
		return errors.New("complete ffprobe video and audio metadata is required for HLS")
	}
	copyVideo := hlsCopyCompatibleVideo(item)
	if profile == hlsAppleProfile {
		copyVideo = appleCopyCompatibleVideo(item)
	}
	audioStreams := item.Media.Anime.AudioStreams
	if len(audioStreams) > 16 {
		audioStreams = audioStreams[:16]
	}
	// Any single output may use the whole job budget; validateHLSOutput checks the total.
	outputLimit := jobLimit
	args := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-i", item.Path, "-map", "0:v:0", "-an"}
	if copyVideo {
		args = append(args, "-c:v", "copy")
		if item.Media.Anime.VideoStreams[0].Codec == "hevc" {
			// Apple players accept HEVC in MP4 only with the hvc1 sample entry.
			args = append(args, "-tag:v", "hvc1")
		}
	} else {
		// A keyframe every 6 seconds gives even segments, matching -hls_time.
		args = append(args, "-c:v", "libx264", "-preset", "veryfast", "-crf", "21", "-pix_fmt", "yuv420p", "-force_key_frames", "expr:gte(t,n_forced*6)")
	}
	args = append(args, hlsOutputArgs(outputLimit, "video-init.mp4", "video%05d.m4s", "video.m3u8")...)
	for index := range audioStreams {
		args = append(args, "-map", fmt.Sprintf("0:a:%d", index), "-vn")
		if hlsCopyCompatibleAudio(audioStreams[index].Codec, profile) {
			args = append(args, "-c:a", "copy")
		} else {
			// A standard layout: AVFoundation rejects AAC whose layout FFmpeg leaves unknown,
			// such as AC-3 5.1(side) converted as is.
			args = append(args, "-af", "aformat=channel_layouts=stereo|5.1", "-c:a", "aac", "-b:a", "192k")
		}
		args = append(args, hlsOutputArgs(outputLimit, fmt.Sprintf("audio%d-init.mp4", index), fmt.Sprintf("audio%d-%%05d.m4s", index), fmt.Sprintf("audio%d.m3u8", index))...)
	}
	// Subtitles come first, in a quick pass that only demuxes text streams, so the master
	// playlist can name them before any media exists.
	subtitles := []SubtitleStreamMetadata{}
	if profile == hlsAppleProfile {
		for _, stream := range item.Media.Anime.SubtitleStreams {
			// Apple players cannot render ASS, so this profile carries its dialogue as plain
			// WebVTT, labeled as such. Browser clients keep the original-only policy.
			if !stream.External && (convertibleSubtitleCodec(stream.Codec) || isASSCodec(stream.Codec)) && len(subtitles) < 16 {
				subtitles = append(subtitles, stream)
			}
		}
	}
	if len(subtitles) > 0 {
		subArgs := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-i", item.Path}
		for n, stream := range subtitles {
			subArgs = append(subArgs, "-map", fmt.Sprintf("0:%d", stream.Index), "-vn", "-an")
			if isASSCodec(stream.Codec) {
				subArgs = append(subArgs, "-c:s", "copy", "-f", "ass", fmt.Sprintf("subtitle%d.ass", n))
			} else {
				subArgs = append(subArgs, "-c:s", "webvtt", "-f", "webvtt", fmt.Sprintf("subtitle%d.vtt", n))
			}
		}
		subCmd := exec.CommandContext(ctx, m.cfg.FFmpegPath, subArgs...)
		subCmd.Dir = tmp
		subOutput := &boundedOutput{max: 64 << 10}
		subCmd.Stdout, subCmd.Stderr = subOutput, subOutput
		if runErr := subCmd.Run(); runErr != nil {
			return fmt.Errorf("FFmpeg subtitle extraction failed: %w: %.512s", runErr, subOutput.Bytes())
		}
	}
	// A growing EVENT playlist looks live, and players start live streams near the newest
	// segment; EXT-X-START keeps every play at the beginning (clients then seek to resume).
	master := "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-START:TIME-OFFSET=0,PRECISE=YES\n"
	for index, audio := range audioStreams {
		language := playlistToken(audio.Language)
		defaultValue := "NO"
		if audio.Default || (index == 0 && !hasDefaultAudio(audioStreams)) {
			defaultValue = "YES"
		}
		master += fmt.Sprintf("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"%s (%d)\",DEFAULT=%s,AUTOSELECT=YES", playlistTitle(firstValue(audio.Title, audio.Language, "Audio")), index+1, defaultValue)
		if language != "" {
			master += fmt.Sprintf(",LANGUAGE=\"%s\"", language)
		}
		master += fmt.Sprintf(",URI=\"audio%d.m3u8\"\n", index)
	}
	subtitleMedia, err := writeHLSSubtitles(tmp, subtitles, item.Media.Anime.DurationSeconds)
	if err != nil {
		return err
	}
	master += subtitleMedia
	bandwidth := hlsPeakBandwidth(item)
	if subtitleMedia != "" {
		master += fmt.Sprintf("#EXT-X-STREAM-INF:BANDWIDTH=%d,AUDIO=\"audio\",SUBTITLES=\"subs\"\nvideo.m3u8\n", bandwidth)
	} else {
		master += fmt.Sprintf("#EXT-X-STREAM-INF:BANDWIDTH=%d,AUDIO=\"audio\"\nvideo.m3u8\n", bandwidth)
	}
	targetDuration := 7 // forced keyframes every 6 s give segments of 6.006 s
	if copyVideo {
		targetDuration = copiedTargetDuration(ctx, m.cfg.FFprobePath, item.Path)
	}
	m.mu.Lock()
	job.targetDuration = targetDuration
	m.mu.Unlock()
	if err = os.WriteFile(filepath.Join(tmp, "master.m3u8"), []byte(master), 0o600); err != nil {
		return err
	}
	// From here players can start: playlists grow as EVENT playlists while FFmpeg runs.
	job.markReady()
	cmd := exec.CommandContext(ctx, m.cfg.FFmpegPath, args...)
	cmd.Dir = tmp
	output := &boundedOutput{max: 64 << 10}
	cmd.Stdout, cmd.Stderr = output, output
	if runErr := cmd.Run(); runErr != nil {
		return fmt.Errorf("FFmpeg failed: %w: %.512s", runErr, output.Bytes())
	}
	if err = stabilizeTargetDurations(tmp, targetDuration); err != nil {
		return err
	}
	if err = validateHLSOutput(tmp, jobLimit); err != nil {
		return err
	}
	// Publish and repoint the job in one step, so a request reads either the temporary
	// directory before the move or the cache directory after it. Open files survive the move.
	m.mu.Lock()
	_ = os.RemoveAll(final)
	if err = os.Rename(tmp, final); err != nil {
		m.mu.Unlock()
		return err
	}
	job.dir = final
	m.reserved -= jobLimit
	remainingLimit := m.cfg.TranscodeCacheMaxBytes - m.reserved
	m.mu.Unlock()
	reserved = false
	if _, err := m.cleanup(item.SHA256+"-"+profile, remainingLimit); err != nil {
		return fmt.Errorf("clean transcode cache: %w", err)
	}
	return nil
}
func hlsOutputArgs(maxBytes int64, initName, segmentName, playlistName string) []string {
	// EVENT playlists grow while FFmpeg runs and end with EXT-X-ENDLIST; temp_file makes
	// FFmpeg write each segment under a temporary name and rename it once complete.
	return []string{"-sn", "-dn", "-fs", strconv.FormatInt(maxBytes, 10), "-f", "hls", "-hls_time", "6", "-hls_playlist_type", "event", "-hls_flags", "temp_file", "-hls_segment_type", "fmp4", "-hls_fmp4_init_filename", initName, "-hls_segment_filename", segmentName, playlistName}
}
func hasDefaultAudio(values []AudioStreamMetadata) bool {
	for _, value := range values {
		if value.Default {
			return true
		}
	}
	return false
}

var playlistTokenPattern = regexp.MustCompile(`[^a-zA-Z0-9_-]+`)

func playlistTitle(value string) string {
	return strings.Map(func(r rune) rune {
		if r < 32 || r == '"' || r == '\\' {
			return -1
		}
		return r
	}, value)
}

func playlistToken(value string) string {
	value = playlistTokenPattern.ReplaceAllString(value, "")
	if len(value) > 16 {
		value = value[:16]
	}
	return value
}

var hlsOutputNamePattern = regexp.MustCompile(`^(master|video|audio[0-9]+|subtitle[0-9]+)\.m3u8$|^(video|audio[0-9]+)-init\.mp4$|^(video[0-9]{5}|audio[0-9]+-[0-9]{5})\.m4s$|^subtitle[0-9]+\.vtt$`)

func validateHLSOutput(dir string, maxBytes int64) error {
	var total int64
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.Type()&os.ModeSymlink != 0 || entry.IsDir() {
			return errors.New("unsafe FFmpeg output")
		}
		name := entry.Name()
		if !hlsOutputNamePattern.MatchString(name) {
			return errors.New("unexpected FFmpeg output")
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		total += info.Size()
		if total > maxBytes {
			return errors.New("transcode exceeds cache byte limit")
		}
	}
	return nil
}
func (m *hlsManager) cleanup(keep string, limit int64) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	entries, err := os.ReadDir(m.cfg.TranscodeCache)
	if err != nil {
		return 0, err
	}
	type cached struct {
		key  string
		path string
		mod  time.Time
		size int64
	}
	values := []cached{}
	var total int64
	for _, entry := range entries {
		if !entry.IsDir() || entry.Type()&os.ModeSymlink != 0 {
			continue
		}
		path := filepath.Join(m.cfg.TranscodeCache, entry.Name())
		if strings.HasPrefix(entry.Name(), ".hls-") {
			if len(m.jobs) == 0 {
				info, infoErr := entry.Info()
				if infoErr != nil {
					return total, infoErr
				}
				if time.Since(info.ModTime()) > time.Duration(m.cfg.TranscodeTimeoutSeconds+60)*time.Second {
					if err := os.RemoveAll(path); err != nil {
						return total, err
					}
				}
			}
			continue
		}
		key := entry.Name()
		var size int64
		latest := time.Time{}
		if err := filepath.Walk(path, func(_ string, info os.FileInfo, walkErr error) error {
			if walkErr != nil {
				return walkErr
			}
			if !info.IsDir() {
				size += info.Size()
				if info.ModTime().After(latest) {
					latest = info.ModTime()
				}
			}
			return nil
		}); err != nil {
			return total, err
		}
		protected := key == keep || m.active[key] > 0 || m.jobs[key] != nil || time.Since(m.recent[key]) < 5*time.Minute
		if time.Since(latest) > time.Duration(m.cfg.TranscodeCacheMaxAgeHours)*time.Hour && !protected {
			if err := os.RemoveAll(path); err != nil {
				return total, err
			}
			continue
		}
		values = append(values, cached{key, path, latest, size})
		total += size
	}
	sort.Slice(values, func(i, j int) bool { return values[i].mod.Before(values[j].mod) })
	for _, value := range values {
		if total <= limit {
			break
		}
		if value.key != keep && m.active[value.key] == 0 && m.jobs[value.key] == nil && time.Since(m.recent[value.key]) >= 5*time.Minute {
			if err := os.RemoveAll(value.path); err != nil {
				return total, err
			}
			total -= value.size
		}
	}
	return total, nil
}
func (a *App) serveHLS(w http.ResponseWriter, r *http.Request, itemID, sha, profile, name string) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", 405)
		return
	}
	if a.hls == nil {
		writeJSON(w, 503, envelope{"cloudshelf/v1", map[string]string{"error": "FFmpeg is not configured"}})
		return
	}
	if !hlsOutputNamePattern.MatchString(name) {
		http.NotFound(w, r)
		return
	}
	item, err := a.itemByID(itemID)
	if err != nil || item.Type != "anime" {
		http.NotFound(w, r)
		return
	}
	if !strings.EqualFold(item.SHA256, sha) {
		writeJSON(w, 409, envelope{"cloudshelf/v1", map[string]string{"error": "video revision changed"}})
		return
	}
	if !a.safeLibraryFile(item.LibraryID, item.Path) {
		http.NotFound(w, r)
		return
	}
	key := item.SHA256 + "-" + profile
	release := a.hls.acquire(key)
	defer release()
	if job := a.hls.start(item, profile); job != nil {
		// The master playlist is written before FFmpeg starts; wait for that, not the whole job.
		select {
		case <-job.ready:
		case <-r.Context().Done():
			return
		}
		select {
		case <-job.done:
			if job.err != nil {
				writeJSON(w, 503, envelope{"cloudshelf/v1", map[string]string{"error": job.err.Error()}})
				return
			}
		default:
		}
	}
	path, ok := a.hls.waitForHLSFile(r.Context(), key, name)
	if !ok {
		http.NotFound(w, r)
		return
	}
	growing := strings.HasSuffix(name, ".m3u8") && !a.hls.published(key)
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0 {
		http.NotFound(w, r)
		return
	}
	file, err := os.Open(path)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer file.Close()
	openedInfo, err := file.Stat()
	if err != nil || !openedInfo.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}
	mediaType := map[string]string{".m3u8": "application/vnd.apple.mpegurl", ".mp4": "video/mp4", ".m4s": "video/iso.segment", ".vtt": "text/vtt; charset=utf-8"}[filepath.Ext(name)]
	w.Header().Set("Content-Type", mediaType)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if growing {
		// An EVENT playlist changes until FFmpeg finishes. Serve it with the same fixed
		// target duration the published playlist will carry.
		w.Header().Set("Cache-Control", "no-store")
		data, err := io.ReadAll(io.LimitReader(file, 4<<20))
		if err != nil {
			http.NotFound(w, r)
			return
		}
		http.ServeContent(w, r, name, openedInfo.ModTime(), bytes.NewReader(stableTargetDuration(data, a.hls.targetDuration(key))))
		return
	}
	w.Header().Set("Cache-Control", "private, max-age=86400")
	http.ServeContent(w, r, name, openedInfo.ModTime(), file)
}

// hlsPeakBandwidth estimates the variant's peak bit rate as twice the source average, at
// least 8 Mbit/s. Copied video keeps the source's bursts, and AVPlayer warns when a
// segment exceeds the declared bandwidth.
func hlsPeakBandwidth(item Item) int64 {
	const floor = 8_000_000
	if item.Media.Anime == nil || item.Media.Anime.DurationSeconds <= 0 || item.Size <= 0 {
		return floor
	}
	average := float64(item.Size) * 8 / item.Media.Anime.DurationSeconds
	return max(int64(average*2), floor)
}

// hlsFallbackTargetDuration is declared when the source's keyframe spacing is unknown.
const hlsFallbackTargetDuration = 20

var targetDurationLine = regexp.MustCompile(`(?m)^#EXT-X-TARGETDURATION:(\d+)$`)

// FFmpeg raises EXT-X-TARGETDURATION as longer segments appear, but a player following a
// growing playlist rejects a target duration that changes, so every media playlist of a
// job declares one value, decided before FFmpeg starts. A larger observed value still wins.
func stableTargetDuration(playlist []byte, target int) []byte {
	if target <= 0 {
		target = hlsFallbackTargetDuration
	}
	return targetDurationLine.ReplaceAllFunc(playlist, func(line []byte) []byte {
		value, _ := strconv.Atoi(string(targetDurationLine.FindSubmatch(line)[1]))
		return []byte(fmt.Sprintf("#EXT-X-TARGETDURATION:%d", max(value, target)))
	})
}

func (m *hlsManager) targetDuration(key string) int {
	m.mu.Lock()
	defer m.mu.Unlock()
	if job := m.jobs[key]; job != nil {
		return job.targetDuration
	}
	return 0
}

// copiedTargetDuration bounds the segments of copied video. FFmpeg can only cut at a
// keyframe at or after each 6 s boundary, so no segment exceeds 6 s plus the longest
// keyframe gap. Reading packet flags takes about a second for an episode.
func copiedTargetDuration(ctx context.Context, ffprobe, path string) int {
	if ffprobe == "" {
		return hlsFallbackTargetDuration
	}
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	output := &boundedOutput{max: 32 << 20}
	cmd := exec.CommandContext(ctx, ffprobe, "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0", path)
	cmd.Stdout = output
	if cmd.Run() != nil {
		return hlsFallbackTargetDuration
	}
	gap, ok := longestKeyframeGap(output.Bytes())
	if !ok {
		return hlsFallbackTargetDuration
	}
	return int(math.Ceil(6 + gap))
}

// longestKeyframeGap reads ffprobe "pts_time,flags" lines and returns the longest time
// between keyframe packets.
func longestKeyframeGap(csv []byte) (float64, bool) {
	var previous, longest float64
	keyframes := 0
	for _, line := range strings.Split(string(csv), "\n") {
		fields := strings.Split(strings.TrimSpace(line), ",")
		if len(fields) < 2 || !strings.Contains(fields[1], "K") {
			continue
		}
		t, err := strconv.ParseFloat(fields[0], 64)
		if err != nil {
			continue
		}
		if keyframes > 0 {
			longest = max(longest, t-previous)
		}
		previous = t
		keyframes++
	}
	return longest, keyframes >= 2
}

// stabilizeTargetDurations rewrites the finished media playlists in dir to the same
// target duration they were served with while growing.
func stabilizeTargetDurations(dir string, target int) error {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasSuffix(name, ".m3u8") || name == "master.m3u8" || strings.HasPrefix(name, "subtitle") {
			continue
		}
		path := filepath.Join(dir, name)
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if err := os.WriteFile(path, stableTargetDuration(data, target), 0o600); err != nil {
			return err
		}
	}
	return nil
}

// hlsWaitLimit bounds how long a request waits for a playlist's first segment, or for a
// segment its playlist has not listed yet.
const hlsWaitLimit = 60 * time.Second

func (m *hlsManager) published(key string) bool {
	_, running := m.location(key)
	return !running
}

// waitForHLSFile returns the path to serve for name. While a job runs, a media playlist is
// served once it lists two segments, and a segment or initialization file only once its
// playlist lists it: FFmpeg renames segments into place when complete and updates the
// playlist afterwards, so a listed file is always whole. Published output is served as is.
func (m *hlsManager) waitForHLSFile(ctx context.Context, key, name string) (string, bool) {
	deadline := time.Now().Add(hlsWaitLimit)
	for {
		dir, running := m.location(key)
		path := filepath.Join(dir, name)
		if !running || name == "master.m3u8" || strings.HasPrefix(name, "subtitle") {
			return path, true
		}
		if hlsFileAvailable(dir, name) {
			return path, true
		}
		if time.Now().After(deadline) {
			return "", false
		}
		select {
		case <-ctx.Done():
			return "", false
		case <-time.After(200 * time.Millisecond):
		}
	}
}

// hlsFileAvailable reports whether an in-progress file is safe to serve.
func hlsFileAvailable(dir, name string) bool {
	playlist := name
	if !strings.HasSuffix(name, ".m3u8") {
		playlist = hlsRenditionPlaylist(name)
		if playlist == "" {
			return false
		}
	}
	data, err := os.ReadFile(filepath.Join(dir, playlist))
	if err != nil {
		return false
	}
	text := string(data)
	if name == playlist {
		return strings.Count(text, "#EXTINF") >= 2 || strings.Contains(text, "#EXT-X-ENDLIST")
	}
	return strings.Contains(text, "\n"+name+"\n") || strings.Contains(text, "\""+name+"\"")
}

// hlsRenditionPlaylist names the media playlist that lists a segment or init file:
// video-init.mp4 and video00042.m4s belong to video.m3u8, audio2-* to audio2.m3u8.
func hlsRenditionPlaylist(name string) string {
	switch {
	case strings.HasPrefix(name, "video"):
		return "video.m3u8"
	case strings.HasPrefix(name, "audio"):
		if i := strings.Index(name, "-"); i > len("audio") {
			return name[:i] + ".m3u8"
		}
	}
	return ""
}

func isASSCodec(codec string) bool {
	codec = strings.ToLower(codec)
	return codec == "ass" || codec == "ssa"
}

// writeHLSSubtitles turns the extracted subtitle files into single-segment WebVTT
// renditions and returns their EXT-X-MEDIA lines. ASS is converted to plain dialogue;
// a track with no dialogue left is dropped.
func writeHLSSubtitles(dir string, subtitles []SubtitleStreamMetadata, durationSeconds float64) (string, error) {
	media := ""
	for n, stream := range subtitles {
		vttPath := filepath.Join(dir, fmt.Sprintf("subtitle%d.vtt", n))
		if isASSCodec(stream.Codec) {
			assPath := filepath.Join(dir, fmt.Sprintf("subtitle%d.ass", n))
			data, err := os.ReadFile(assPath)
			if err != nil {
				return "", err
			}
			_ = os.Remove(assPath)
			if len(data) > maxSubtitleBytes {
				continue
			}
			vtt, count := assToVTT(data)
			if count == 0 {
				continue
			}
			if err := os.WriteFile(vttPath, vtt, 0o600); err != nil {
				return "", err
			}
		} else if info, err := os.Stat(vttPath); err != nil || info.Size() > maxSubtitleBytes {
			_ = os.Remove(vttPath)
			continue
		}
		// Single-segment playlist; video and subtitle timelines both start at zero.
		data, err := os.ReadFile(vttPath)
		if err != nil {
			return "", err
		}
		body := strings.Replace(string(data), "WEBVTT", "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000", 1)
		if err := os.WriteFile(vttPath, []byte(body), 0o600); err != nil {
			return "", err
		}
		duration := math.Max(durationSeconds, 1)
		playlist := fmt.Sprintf("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:%d\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:%.3f,\nsubtitle%d.vtt\n#EXT-X-ENDLIST\n", int(math.Ceil(duration)), duration, n)
		if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("subtitle%d.m3u8", n)), []byte(playlist), 0o600); err != nil {
			return "", err
		}
		name := playlistTitle(firstValue(stream.Title, stream.Language, "Subtitles"))
		if isASSCodec(stream.Codec) {
			name += ", plain text"
		}
		line := fmt.Sprintf("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"%s (%d)\",DEFAULT=NO,AUTOSELECT=YES", name, n+1)
		if language := playlistToken(stream.Language); language != "" {
			line += fmt.Sprintf(",LANGUAGE=\"%s\"", language)
		}
		if stream.Forced {
			line += ",FORCED=YES"
		}
		media += line + fmt.Sprintf(",URI=\"subtitle%d.m3u8\"\n", n)
	}
	return media, nil
}

// hlsJobBudget is the cache space one job reserves: enough for a transcode of the source (twice its
// size plus headroom), never more than the per-job share of the cache. Reserving the whole share
// for every job meant that, with one transcode slot, any stream played in the last few minutes
// blocked every new episode from starting.
func hlsJobBudget(sourceBytes, ceiling int64) int64 {
	if sourceBytes <= 0 {
		return ceiling
	}
	return min(sourceBytes*2+512<<20, ceiling)
}
