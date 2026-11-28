package server

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

//go:embed web/*
var webFiles embed.FS

type App struct {
	saves               *syncStore
	cfg                 Config
	cfgMu               sync.RWMutex
	db                  *sql.DB
	scanMu              sync.Mutex
	scanOnRun           bool
	notebookMu          sync.Mutex
	comicCovers         comicCoverCache
	pdfDocs             pdfDocuments
	contentFingerprints map[string]string
	scanMetadataKeys    map[string]bool // music and book metadata keys seen by the running scan
	fileMetadataCache   map[string]embeddedMetadata
	videoMetadataCache  map[string]embeddedMetadata
	musicLoudness       map[string]loudnessMeasurement // by file SHA-256
	musicLoudnessFailed map[string]bool                // files ffmpeg could not measure, logged once
	musicLoudnessSeeded map[string]bool                // libraries whose previous catalog rows were loaded
	musicLoudnessWarned bool
	hls                 *hlsManager
	http                *http.Server
	admin               adminState
}

func New(cfg Config) (*App, error) {
	return newApp(cfg, true)
}

// NewForServing opens durable state without delaying the listener for a media scan.
// RunContext starts that scan after it has bound the HTTP socket.
func NewForServing(cfg Config) (*App, error) {
	return newApp(cfg, false)
}

func newApp(cfg Config, scanNow bool) (*App, error) {
	if err := normalizeAndValidateConfig(&cfg); err != nil {
		return nil, err
	}
	db, err := openDatabase(cfg.Database)
	if err != nil {
		return nil, err
	}
	app := &App{cfg: cloneConfig(cfg), db: db}
	if cfg.FFmpegPath != "" {
		app.hls, err = newHLSManager(cfg)
		if err != nil {
			db.Close()
			return nil, fmt.Errorf("initialize transcode cache: %w", err)
		}
	}
	if err := app.initializeAdmin(); err != nil {
		db.Close()
		return nil, err
	}
	if cfg.SaveSync != nil {
		app.saves, err = openSyncStore(*cfg.SaveSync)
		if err != nil {
			db.Close()
			return nil, fmt.Errorf("initialize save sync: %w", err)
		}
	}
	if scanNow {
		app.scanAll()
	} else {
		app.scanOnRun = true
	}
	return app, nil
}
func (a *App) Close() error {
	if a.saves != nil {
		if err := a.saves.db.Close(); err != nil {
			a.db.Close()
			return err
		}
	}
	return a.db.Close()
}

func (a *App) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/api/v1/sync/", a.syncRoutes)
	mux.HandleFunc("/api/v1/capabilities", a.auth(a.capabilities))
	mux.HandleFunc("/api/v1/libraries", a.auth(a.libraries))
	mux.HandleFunc("/api/v1/libraries/", a.auth(a.catalog))
	mux.HandleFunc("/api/v1/items/", a.auth(a.itemRoutes))
	mux.HandleFunc("/api/v1/notebooks/", a.auth(a.notebookRoutes))
	mux.HandleFunc("/api/v1/music/", a.auth(a.musicStateRoutes))
	mux.HandleFunc("/api/v1/video/", a.auth(a.videoRoutes))
	mux.HandleFunc("/api/v1/activity/", a.auth(a.activityRoutes))
	mux.HandleFunc("/api/v1/books/", a.auth(a.bookAnnotationRoutes))
	mux.HandleFunc("/pegasus/v1/manifest.json", a.auth(a.pegasusManifest))
	mux.HandleFunc("/manifest.json", a.auth(a.pegasusManifest)) // legacy Pegasus Cloud clients
	sub, _ := fs.Sub(webFiles, "web")
	musicWeb, _ := fs.Sub(sub, "music")
	videoWeb, _ := fs.Sub(sub, "video")
	mux.Handle("/comics/", http.StripPrefix("/comics/", http.FileServer(http.FS(sub))))
	mux.Handle("/music/", http.StripPrefix("/music/", http.FileServer(http.FS(musicWeb))))
	mux.Handle("/video/", http.StripPrefix("/video/", http.FileServer(http.FS(videoWeb))))
	mux.Handle("/admin/", a.adminHandler(sub))
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]any{"status": "ok"}})
	})
	return logRequests(mux)
}

func (a *App) Run() error { return a.RunContext(context.Background()) }

