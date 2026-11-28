package server

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"sync"
	"time"
)

// Comic scans are often 10 MB PNGs, far more than a screen shows. Over a slow remote link
// that makes every page turn wait, so clients may ask for maxEdge=N and receive a cached JPEG
// no larger than N pixels on its longer side. Originals are untouched and remain the default.

const (
	minComicPageEdge = 512
	maxComicPageEdge = 4096
)

var comicDerivativeSlots = make(chan struct{}, 2)

// The derivative cache is rebuildable, so it is trimmed to the least recently served pages.
const comicPageCacheMaxBytes = 4 << 30

var comicPagePrune struct {
	sync.Mutex
	last    time.Time
	running bool
}

// comicPageEdge returns the requested bound rounded to 256 px so clients share cache entries,
// or 0 when none was asked for.
func comicPageEdge(r *http.Request) int {
	edge, err := strconv.Atoi(r.URL.Query().Get("maxEdge"))
	if err != nil || edge <= 0 {
		return 0
	}
	edge = (edge + 255) / 256 * 256
	return min(max(edge, minComicPageEdge), maxComicPageEdge)
}

func (a *App) comicPageCacheDir() string {
	return filepath.Join(filepath.Dir(a.hls.cfg.TranscodeCache), "comic-pages")
}

// comicPageDerivative returns the cached JPEG for a page, making it from the validated page file
// with a fixed ffmpeg argument vector (downscale only) and publishing it by rename.
func (a *App) comicPageDerivative(ctx context.Context, item Item, page, edge int, source string) (string, error) {
	dir := filepath.Join(a.comicPageCacheDir(), item.SHA256)
	final := filepath.Join(dir, fmt.Sprintf("%d-%d.jpg", page, edge))
	if info, err := os.Lstat(final); err == nil && info.Mode().IsRegular() {
		// Serving refreshes the time, so trimming removes the pages read longest ago.
		now := time.Now()
		_ = os.Chtimes(final, now, now)
		return final, nil
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	select {
	case comicDerivativeSlots <- struct{}{}:
		defer func() { <-comicDerivativeSlots }()
	case <-ctx.Done():
		return "", ctx.Err()
	}
	tmp := final + ".tmp.jpg"
	defer os.Remove(tmp)
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	scale := fmt.Sprintf("scale=w='min(%d,iw)':h='min(%d,ih)':force_original_aspect_ratio=decrease:flags=lanczos", edge, edge)
	cmd := exec.CommandContext(ctx, a.hls.cfg.FFmpegPath, "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
		"-i", source, "-frames:v", "1", "-vf", scale, "-pix_fmt", "yuvj420p", "-q:v", "3", "-f", "image2", "-c:v", "mjpeg", tmp)
	output := &boundedOutput{max: 16 << 10}
	cmd.Stdout, cmd.Stderr = output, output
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("ffmpeg: %w: %.300s", err, output.Bytes())
	}
	info, err := os.Lstat(tmp)
	if err != nil || !info.Mode().IsRegular() || info.Size() == 0 || info.Size() > maxComicPageBytes {
		return "", errors.New("unexpected ffmpeg output")
	}
	if err := os.Rename(tmp, final); err != nil {
		return "", err
	}
	a.scheduleComicPagePrune()
	return final, nil
}

// scheduleComicPagePrune trims the cache in the background at most every ten minutes.
func (a *App) scheduleComicPagePrune() {
	comicPagePrune.Lock()
	defer comicPagePrune.Unlock()
	if comicPagePrune.running || time.Since(comicPagePrune.last) < 10*time.Minute {
		return
	}
	comicPagePrune.running = true
	comicPagePrune.last = time.Now()
	dir := a.comicPageCacheDir()
	go func() {
		removed, err := pruneComicPageCache(dir, comicPageCacheMaxBytes)
		if err != nil || removed > 0 {
			log.Printf("comic page cache: removed %d pages, err=%v", removed, err)
		}
		comicPagePrune.Lock()
		comicPagePrune.running = false
		comicPagePrune.Unlock()
	}()
}

// pruneComicPageCache deletes the oldest finished JPEGs until the cache fits in limit bytes.
// In-progress temporary files and anything that is not a regular file are left alone.
func pruneComicPageCache(dir string, limit int64) (int, error) {
	type entry struct {
		path string
		size int64
		mod  time.Time
	}
	var entries []entry
	var total int64
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.Type()&fs.ModeSymlink != 0 || d.IsDir() || filepath.Ext(path) != ".jpg" || filepath.Ext(filepath.Base(path[:len(path)-4])) == ".tmp" {
			return nil
		}
		info, err := d.Info()
		if err != nil || !info.Mode().IsRegular() {
			return nil
		}
		entries = append(entries, entry{path, info.Size(), info.ModTime()})
		total += info.Size()
		return nil
	})
	if err != nil {
		return 0, err
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].mod.Before(entries[j].mod) })
	removed := 0
	for _, e := range entries {
		if total <= limit {
			break
		}
		if os.Remove(e.path) == nil {
			total -= e.size
			removed++
		}
	}
	return removed, nil
}

func (a *App) serveComicPageDerivative(w http.ResponseWriter, r *http.Request, path, etag string) {
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	file, err := os.Open(path)
	if err != nil {
		http.Error(w, "could not read comic page", 500)
		return
	}
	defer file.Close()
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Header().Set("ETag", etag)
	http.ServeContent(w, r, filepath.Base(path), time.Time{}, file)
}