// RunContext drains HTTP requests and waits for the scanner before database close.
func (a *App) RunContext(ctx context.Context) error {
	cfg := a.configSnapshot()
	var err error
	a.http, err = a.configuredHTTPServer(cfg)
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp", cfg.Bind)
	if err != nil {
		return err
	}
	done := make(chan struct{})
	scanned := make(chan struct{})
	defer func() { close(done); <-scanned }()
	served := make(chan error, 1)
	go func() {
		if cfg.TLS != nil {
			log.Printf("CloudShelf listening on https://%s", cfg.Bind)
			served <- a.http.ServeTLS(listener, "", "")
		} else {
			log.Printf("CloudShelf listening on http://%s", cfg.Bind)
			served <- a.http.Serve(listener)
		}
	}()
	go func() {
		defer close(scanned)
		if a.scanOnRun {
			a.scanAll()
		}
		ticker := time.NewTicker(time.Duration(cfg.ScanIntervalMinutes) * time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				a.scanAll()
			case <-done:
				return
			}
		}
	}()
	select {
	case err := <-served:
		return err
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		err := a.http.Shutdown(shutdown)
		if err != nil {
			_ = a.http.Close()
		}
		serveErr := <-served
		if err != nil {
			return err
		}
		if !errors.Is(serveErr, http.ErrServerClosed) {
			return serveErr
		}
		return nil
	}
}

func (a *App) configSnapshot() Config {
	a.cfgMu.RLock()
	defer a.cfgMu.RUnlock()
	return cloneConfig(a.cfg)
}

func (a *App) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		cfg := a.configSnapshot()
		if cfg.Token != "" && r.Header.Get("Authorization") != "Bearer "+cfg.Token {
			writeJSON(w, http.StatusUnauthorized, envelope{"cloudshelf/v1", map[string]string{"error": "unauthorized"}})
			return
		}
		next(w, r)
	}
}
func logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		log.Printf("%s %s", r.Method, r.URL.Path)
		next.ServeHTTP(w, r)
	})
}
func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
func baseURL(r *http.Request) string {
	scheme := "http"
	if r.TLS != nil {
		scheme = "https"
	}
	return scheme + "://" + r.Host
}
func findLibrary(libs []LibraryConfig, id string) (LibraryConfig, bool) {
	for _, l := range libs {
		if l.ID == id {
			return l, true
		}
	}
	return LibraryConfig{}, false
}

func (a *App) capabilityNames() []string {
	values := []string{"multiple-files", "grouped-game-downloads", "per-file-range", "structured-game-launch", "canonical-artwork-roles", "comic-metadata", "book-metadata", "book-narration", "synchronized-book-audio", "book-illustrations", "timed-book-illustrations", "music-metadata", "embedded-music-artwork", "music-streaming", "music-state", "music-loudness", "music-lyrics", "generated-comic-covers", "authored-notebooks", "vector-ink-pages", "notebook-page-revisions", "anime-metadata", "video-playback", "video-watch-state", "activity-sessions", "book-annotations", "item-added-at"}
	if a.saves != nil {
		values = append(values, "immutable-save-sync-v1")
	}
	if a.hls != nil {
		values = append(values, "video-hls-transcode")
	}
	if a.pdfTools().available() {
		values = append(values, "pdf-documents")
	}
	return values
}

func (a *App) capabilities(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/api/v1/capabilities" {
		http.NotFound(w, r)
		return
	}
	writeJSON(w, 200, envelope{"cloudshelf/v1", map[string]any{
		"serverVersion": 1,
		"schemaVersion": databaseSchemaVersion,
		"capabilities":  a.capabilityNames(),
		"fileRoles":     []string{"primary", "disc-data", "subtitle", "supplemental", "narration"},
		"video":         map[string]any{"ffprobe": a.configSnapshot().FFprobePath != "", "hls": a.hls != nil, "maxConcurrentTranscodes": a.configSnapshot().TranscodeMaxConcurrent},
	}})
}

func (a *App) libraries(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/api/v1/libraries" {
		http.NotFound(w, r)
		return
	}
	cfg := a.configSnapshot()
	libraries := make([]libraryDTO, len(cfg.Libraries))
	for i, lib := range cfg.Libraries {
		libraries[i] = libraryDTO{lib.ID, lib.Name, lib.Type}
	}
	writeJSON(w, 200, envelope{"cloudshelf/v1", libraries})
}
func (a *App) catalog(w http.ResponseWriter, r *http.Request) {
	rest := strings.TrimPrefix(r.URL.Path, "/api/v1/libraries/")
	parts := strings.Split(strings.Trim(rest, "/"), "/")
	if len(parts) != 2 || parts[1] != "items" {
		http.NotFound(w, r)
		return
	}
	lib, ok := findLibrary(a.configSnapshot().Libraries, parts[0])
	if !ok {
		http.NotFound(w, r)
		return
	}
	var items []Item
	var err error
	if lib.Type == "notebook" {
		items, err = a.notebookItems(lib.ID)
	} else {
		rows, queryErr := a.db.Query("SELECT "+itemColumns+" FROM items WHERE library_id=?", lib.ID)
		if queryErr != nil {
			http.Error(w, queryErr.Error(), 500)
			return
		}
		items = []Item{}
		for rows.Next() {
			item, _, rowErr := rowToItem(rows)
			if rowErr != nil {
				rows.Close()
				http.Error(w, rowErr.Error(), 500)
				return
			}
			items = append(items, item)
		}
		err = rows.Close()
		if err == nil {
			for i := range items {
				err = a.populateFiles(&items[i])
				if err != nil {
					break
				}
			}
		}
	}
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	for i := range items {
		absoluteItemURLs(&items[i], baseURL(r))
	}
	sortItems(items)
	rev, err := catalogRevision(libraryDTO{lib.ID, lib.Name, lib.Type}, items)
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	etag := `"catalog-` + rev + `"`
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(304)
		return
	}
	w.Header().Set("ETag", etag)
	writeJSON(w, 200, envelope{"cloudshelf/v1", catalogResponse{libraryDTO{lib.ID, lib.Name, lib.Type}, rev, items}})
}
func catalogRevision(library libraryDTO, items []Item) (string, error) {
	canonical, err := json.Marshal(struct {
		Library libraryDTO `json:"library"`
		Items   []Item     `json:"items"`
	}{library, items})
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(canonical)
	return hex.EncodeToString(sum[:12]), nil
}

func absoluteItemURLs(item *Item, base string) {
	if strings.HasPrefix(item.FileURL, "/") {
		item.FileURL = base + item.FileURL
	}
	for i := range item.Files {
		if strings.HasPrefix(item.Files[i].ContentURL, "/") {
			item.Files[i].ContentURL = base + item.Files[i].ContentURL
		}
	}
	for k, urls := range item.Assets {
		for i := range urls {
			if strings.HasPrefix(urls[i], "/") {
				urls[i] = base + urls[i]
			}
		}
		item.Assets[k] = urls
	}
}

func (a *App) itemRoutes(w http.ResponseWriter, r *http.Request) {
	rest := strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/v1/items/"), "/")
	parts := strings.Split(rest, "/")
	if len(parts) < 1 || parts[0] == "" {
		http.NotFound(w, r)
		return
	}
	item, err := a.itemByID(parts[0])
	if err != nil {
		if isNotFound(err) {
			http.NotFound(w, r)
		} else {
			http.Error(w, err.Error(), 500)
		}
		return
	}
	if len(parts) == 1 {
		absoluteItemURLs(&item, baseURL(r))
		writeJSON(w, 200, envelope{"cloudshelf/v1", item})
		return
	}
	if a.narrationRoutes(w, r, item, parts) {
		return
	}
	if a.illustrationRoutes(w, r, item, parts) {
		return
	}
	if a.textLayerRoutes(w, r, item, parts) {
		return
	}
	if a.pdfDocumentRoutes(w, r, item, parts) {
		return
	}
	if a.musicLyricsRoutes(w, r, item, parts) {
		return
	}
	switch parts[1] {
	case "playback":
		if len(parts) == 2 {
			a.videoPlayback(w, r, item)
			return
		}
	case "file":
		if item.Type == "anime" && !a.safeLibraryFile(item.LibraryID, item.Path) {
			http.NotFound(w, r)
			return
		}
		a.serveFile(w, r, item.Path, item.MediaType, item.ETag)
		return
	case "files":
		if len(parts) == 4 && parts[3] == "content" {
			file, fileErr := a.fileByID(item.ID, parts[2])
			if fileErr != nil {
				for _, attached := range item.Files {
					if attached.ID == parts[2] && attached.Role == "narration" {
						file, fileErr = attached, nil
						break
					}
				}
			}
			if fileErr != nil || item.Type == "anime" && !a.safeLibraryFile(item.LibraryID, file.Path) {
				http.NotFound(w, r)
				return
			}
			a.serveFile(w, r, file.Path, file.MediaType, file.ETag)
			return
		}
	case "pages":
		if len(parts) == 2 {
			a.pageList(w, r, item)
			return
		}
		if len(parts) == 3 {
			n, err := strconv.Atoi(parts[2])
			if err != nil {
				http.NotFound(w, r)
				return
			}
			a.servePage(w, r, item, n)
			return
		}
	case "assets":
		if len(parts) == 4 {
			idx, err := strconv.Atoi(parts[3])
			if err == nil {
				a.serveAsset(w, r, item, parts[2], idx)
				return
			}
		}
	}
	http.NotFound(w, r)
}
func (a *App) safeLibraryFile(libraryID, path string) bool {
	lib, ok := findLibrary(a.configSnapshot().Libraries, libraryID)
	if !ok || lib.Path == "" {
		return false
	}
	root, err := filepath.EvalSymlinks(lib.Path)
	if err != nil {
		return false
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil || !pathWithin(root, resolved) {
		return false
	}
	info, err := os.Lstat(resolved)
	return err == nil && info.Mode().IsRegular()
}

func (a *App) serveFile(w http.ResponseWriter, r *http.Request, path, mediaType, etag string) {
	if expected := r.URL.Query().Get("fileSha256"); expected != "" {
		if !syncHash.MatchString(expected) || etag != `"sha256-`+expected+`"` {
			http.Error(w, "The media edition changed. Refresh before resuming.", http.StatusConflict)
			return
		}
	}
	f, err := os.Open(path)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	w.Header().Set("Content-Type", mediaType)
	w.Header().Set("ETag", etag)
	w.Header().Set("Content-Disposition", fmt.Sprintf("inline; filename=%q", filepath.Base(path)))
	http.ServeContent(w, r, filepath.Base(path), info.ModTime(), f)
}
func (a *App) rawAssets(id string) (map[string][]string, error) {
	var raw string
	err := a.db.QueryRow("SELECT assets_json FROM items WHERE id=?", id).Scan(&raw)
	assets := map[string][]string{}
	if err == nil {
		err = json.Unmarshal([]byte(raw), &assets)
	}
	return assets, err
}
func (a *App) serveAsset(w http.ResponseWriter, r *http.Request, item Item, kind string, index int) {
	assets, err := a.rawAssets(item.ID)
	if err != nil || index < 0 || index >= len(assets[kind]) {
		http.NotFound(w, r)
		return
	}
	path := assets[kind][index]
	if item.Type == "anime" && !a.safeLibraryFile(item.LibraryID, path) {
		http.NotFound(w, r)
		return
	}
	if path == embeddedMusicCover && item.Type == "music" {
		revision := artworkFileRevision(item.Path)
		if !checkArtworkRevision(w, r, revision) {
			return
		}
		data, mediaType, pictureErr := embeddedMusicPicture(item.Path)
		if pictureErr != nil {
			http.NotFound(w, r)
			return
		}
		if artworkFileRevision(item.Path) != revision {
			w.Header().Set("Cache-Control", "no-store")
			http.Error(w, "Artwork changed. Refresh the catalog.", http.StatusConflict)
			return
		}
		w.Header().Set("Content-Type", mediaType)
		w.Header().Set("ETag", `"embedded-cover-`+revision+`"`)
		http.ServeContent(w, r, "cover", time.Unix(item.MTime, 0), bytes.NewReader(data))
		return
	}
	serveArtworkFile(w, r, path)
}

const (
	maxComicEntries       = 100_000
	maxComicEntryName     = 4_096
	maxComicEntryNames    = 16 << 20
	maxComicPageBytes     = 256 << 20
	maxComicCompressRatio = 1_000
	maxComicManifestBytes = 2 << 20
)

func comicPageMIME(name string) string {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".webp":
		return "image/webp"
	case ".gif":
		return "image/gif"
	default:
		return ""
	}
}

func comicPages(item Item) (*zip.ReadCloser, []*zip.File, error) {
	if err := validateComicType(item); err != nil {
		return nil, nil, err
	}
	zr, err := zip.OpenReader(item.Path)
	if err != nil {
		return nil, nil, err
	}
	pages, err := validatedComicEntries(zr.File)
	if err != nil {
		zr.Close()
		return nil, nil, err
	}
	return zr, pages, nil
}

func (a *App) verifiedComicPages(ctx context.Context, item Item) (*os.File, []*zip.File, error) {
	if err := validateComicType(item); err != nil {
		return nil, nil, err
	}
	// Scanning already validates each accepted content hash. Reuse the same
	// source-stamp-bound validation as comic covers instead of hashing a
	// multi-gigabyte archive again for the manifest and every page request.
	revision, err := a.comicCovers.load(ctx, item.Path, item.SHA256, false)
	if err != nil {
		return nil, nil, err
	}
	file, err := openComicSource(item.Path)
	if err != nil {
		return nil, nil, err
	}
	fail := func(err error) (*os.File, []*zip.File, error) {
		file.Close()
		return nil, nil, err
	}
	stamp, err := comicSourceStamp(file)
	if err != nil || stamp != revision.stamp {
		return fail(fmt.Errorf("document revision changed"))
	}
	info, err := file.Stat()
	if err != nil {
		return fail(err)
	}
	zr, err := zip.NewReader(file, info.Size())
	if err != nil {
		return fail(err)
	}
	pages, err := validatedComicEntries(zr.File)
	if err != nil {
		return fail(err)
	}
	after, err := comicSourceStamp(file)
	if err != nil || after != stamp {
		return fail(fmt.Errorf("document revision changed"))
	}
	return file, pages, nil
}

func validateComicType(item Item) error {
	ext := strings.ToLower(filepath.Ext(item.Path))
	if ext == ".pdf" || strings.EqualFold(item.MediaType, "application/pdf") {
		return fmt.Errorf("PDF page streaming is not supported")
	}
	if ext != ".cbz" {
		return fmt.Errorf("not a CBZ")
	}
	return nil
}

func validatedComicEntries(files []*zip.File) ([]*zip.File, error) {
	if len(files) > maxComicEntries {
		return nil, fmt.Errorf("archive has too many entries")
	}
	pages := []*zip.File{}
	seen := make(map[string]struct{}, len(files))
	totalNameBytes := 0
	for _, f := range files {
		if len(f.Name) > maxComicEntryName {
			return nil, fmt.Errorf("archive entry name is too long")
		}
		totalNameBytes += len(f.Name)
		if totalNameBytes > maxComicEntryNames {
			return nil, fmt.Errorf("archive directory metadata is too large")
		}
		if _, exists := seen[f.Name]; exists {
			return nil, fmt.Errorf("archive contains duplicate entry %q", f.Name)
		}
		seen[f.Name] = struct{}{}
		if f.FileInfo().IsDir() || comicPageMIME(f.Name) == "" {
			continue
		}
		if f.Flags&1 != 0 || f.UncompressedSize64 > maxComicPageBytes {
			return nil, fmt.Errorf("unsafe comic page %q", f.Name)
		}
		if f.CompressedSize64 > 0 && f.UncompressedSize64/f.CompressedSize64 > maxComicCompressRatio {
			return nil, fmt.Errorf("unsafe compression ratio for %q", f.Name)
		}
		pages = append(pages, f)
	}
	sort.Slice(pages, func(i, j int) bool {
		left, right := strings.ToLower(pages[i].Name), strings.ToLower(pages[j].Name)
		if left != right {
			return left < right
		}
		return pages[i].Name < pages[j].Name
	})
	if len(pages) == 0 {
		return nil, fmt.Errorf("CBZ contains no supported image pages")
	}
	return pages, nil
}
func (a *App) pageList(w http.ResponseWriter, r *http.Request, item Item) {
	archive, pages, err := a.verifiedComicPages(r.Context(), item)
	if err != nil {
		writeComicArchiveError(w, err)
		return
	}
	defer archive.Close()
	list := make([]map[string]any, len(pages))
	for i, p := range pages {
		list[i] = map[string]any{
			"number": i, "name": p.Name, "size": p.UncompressedSize64, "crc32": p.CRC32,
			"mediaType": comicPageMIME(p.Name),
			"url":       fmt.Sprintf("%s/api/v1/items/%s/pages/%d?documentSha256=%s", baseURL(r), item.ID, i, item.SHA256),
		}
	}
	etag := `"pages-` + item.SHA256 + `"`
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	response, err := json.Marshal(envelope{"cloudshelf/v1", map[string]any{"itemId": item.ID, "documentSha256": item.SHA256, "manifestVersion": 1, "pageCount": len(list), "pages": list}})
	if err != nil || len(response) > maxComicManifestBytes {
		writeJSON(w, http.StatusRequestEntityTooLarge, envelope{"cloudshelf/v1", map[string]string{"error": "comic manifest exceeds the supported size"}})
		return
	}
	w.Header().Set("ETag", etag)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(response)))
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(response)
}

func writeComicArchiveError(w http.ResponseWriter, err error) {
	status := http.StatusBadRequest
	if strings.Contains(err.Error(), "PDF page streaming") {
		status = http.StatusUnsupportedMediaType
	} else if strings.Contains(err.Error(), "document revision changed") {
		status = http.StatusConflict
	}
	writeJSON(w, status, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
}

func (a *App) servePage(w http.ResponseWriter, r *http.Request, item Item, n int) {
	if expected := r.URL.Query().Get("documentSha256"); expected != "" && !strings.EqualFold(expected, item.SHA256) {
		writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "document revision changed"}})
		return
	}
	if n == 0 {
		a.serveComicCover(w, r, item)
		return
	}
	archive, pages, err := a.verifiedComicPages(r.Context(), item)
	if err != nil {
		writeComicArchiveError(w, err)
		return
	}
	if n < 0 || n >= len(pages) {
		archive.Close()
		http.NotFound(w, r)
		return
	}
	defer archive.Close()
	page := pages[n]
	etag := fmt.Sprintf(`"page-%s-%d-%08x"`, item.SHA256, n, page.CRC32)
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	reader, err := page.Open()
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	validated, err := os.CreateTemp("", "cloudshelf-comic-page-*")
	if err != nil {
		reader.Close()
		http.Error(w, "could not validate comic page", 500)
		return
	}
	defer func() { validated.Close(); os.Remove(validated.Name()) }()
	written, copyErr := io.Copy(validated, io.LimitReader(reader, maxComicPageBytes+1))
	closeErr := reader.Close()
	if copyErr != nil || closeErr != nil || written != int64(page.UncompressedSize64) || written > maxComicPageBytes {
		http.Error(w, "comic page failed archive validation", 500)
		return
	}
	if _, err := validated.Seek(0, io.SeekStart); err != nil {
		http.Error(w, "could not read validated comic page", 500)
		return
	}
	if edge := comicPageEdge(r); edge > 0 && a.hls != nil {
		path, err := a.comicPageDerivative(r.Context(), item, n, edge, validated.Name())
		if err == nil {
			a.serveComicPageDerivative(w, r, path, fmt.Sprintf(`"page-%s-%d-%08x-e%d"`, item.SHA256, n, page.CRC32, edge))
			return
		}
		// Fall back to the original page rather than failing the reader.
		log.Printf("comic page derivative %s/%d: %v", item.ID, n, err)
	}
	w.Header().Set("Content-Type", comicPageMIME(page.Name))
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Header().Set("ETag", etag)
	http.ServeContent(w, r, filepath.Base(page.Name), time.Time{}, validated)
}

var cores = map[string]string{"gb": "mgba_libretro_android.so", "gbc": "mgba_libretro_android.so", "gba": "mgba_libretro_android.so", "nds": "melonds_libretro_android.so", "nes": "fceumm_libretro_android.so", "sfc": "snes9x_libretro_android.so", "snes": "snes9x_libretro_android.so", "genesis": "genesis_plus_gx_libretro_android.so", "megadrive": "genesis_plus_gx_libretro_android.so", "n64": "mupen64plus_next_gles3_libretro_android.so", "psx": "pcsx_rearmed_libretro_android.so"}
var platformNames = map[string]string{"gb": "Game Boy", "gbc": "Game Boy Color", "gba": "Game Boy Advance", "nds": "Nintendo DS", "nes": "Nintendo Entertainment System", "sfc": "スーパーファミコン", "snes": "Super Nintendo", "genesis": "Sega Genesis", "megadrive": "Sega Mega Drive", "n64": "Nintendo 64", "psx": "PlayStation", "ps2": "PlayStation 2", "gc": "Nintendo GameCube"}
var japanesePlatformNames = map[string]string{"gb": "ゲームボーイ", "gbc": "ゲームボーイカラー", "gba": "ゲームボーイアドバンス", "nds": "ニンテンドーDS", "nes": "ファミリーコンピュータ", "sfc": "スーパーファミコン"}

func localizedPlatformName(platform, language string) string {
	if language == "ja" && japanesePlatformNames[platform] != "" {
		return japanesePlatformNames[platform]
	}
	return platformNames[platform]
}

func gameMetadata(platform, contentFileID string) *GameMetadata {
	launch := LaunchMetadata{Type: "retroarch", ContentFileID: contentFileID, SuggestedCore: cores[platform]}
	if platform == "ps2" {
		launch = LaunchMetadata{Type: "play", ContentFileID: contentFileID}
	}
	if platform == "gc" {
		launch = LaunchMetadata{Type: "dolphin", ContentFileID: contentFileID}
	}
	return &GameMetadata{PlatformID: platform, PlatformName: platformNames[platform], Launch: launch}
}

func pegasusLaunch(platform string) (string, bool) {
	if platform == "gc" {
		return "am start --user 0 -n org.dolphinemu.dolphinemu/org.dolphinemu.dolphinemu.ui.main.MainActivity -a android.intent.action.VIEW -d {file.documenturi} -f 1", true
	}
	if platform == "ps2" {
		return "am start --user 0 -n com.virtualapplications.play/com.virtualapplications.play.MainActivity -a android.intent.action.VIEW -d {file.documenturi} -f 1", true
	}
	core := cores[platform]
	if core == "" {
		return "", false
	}
	return "am start --user 0 -n com.retroarch/com.retroarch.browser.retroactivity.RetroActivityFuture -e ROM {file.documenturi} -e LIBRETRO /data/user/0/com.retroarch/cores/" + core + " -e CONFIGFILE /storage/emulated/0/Android/data/com.retroarch/files/retroarch.cfg", true
}

func manifestFile(file ItemFile, base string) map[string]any {
	url := file.ContentURL
	if strings.HasPrefix(url, "/") {
		url = base + url
	}
	return map[string]any{"path": file.RelativePath, "url": url, "size": file.Size, "mtime": file.MTime, "sha256": file.SHA256}
}

func pegasusAssets(assets map[string][]string) map[string][]string {
	return map[string][]string{
		"boxFront": assets["cover"], "background": assets["background"], "logo": assets["logo"],
		"screenshots": assets["screenshot"], "videos": assets["video"],
	}
}

func (a *App) pegasusManifest(w http.ResponseWriter, r *http.Request) {
	rows, err := a.db.Query("SELECT " + itemColumns + " FROM items WHERE type='game'")
	if err != nil {
		http.Error(w, err.Error(), 500)
		return
	}
	all := []Item{}
	for rows.Next() {
		item, _, scanErr := rowToItem(rows)
		if scanErr == nil {
			all = append(all, item)
		}
	}
	rows.Close()

	groups := map[string][]Item{}
	for i := range all {
		if _, supported := pegasusLaunch(all[i].Platform); !supported || a.populateFiles(&all[i]) != nil {
			continue
		}
		groups[all[i].Platform] = append(groups[all[i].Platform], all[i])
	}
	collections := []map[string]any{}
	keys := []string{}
	for platform := range groups {
		keys = append(keys, platform)
	}
	sort.Strings(keys)
	for _, platform := range keys {
		games := []map[string]any{}
		for _, item := range groups[platform] {
			copy := item
			absoluteItemURLs(&copy, baseURL(r))
			files := make([]map[string]any, 0, len(item.Files))
			var totalSize int64
			for _, file := range item.Files {
				files = append(files, manifestFile(file, baseURL(r)))
				totalSize += file.Size
			}
			games = append(games, map[string]any{"id": item.ID, "title": item.Title, "sortTitle": item.SortTitle, "summary": item.Summary, "description": item.Description, "path": item.RelativePath, "url": copy.FileURL, "size": totalSize, "mtime": item.MTime, "sha256": item.SHA256, "files": files, "assets": pegasusAssets(copy.Assets)})
		}
		launch, _ := pegasusLaunch(platform)
		collections = append(collections, map[string]any{"id": platform, "name": platformNames[platform], "shortName": strings.ToUpper(platform), "launch": launch, "games": games})
	}
	writeJSON(w, 200, map[string]any{"apiVersion": "cloudshelf/v1", "version": 2, "collections": collections})
}
