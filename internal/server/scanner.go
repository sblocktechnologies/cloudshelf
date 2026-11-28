package server

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"mime"
	"os"
	pathpkg "path"
	"path/filepath"
	"reflect"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

var extensions = map[string]map[string]bool{
	"game":  {".gb": true, ".gbc": true, ".gba": true, ".nds": true, ".nes": true, ".fds": true, ".sfc": true, ".smc": true, ".md": true, ".gen": true, ".bin": true, ".cue": true, ".z64": true, ".n64": true, ".v64": true, ".chd": true, ".pbp": true, ".iso": true, ".gcm": true, ".ciso": true, ".rvz": true},
	"comic": {".cbz": true, ".pdf": true},
	"book":  {".epub": true, ".pdf": true},
	"music": {".mp3": true, ".flac": true, ".m4a": true, ".aac": true, ".ogg": true, ".opus": true, ".wav": true, ".aif": true, ".aiff": true},
	"anime": {".mkv": true, ".mp4": true, ".m4v": true, ".webm": true, ".srt": true, ".vtt": true, ".ass": true, ".ssa": true, ".idx": true, ".sub": true, ".sup": true},
}

var animePrimaryExtensions = map[string]bool{".mkv": true, ".mp4": true, ".m4v": true, ".webm": true}
var animeSubtitleExtensions = map[string]bool{".srt": true, ".vtt": true, ".ass": true, ".ssa": true, ".idx": true, ".sub": true, ".sup": true}

type existingFile struct {
	size, mtime int64
	hash        string
}

type scannedFile struct {
	id, relativePath, path, mediaType, sha256 string
	size, mtime                               int64
}

type scannedItem struct {
	id, platform string
	primary      scannedFile
	files        []scannedFile
	roles        []string
}

type preparedScannedItem struct {
	scanned                                scannedItem
	title, sortTitle, summary, description string
	series, assetsJSON, mediaJSON          string
	number                                 float64
	media                                  MediaMetadata
}

func stableID(libraryID, relative string) string {
	sum := sha256.Sum256([]byte(libraryID + "\x00" + relative))
	return hex.EncodeToString(sum[:12])
}

func hashFile(path string) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	h := sha256.New()
	if _, err := io.Copy(h, file); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

var hashFileForScan = hashFile

// fileChangeFingerprint adds inode and change-time identity when the host
// exposes it. This detects an in-place replacement even when size and mtime
// are restored, without reading a multi-gigabyte ISO on every catalog scan.
func fileChangeFingerprint(info os.FileInfo) string {
	var inode, changeSec, changeNSec uint64
	value := reflect.ValueOf(info.Sys())
	if value.IsValid() && value.Kind() == reflect.Pointer && !value.IsNil() {
		value = value.Elem()
	}
	if value.IsValid() && value.Kind() == reflect.Struct {
		if field := value.FieldByName("Ino"); field.IsValid() && field.CanUint() {
			inode = field.Uint()
		}
		for _, name := range []string{"Ctimespec", "Ctim"} {
			field := value.FieldByName(name)
			if !field.IsValid() || field.Kind() != reflect.Struct {
				continue
			}
			if sec := field.FieldByName("Sec"); sec.IsValid() && sec.CanInt() {
				changeSec = uint64(sec.Int())
			}
			if nsec := field.FieldByName("Nsec"); nsec.IsValid() && nsec.CanInt() {
				changeNSec = uint64(nsec.Int())
			}
			break
		}
	}
	return fmt.Sprintf("%d:%d:%d:%d:%d", info.Size(), info.ModTime().UnixNano(), inode, changeSec, changeNSec)
}

// sampledFileFingerprint cheaply detects content replacement on hosts where
// file identity or change-time data is unavailable. It reads bounded regions
// from the beginning, middle, and end instead of rehashing each audio file on
// every periodic scan.
func sampledFileFingerprint(path string, size int64) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	const sampleSize int64 = 64 << 10
	positions := []int64{0}
	if size > sampleSize {
		positions = append(positions, max(0, size/2-sampleSize/2), max(0, size-sampleSize))
	}
	seen := map[int64]bool{}
	for _, position := range positions {
		if seen[position] {
			continue
		}
		seen[position] = true
		length := min(sampleSize, size-position)
		if length <= 0 {
			continue
		}
		if _, err := io.CopyN(hash, io.NewSectionReader(file, position, length), length); err != nil {
			return "", err
		}
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}

func (a *App) scanAll() {
	a.scanMu.Lock()
	defer a.scanMu.Unlock()
	for _, lib := range a.configSnapshot().Libraries {
		if lib.Type == "notebook" {
			continue
		}
		if err := a.scanLibrary(lib); err != nil {
			log.Printf("scan %s: %v", lib.ID, err)
		}
	}
}

func (a *App) scanLibrary(lib LibraryConfig) error {
	scanID := fmt.Sprintf("%d", time.Now().UnixNano())
	if a.contentFingerprints == nil {
		a.contentFingerprints = a.loadFileFingerprints()
	}
	tracked := map[string]string{}
	a.scanMetadataKeys = map[string]bool{}
	defer func() { a.scanMetadataKeys = nil }()
	old := map[string]existingFile{}
	rows, err := a.db.Query("SELECT relative_path,size,mtime,sha256 FROM item_files f JOIN items i ON i.id=f.item_id WHERE i.library_id=?", lib.ID)
	if err != nil {
		return err
	}
	for rows.Next() {
		var rel string
		var f existingFile
		if rows.Scan(&rel, &f.size, &f.mtime, &f.hash) == nil {
			old[rel] = f
		}
	}
	rows.Close()

	resolvedLibraryRoot, err := filepath.EvalSymlinks(lib.Path)
	if err != nil {
		return fmt.Errorf("resolve library root: %w", err)
	}
	candidates := map[string]scannedFile{}
	err = filepath.WalkDir(resolvedLibraryRoot, func(path string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if entry.IsDir() {
			if path != lib.Path && strings.HasPrefix(entry.Name(), ".") {
				return filepath.SkipDir
			}
			if entry.Name() == "media" {
				return filepath.SkipDir
			}
			return nil
		}
		if entry.Type()&os.ModeSymlink != 0 {
			return nil
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			return nil
		}
		resolvedPath, err := filepath.EvalSymlinks(path)
		if err != nil || !pathWithin(resolvedLibraryRoot, resolvedPath) {
			return nil
		}
		// Finder writes AppleDouble resource forks as ._name files on non-Apple
		// storage. They are not playable media even when they retain .mp3.
		if strings.HasPrefix(entry.Name(), "._") {
			return nil
		}
		ext := strings.ToLower(filepath.Ext(entry.Name()))
		if !extensions[lib.Type][ext] {
			return nil
		}
		rel, err := filepath.Rel(resolvedLibraryRoot, resolvedPath)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)
		path = resolvedPath
		hash := ""
		fingerprintKey := lib.ID + "\x00" + rel
		fingerprint := fileChangeFingerprint(info)
		comicArchive := lib.Type == "comic" && ext == ".cbz"
		fingerprintTracked := ext == ".iso" || ext == ".gcm" || ext == ".ciso" || ext == ".rvz" || comicArchive || lib.Type == "music" || (lib.Type == "anime" && animePrimaryExtensions[ext])
		if lib.Type == "music" || (lib.Type == "anime" && animePrimaryExtensions[ext]) {
			sample, sampleErr := sampledFileFingerprint(path, info.Size())
			if sampleErr != nil {
				return sampleErr
			}
			fingerprint += ":" + sample
		}
		if prev, ok := old[rel]; ok && prev.size == info.Size() && prev.mtime == info.ModTime().Unix() {
			if !fingerprintTracked || a.contentFingerprints[fingerprintKey] == fingerprint {
				hash = prev.hash
			}
		}
		if comicArchive && hash != "" {
			// The fingerprint still matches the hash the catalog validated, so tell the cover
			// cache instead of rereading the whole archive after a restart.
			if seedErr := a.comicCovers.seed(path, hash); seedErr != nil {
				return seedErr
			}
		} else if comicArchive {
			// Validate the complete archive once per strong source revision.
			// Cover misses can then read only the image, including after eviction.
			revision, revisionErr := a.comicCovers.load(context.Background(), path, "", false)
			if revisionErr != nil {
				return revisionErr
			}
			hash = revision.hash
		}
		if hash == "" {
			hash, err = hashFileForScan(path)
			if err != nil {
				return err
			}
		}
		if fingerprintTracked {
			a.contentFingerprints[fingerprintKey] = fingerprint
			tracked[rel] = fingerprint
		}
		mediaType := mime.TypeByExtension(ext)
		if ext == ".cbz" {
			mediaType = "application/vnd.comicbook+zip"
		} else if lib.Type == "music" {
			mediaType = musicMediaType(ext)
		} else if lib.Type == "anime" {
			mediaType = videoMediaType(ext)
		}
		if mediaType == "" {
			mediaType = "application/octet-stream"
		}
		candidates[rel] = scannedFile{stableID(lib.ID, rel), rel, path, mediaType, hash, info.Size(), info.ModTime().Unix()}
		return nil
	})
	if err != nil {
		return err
	}

	items := groupScannedFiles(lib, candidates)
	var loudness map[string]loudnessMeasurement
	if lib.Type == "music" {
		loudness = a.measureLibraryLoudness(lib, items)
	}
	prepared := make([]preparedScannedItem, 0, len(items))
	for _, scanned := range items {
		meta := decodeSidecar(scanned.primary.path + ".json")
		embedded := a.extractMetadataForScan(lib.Type, scanned.primary.path, scanned.primary.sha256, lib.ID)
		fileTitle := strings.TrimSuffix(filepath.Base(scanned.primary.path), filepath.Ext(scanned.primary.path))
		title := firstValue(meta.Title, fileTitle)
		if lib.Type == "book" || lib.Type == "music" {
			title = firstValue(meta.Title, embedded.Title, fileTitle)
		}
		if lib.Type == "anime" && embedded.Media.Anime != nil {
			video := embedded.Media.Anime
			if meta.EpisodeTitle != "" {
				video.EpisodeTitle = meta.EpisodeTitle
			}
			if video.Kind == "episode" {
				title = firstValue(meta.Title, video.EpisodeTitle, fmt.Sprintf("Episode %02d", video.Episode))
			} else {
				title = firstValue(meta.Title, fileTitle)
			}
		}
		sortTitle := firstValue(meta.SortTitle, title)
		if lib.Type == "anime" && embedded.Media.Anime != nil {
			video := embedded.Media.Anime
			sortTitle = fmt.Sprintf("%s %04d %04d %s", video.Series, video.Season, video.Episode, title)
		}
		summary := firstValue(meta.Summary, embedded.Summary)
		description := firstValue(meta.Description, embedded.Description)
		series := firstValue(meta.Series, embedded.Series)
		number := meta.Number
		if number == 0 {
			number = embedded.Number
		}
		media := mergeMediaMetadata(lib.Type, embedded.Media, meta, series, number)
		if media.Anime != nil {
			for ordinal, file := range scanned.files {
				if scanned.roles[ordinal] == "subtitle" {
					track := sidecarMetadata(scanned.primary, file, ordinal)
					if track.Codec == "idx" {
						for _, paired := range scanned.files {
							if strings.EqualFold(strings.TrimSuffix(file.path, filepath.Ext(file.path))+".sub", paired.path) {
								track.PairedFileID = paired.id
							}
						}
					}
					media.Anime.SubtitleStreams = append(media.Anime.SubtitleStreams, track)
				}
			}
		}
		if lib.Type == "music" && media.Music != nil {
			media.Music.Lyrics = musicLyricsSummary(scanned.primary.path, embedded.lyrics)
		}
		assets, _ := json.Marshal(discoverAssetPaths(lib, scanned.primary.path, scanned.platform, embedded.embeddedCover))
		mediaJSON, _ := json.Marshal(media)
		prepared = append(prepared, preparedScannedItem{scanned, title, sortTitle, summary, description, series, string(assets), string(mediaJSON), number, media})
	}
	if lib.Type == "music" {
		applyMusicLoudness(prepared, loudness)
		for index := range prepared {
			mediaJSON, _ := json.Marshal(prepared[index].media)
			prepared[index].mediaJSON = string(mediaJSON)
		}
	}

	initialImport := len(old) == 0
	scanTime := time.Now()

	tx, err := a.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	// Rebuild a library's file ownership atomically. This releases file IDs
	// previously owned by legacy one-file items before grouping them under a CUE.
	if _, err = tx.Exec("DELETE FROM item_files WHERE item_id IN (SELECT id FROM items WHERE library_id=?)", lib.ID); err != nil {
		return err
	}
	for _, value := range prepared {
		scanned := value.scanned
		// added_at survives updates: rescans and metadata edits never make an item new again.
		_, err = tx.Exec(`INSERT INTO items(id,library_id,type,title,sort_title,summary,description,series,number,platform,assets_json,metadata_json,scan_id,added_at)
VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=excluded.title,sort_title=excluded.sort_title,summary=excluded.summary,description=excluded.description,series=excluded.series,number=excluded.number,platform=excluded.platform,assets_json=excluded.assets_json,metadata_json=excluded.metadata_json,scan_id=excluded.scan_id,added_at=CASE WHEN items.added_at>0 THEN items.added_at ELSE excluded.added_at END`,
			scanned.id, lib.ID, lib.Type, value.title, value.sortTitle, value.summary, value.description, value.series, value.number, scanned.platform, value.assetsJSON, value.mediaJSON, scanID, scannedAddedAt(initialImport, scanned.primary.mtime, scanTime))
		if err != nil {
			return err
		}
		for ordinal, file := range scanned.files {
			if _, err = tx.Exec(`INSERT INTO item_files(id,item_id,role,ordinal,relative_path,path,media_type,size,mtime,sha256) VALUES(?,?,?,?,?,?,?,?,?,?)`,
				file.id, scanned.id, scanned.roles[ordinal], ordinal, file.relativePath, file.path, file.mediaType, file.size, file.mtime, file.sha256); err != nil {
				return err
			}
		}
	}
	// Drop stored metadata for files this scan no longer saw, such as replaced revisions.
	staleRows, err := tx.Query("SELECT cache_key FROM file_metadata WHERE library_id=?", lib.ID)
	if err != nil {
		return err
	}
	var stale []string
	for staleRows.Next() {
		var key string
		if staleRows.Scan(&key) == nil && !a.scanMetadataKeys[key] {
			stale = append(stale, key)
		}
	}
	staleRows.Close()
	for _, key := range stale {
		if _, err = tx.Exec("DELETE FROM file_metadata WHERE cache_key=?", key); err != nil {
			return err
		}
	}
	if _, err = tx.Exec("DELETE FROM file_fingerprints WHERE library_id=?", lib.ID); err != nil {
		return err
	}
	for rel, fingerprint := range tracked {
		if _, err = tx.Exec("INSERT INTO file_fingerprints(library_id,relative_path,fingerprint) VALUES(?,?,?)", lib.ID, rel, fingerprint); err != nil {
			return err
		}
	}
	if _, err = tx.Exec("DELETE FROM items WHERE library_id=? AND scan_id<>?", lib.ID, scanID); err != nil {
		return err
	}
	if lib.Type == "anime" {
		if _, err = tx.Exec("DELETE FROM video_series_favorites WHERE series_id NOT IN (SELECT json_extract(metadata_json,'$.anime.seriesId') FROM items WHERE type='anime')"); err != nil {
			return err
		}
	}
	if err = tx.Commit(); err == nil {
		log.Printf("indexed %d %s items", len(items), lib.Name)
	}
	return err
}

func groupScannedFiles(lib LibraryConfig, candidates map[string]scannedFile) []scannedItem {
	paths := make([]string, 0, len(candidates))
	for rel := range candidates {
		paths = append(paths, rel)
	}
	sort.Strings(paths)
	used := map[string]bool{}
	excluded := map[string]bool{}
	items := []scannedItem{}

	if lib.Type == "anime" {
		subtitlesByPrimary := associateVideoSidecars(paths, candidates)
		for _, rel := range paths {
			primary := candidates[rel]
			if !animePrimaryExtensions[strings.ToLower(filepath.Ext(rel))] {
				continue
			}
			files, roles := []scannedFile{primary}, []string{"primary"}
			for _, subtitle := range subtitlesByPrimary[rel] {
				role := "subtitle"
				if strings.EqualFold(filepath.Ext(subtitle.path), ".sub") {
					for _, paired := range subtitlesByPrimary[rel] {
						if strings.EqualFold(strings.TrimSuffix(subtitle.path, filepath.Ext(subtitle.path))+".idx", paired.path) {
							role = "subtitle-data"
						}
					}
				}
				files, roles = append(files, subtitle), append(roles, role)
				used[subtitle.relativePath] = true
			}
			used[rel] = true
			items = append(items, scannedItem{primary.id, "", primary, files, roles})
		}
	}

	if lib.Type == "game" {
		for _, rel := range paths {
			cue := candidates[rel]
			if !strings.EqualFold(filepath.Ext(rel), ".cue") {
				continue
			}
			refs, err := cueReferencedPaths(Item{Path: cue.path, RelativePath: cue.relativePath})
			valid := err == nil && len(refs) > 0
			files := []scannedFile{cue}
			roles := []string{"primary"}
			for _, ref := range refs {
				file, exists := candidates[ref]
				if !exists || used[ref] || strings.EqualFold(filepath.Ext(ref), ".cue") {
					valid = false
					continue
				}
				files = append(files, file)
				roles = append(roles, "disc-data")
			}
			if !valid {
				excluded[rel] = true
				for _, ref := range refs {
					if _, exists := candidates[ref]; exists {
						used[ref] = true
					}
				}
				reason := "missing or conflicting referenced file"
				if err != nil {
					reason = err.Error()
				}
				log.Printf("excluding incomplete CUE set %s: %s", rel, reason)
				continue
			}
			for _, ref := range refs {
				used[ref] = true
			}
			used[rel] = true
			items = append(items, scannedItem{cue.id, platformFor(rel), cue, files, roles})
		}
	}
	for _, rel := range paths {
		if used[rel] || excluded[rel] {
			continue
		}
		file := candidates[rel]
		if lib.Type == "anime" && animeSubtitleExtensions[strings.ToLower(filepath.Ext(rel))] {
			log.Printf("ignoring unassociated anime subtitle %s", rel)
			continue
		}
		platform := ""
		if lib.Type == "game" {
			platform = platformFor(rel)
		}
		items = append(items, scannedItem{file.id, platform, file, []scannedFile{file}, []string{"primary"}})
	}
	return items
}

var animeSeriesPattern = regexp.MustCompile(`(?i)^(.*?)(?:\s+\((\d{4})\))?(?:\s+\{([a-z0-9]+)-([^}]+)\})?$`)
var animeSeasonPattern = regexp.MustCompile(`(?i)^season\s+(\d{1,3})$`)
var animeEpisodePattern = regexp.MustCompile(`(?i)(?:^|[ ._-])S(\d{1,3})E(\d{1,4})(?:[ ._-]*(?:E|-E?)(\d{1,4}))?(?:$|[ ._-])`)

func (a *App) libraryIDForPath(path string) string {
	for _, lib := range a.configSnapshot().Libraries {
		if lib.Type == "anime" && pathWithin(lib.Path, path) {
			return lib.ID
		}
	}
	return "anime"
}

func applyAnimeIdentity(value *AnimeMetadata, filePath string, libraries []LibraryConfig, libraryID string) {
	var root string
	for _, lib := range libraries {
		if lib.ID == libraryID {
			root = lib.Path
			break
		}
	}
	resolvedRoot, rootErr := filepath.EvalSymlinks(root)
	resolvedFile, fileErr := filepath.EvalSymlinks(filePath)
	if rootErr == nil {
		root = resolvedRoot
	}
	if fileErr == nil {
		filePath = resolvedFile
	}
	rel, err := filepath.Rel(root, filePath)
	if err != nil || !pathWithin(root, filePath) {
		rel = filepath.Base(filePath)
	}
	parts := strings.Split(filepath.ToSlash(rel), "/")
	seriesDir := strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	if len(parts) > 1 {
		seriesDir = parts[0]
	}
	match := animeSeriesPattern.FindStringSubmatch(seriesDir)
	series := strings.TrimSpace(seriesDir)
	if len(match) > 0 {
		series = strings.TrimSpace(match[1])
		if year, _ := strconv.Atoi(match[2]); year > 0 {
			value.Year = year
		}
		value.Provider, value.ProviderID = strings.ToLower(match[3]), strings.TrimSpace(match[4])
	}
	value.Series = series
	value.SeriesID = stableID(libraryID, "series\x00"+seriesDir)
	value.Kind = "movie"
	season := 0
	if len(parts) > 2 {
		if seasonMatch := animeSeasonPattern.FindStringSubmatch(parts[len(parts)-2]); len(seasonMatch) > 0 {
			season, _ = strconv.Atoi(seasonMatch[1])
		}
	}
	name := strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	if episodeMatch := animeEpisodePattern.FindStringSubmatch(" " + name + " "); len(episodeMatch) > 0 {
		parsedSeason, _ := strconv.Atoi(episodeMatch[1])
		if parsedSeason != season && season != 0 {
			return
		}
		season = parsedSeason
		value.Episode, _ = strconv.Atoi(episodeMatch[2])
		value.EpisodeEnd, _ = strconv.Atoi(episodeMatch[3])
		value.Kind = "episode"
	}
	if len(parts) > 1 && strings.Contains(strings.ToLower(parts[len(parts)-2]), "special") {
		value.Kind, season = "special", 0
	}
	value.Season = season
	value.SeasonID = stableID(libraryID, fmt.Sprintf("season\x00%s\x00%d", seriesDir, season))
}

func platformFor(relative string) string {
	if parts := strings.Split(relative, "/"); len(parts) > 1 {
		return strings.ToLower(parts[0])
	}
	return ""
}

func discoverAssetPaths(lib LibraryConfig, filePath, platform string, hasEmbeddedCover bool) map[string][]string {
	result := map[string][]string{}
	stem := strings.TrimSuffix(filepath.Base(filePath), filepath.Ext(filePath))
	base := filepath.Dir(filePath)
	if lib.Type == "game" && platform != "" {
		base = filepath.Join(lib.Path, platform, "media")
	}
	dirs := map[string][]string{
		"cover":      {"boxFront"},
		"spine":      {"boxSpine", "spines", "spine"},
		"background": {"background"},
		"logo":       {"logo"},
		"screenshot": {"screenshots"},
		"video":      {"videos"},
	}
	for role, roleDirs := range dirs {
		exts := []string{".png", ".jpg", ".jpeg", ".webp"}
		if role == "video" {
			exts = []string{".mp4", ".webm"}
		}
		for _, dir := range roleDirs {
			for _, ext := range exts {
				candidate := filepath.Join(base, dir, stem+ext)
				if _, err := os.Stat(candidate); err == nil {
					result[role] = append(result[role], candidate)
				}
			}
		}
	}
	// Per-item artwork sidecars are media-agnostic. Scrapers and users may
	// populate any supported package face without changing CloudShelf code.
	for role, suffixes := range map[string][]string{
		"cover":  {".cover.jpg", ".cover.png", ".cover.webp"},
		"spine":  {".spine.jpg", ".spine.png", ".spine.webp"},
		"back":   {".back.jpg", ".back.png", ".back.webp"},
		"wrap":   {".wrap.jpg", ".wrap.png", ".wrap.webp"},
		"top":    {".top.jpg", ".top.png", ".top.webp"},
		"bottom": {".bottom.jpg", ".bottom.png", ".bottom.webp"},
	} {
		for _, suffix := range suffixes {
			candidate := filePath + suffix
			if info, err := os.Lstat(candidate); err == nil && info.Mode().IsRegular() {
				alreadyPresent := false
				for _, existing := range result[role] {
					if existing == candidate {
						alreadyPresent = true
						break
					}
				}
				if !alreadyPresent {
					result[role] = append(result[role], candidate)
				}
			}
		}
	}
	if lib.Type == "anime" {
		seasonDir := filepath.Dir(filePath)
		seriesDir := filepath.Dir(seasonDir)
		if cover := namedImageWithin(lib.Path, seriesDir, "poster", "cover", "folder"); cover != "" {
			result["cover"] = append(result["cover"], cover)
		}
		if background := namedImageWithin(lib.Path, seriesDir, "fanart", "background", "backdrop"); background != "" {
			result["background"] = append(result["background"], background)
		}
		for role, stems := range map[string][]string{
			"spine": {"spine", "box spine"}, "back": {"back", "back cover", "rear"}, "wrap": {"wrap", "full cover"},
		} {
			if artwork := namedImageWithin(lib.Path, seriesDir, stems...); artwork != "" {
				result[role] = append(result[role], artwork)
			}
		}
		for _, suffix := range []string{".jpg", ".png", ".webp", ".thumb.jpg"} {
			candidate := filePath + suffix
			if info, err := os.Lstat(candidate); err == nil && info.Mode().IsRegular() && pathWithin(lib.Path, candidate) {
				result["thumbnail"] = append(result["thumbnail"], candidate)
			}
		}
	}
	if lib.Type == "music" {
		albumDir := filepath.Dir(filePath)
		artistDir := filepath.Dir(albumDir)
		if cover := namedImageWithin(lib.Path, albumDir, "cover", "folder", "front"); cover != "" {
			result["cover"] = append(result["cover"], cover)
		}
		if hasEmbeddedCover {
			result["cover"] = append(result["cover"], embeddedMusicCover)
		}
		for role, stems := range map[string][]string{
			"spine":   {"spine", "album spine"},
			"back":    {"back", "back cover", "rear"},
			"wrap":    {"wrap", "full cover"},
			"top":     {"top"},
			"bottom":  {"bottom"},
			"booklet": {"booklet", "liner notes"},
			"disc":    {"disc", "cd", "medium"},
		} {
			if artwork := namedImageWithin(lib.Path, albumDir, stems...); artwork != "" {
				result[role] = append(result[role], artwork)
			}
		}
		if poster := namedImageWithin(lib.Path, artistDir, "poster", "artist", "artist poster"); poster != "" {
			result["background"] = append(result["background"], poster)
		}
	}
	return result
}

func discoverPackageRecord(item Item) *PackageRecord {
	candidates := []string{item.Path + ".package.json"}
	switch item.Type {
	case "music":
		candidates = append(candidates, filepath.Join(filepath.Dir(item.Path), "package.json"))
	case "anime":
		candidates = append(candidates, filepath.Join(filepath.Dir(filepath.Dir(item.Path)), "package.json"))
	}
	for _, candidate := range candidates {
		info, err := os.Lstat(candidate)
		if err != nil || !info.Mode().IsRegular() || info.Size() > 64*1024 {
			continue
		}
		data, err := os.ReadFile(candidate)
		if err != nil {
			continue
		}
		var record PackageRecord
		if json.Unmarshal(data, &record) != nil || record.Format == "" || record.WidthMM <= 0 || record.HeightMM <= 0 || record.DepthMM <= 0 {
			continue
		}
		if record.EditionIdentity == "" {
			record.EditionIdentity = item.LibraryID + ":" + item.ID
			if item.Media.Music != nil && item.Media.Music.AlbumID != "" {
				record.EditionIdentity = item.LibraryID + ":" + item.Media.Music.AlbumID
			} else if item.Media.Anime != nil && item.Media.Anime.SeriesID != "" {
				record.EditionIdentity = item.LibraryID + ":" + item.Media.Anime.SeriesID
			}
		}
		if record.Material == "" {
			record.Material = "PLASTIC"
		}
		if record.Provenance == "" {
			record.Provenance = "VERIFIED_FORMAT"
		}
		if record.Source == "" {
			record.Source = "Catalog package sidecar"
		}
		if record.Version == 0 {
			record.Version = 1
		}
		full := PackagePanel{Right: 1, Bottom: 1}
		if record.Front.Right <= record.Front.Left || record.Front.Bottom <= record.Front.Top {
			record.Front = full
		}
		if record.Spine.Right <= record.Spine.Left || record.Spine.Bottom <= record.Spine.Top {
			record.Spine = full
		}
		if record.Back.Right <= record.Back.Left || record.Back.Bottom <= record.Back.Top {
			record.Back = full
		}
		return &record
	}
	return nil
}

func namedImageWithin(libraryRoot, directory string, stems ...string) string {
	resolvedRoot, err := filepath.EvalSymlinks(libraryRoot)
	if err != nil {
		return ""
	}
	resolvedDirectory, err := filepath.EvalSymlinks(directory)
	if err != nil || !pathWithin(resolvedRoot, resolvedDirectory) {
		return ""
	}
	entries, err := os.ReadDir(resolvedDirectory)
	if err != nil {
		return ""
	}
	for _, stem := range stems {
		for _, entry := range entries {
			if entry.Type()&os.ModeSymlink != 0 {
				continue
			}
			name := strings.ToLower(entry.Name())
			base := strings.TrimSuffix(name, filepath.Ext(name))
			ext := strings.ToLower(filepath.Ext(name))
			if !strings.EqualFold(base, stem) || (ext != ".jpg" && ext != ".jpeg" && ext != ".png" && ext != ".webp") {
				continue
			}
			candidate := filepath.Join(resolvedDirectory, entry.Name())
			info, infoErr := os.Lstat(candidate)
			if infoErr == nil && info.Mode().IsRegular() && pathWithin(resolvedRoot, candidate) {
				return candidate
			}
		}
	}
	return ""
}

func pathWithin(root, candidate string) bool {
	relative, err := filepath.Rel(root, candidate)
	return err == nil && relative != ".." && !strings.HasPrefix(relative, ".."+string(filepath.Separator))
}

func videoMediaType(ext string) string {
	switch ext {
	case ".mkv":
		return "video/x-matroska"
	case ".mp4", ".m4v":
		return "video/mp4"
	case ".webm":
		return "video/webm"
	case ".srt":
		return "application/x-subrip"
	case ".vtt":
		return "text/vtt"
	case ".ass", ".ssa":
		return "text/x-ssa"
	default:
		return "application/octet-stream"
	}
}

func musicMediaType(ext string) string {
	switch ext {
	case ".mp3":
		return "audio/mpeg"
	case ".flac":
		return "audio/flac"
	case ".m4a":
		return "audio/mp4"
	case ".aac":
		return "audio/aac"
	case ".ogg", ".opus":
		return "audio/ogg"
	case ".wav":
		return "audio/wav"
	case ".aif", ".aiff":
		return "audio/aiff"
	default:
		return "application/octet-stream"
	}
}

func (a *App) extractMetadataForScan(kind, path, hash, libraryID string) embeddedMetadata {
	if kind == "anime" {
		cacheKey := path + "\x00" + hash
		if cached, ok := a.videoMetadataCache[cacheKey]; ok {
			return cloneEmbeddedMetadata(cached)
		}
		cfg := a.configSnapshot()
		value := embeddedMetadata{Media: MediaMetadata{Anime: extractVideoMetadata(cfg.FFprobePath, path)}}
		applyAnimeIdentity(value.Media.Anime, path, cfg.Libraries, libraryID)
		value.Series, value.Number = value.Media.Anime.Series, float64(value.Media.Anime.Episode)
		if a.videoMetadataCache == nil || len(a.videoMetadataCache) > 4096 {
			a.videoMetadataCache = map[string]embeddedMetadata{}
		}
		a.videoMetadataCache[cacheKey] = cloneEmbeddedMetadata(value)
		return value
	}
	// Music tags and book length both read whole files, so reuse them until the bytes change.
	if kind != "music" && kind != "book" {
		return extractEmbeddedMetadata(kind, path)
	}
	cacheKey := path + "\x00" + hash
	if a.scanMetadataKeys != nil {
		a.scanMetadataKeys[cacheKey] = true
	}
	if cached, ok := a.fileMetadataCache[cacheKey]; ok {
		return cloneEmbeddedMetadata(cached)
	}
	value, stored := a.storedFileMetadata(cacheKey)
	if !stored {
		value = extractEmbeddedMetadata(kind, path)
		a.storeFileMetadata(cacheKey, libraryID, value)
	}
	if a.fileMetadataCache == nil || len(a.fileMetadataCache) > 4096 {
		a.fileMetadataCache = map[string]embeddedMetadata{}
	}
	a.fileMetadataCache[cacheKey] = cloneEmbeddedMetadata(value)
	return value
}

// fileMetadataVersion must change whenever music or book extraction changes, so stored
// results from older code are extracted again.
const fileMetadataVersion = 1

// storedMetadata is embeddedMetadata with its private fields exported for the catalog.
type storedMetadata struct {
	Title, Summary, Description, Series string
	Number                              float64
	Media                               MediaMetadata
	EmbeddedCover                       bool
	Lyrics                              string
}

func (a *App) storedFileMetadata(cacheKey string) (embeddedMetadata, bool) {
	var raw string
	if a.db.QueryRow("SELECT value_json FROM file_metadata WHERE cache_key=? AND version=?", cacheKey, fileMetadataVersion).Scan(&raw) != nil {
		return embeddedMetadata{}, false
	}
	var stored storedMetadata
	if json.Unmarshal([]byte(raw), &stored) != nil {
		return embeddedMetadata{}, false
	}
	return embeddedMetadata{Title: stored.Title, Summary: stored.Summary, Description: stored.Description, Series: stored.Series,
		Number: stored.Number, Media: stored.Media, embeddedCover: stored.EmbeddedCover, lyrics: stored.Lyrics}, true
}

func (a *App) storeFileMetadata(cacheKey, libraryID string, value embeddedMetadata) {
	raw, err := json.Marshal(storedMetadata{value.Title, value.Summary, value.Description, value.Series, value.Number,
		value.Media, value.embeddedCover, value.lyrics})
	if err == nil {
		_, err = a.db.Exec("INSERT OR REPLACE INTO file_metadata(cache_key,library_id,version,value_json) VALUES(?,?,?,?)",
			cacheKey, libraryID, fileMetadataVersion, string(raw))
	}
	if err != nil {
		log.Printf("store file metadata: %v", err)
	}
}

func cloneEmbeddedMetadata(value embeddedMetadata) embeddedMetadata {
	if value.Media.Anime != nil {
		anime := *value.Media.Anime
		anime.VideoStreams = append([]VideoStreamMetadata(nil), anime.VideoStreams...)
		anime.AudioStreams = append([]AudioStreamMetadata(nil), anime.AudioStreams...)
		anime.SubtitleStreams = append([]SubtitleStreamMetadata(nil), anime.SubtitleStreams...)
		value.Media.Anime = &anime
	}
	if value.Media.Music != nil {
		music := *value.Media.Music
		music.Genres = append([]string(nil), music.Genres...)
		if music.Loudness != nil {
			loudness := *music.Loudness
			music.Loudness = &loudness
		}
		if music.Lyrics != nil {
			lyrics := *music.Lyrics
			music.Lyrics = &lyrics
		}
		value.Media.Music = &music
	}
	if value.Media.Book != nil {
		book := *value.Media.Book
		book.Genres = append([]string(nil), book.Genres...)
		value.Media.Book = &book
	}
	return value
}

func firstValue(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return strings.TrimSpace(value)
		}
	}
	return ""
}

func mergeMediaMetadata(kind string, embedded MediaMetadata, meta sidecar, series string, number float64) MediaMetadata {
	switch kind {
	case "game":
		if embedded.Game == nil {
			embedded.Game = &GameMetadata{}
		}
		if meta.Language != "" {
			embedded.Game.Language = meta.Language
		}
	case "comic":
		value := embedded.Comic
		if value == nil {
			value = &ComicMetadata{}
		}
		value.Series, value.Number = series, number
		if meta.Volume != 0 {
			value.Volume = meta.Volume
		}
		if meta.Publisher != "" {
			value.Publisher = meta.Publisher
		}
		if meta.Year != 0 {
			value.Year = meta.Year
		}
		if meta.ReadingDirection != "" {
			value.ReadingDirection = meta.ReadingDirection
		}
		if meta.Language != "" {
			value.Language = meta.Language
		}
		if len(meta.Genres) > 0 {
			value.Genres = cleanTags(meta.Genres)
		}
		embedded.Comic = value
	case "book":
		value := embedded.Book
		if value == nil {
			value = &BookMetadata{}
		}
		value.Series, value.Number = series, number
		if meta.Author != "" {
			value.Author = meta.Author
		}
		if meta.Publisher != "" {
			value.Publisher = meta.Publisher
		}
		if meta.Published != "" {
			value.Published = meta.Published
		}
		if meta.Language != "" {
			value.Language = meta.Language
		}
		if meta.ISBN != "" {
			value.ISBN = meta.ISBN
		}
		if len(meta.Genres) > 0 {
			value.Genres = cleanTags(meta.Genres)
		}
		embedded.Book = value
	case "anime":
		value := embedded.Anime
		if value == nil {
			value = &AnimeMetadata{VideoStreams: []VideoStreamMetadata{}, AudioStreams: []AudioStreamMetadata{}, SubtitleStreams: []SubtitleStreamMetadata{}}
		}
		if meta.Kind != "" {
			value.Kind = meta.Kind
		}
		if meta.Series != "" {
			value.Series = meta.Series
		}
		if meta.Season != 0 {
			value.Season = meta.Season
		}
		if meta.Episode != 0 {
			value.Episode = meta.Episode
		}
		if meta.EpisodeEnd != 0 {
			value.EpisodeEnd = meta.EpisodeEnd
		}
		if meta.EpisodeTitle != "" {
			value.EpisodeTitle = meta.EpisodeTitle
		}
		if meta.Year != 0 {
			value.Year = meta.Year
		}
		if meta.Provider != "" {
			value.Provider = meta.Provider
		}
		if meta.ProviderID != "" {
			value.ProviderID = meta.ProviderID
		}
		embedded.Anime = value
	case "music":
		value := embedded.Music
		if value == nil {
			value = &MusicMetadata{}
		}
		value.Artist = firstValue(meta.Artist, value.Artist)
		value.ArtistSort = firstValue(meta.ArtistSort, value.ArtistSort)
		value.Album = firstValue(meta.Album, value.Album)
		value.AlbumSort = firstValue(meta.AlbumSort, value.AlbumSort)
		value.AlbumArtist = firstValue(meta.AlbumArtist, value.AlbumArtist)
		if meta.TrackNumber != 0 {
			value.TrackNumber = meta.TrackNumber
		}
		if meta.TrackTotal != 0 {
			value.TrackTotal = meta.TrackTotal
		}
		if meta.DiscNumber != 0 {
			value.DiscNumber = meta.DiscNumber
		}
		if meta.DiscTotal != 0 {
			value.DiscTotal = meta.DiscTotal
		}
		if meta.Year != 0 {
			value.Year = meta.Year
		}
		if meta.Date != "" {
			value.Date = meta.Date
		}
		if len(meta.Genres) > 0 {
			value.Genres = cleanTags(meta.Genres)
		}
		setMusicGrouping(value)
		embedded.Music = value
	}
	return embedded
}

func sortItems(items []Item) {
	sort.Slice(items, func(i, j int) bool { return strings.ToLower(items[i].SortTitle) < strings.ToLower(items[j].SortTitle) })
}

const itemColumns = "id,library_id,type,title,sort_title,summary,description,series,number,platform,assets_json,metadata_json,added_at"

// formatAddedAt renders a stored added_at value. Zero means unknown and is omitted.
func formatAddedAt(unix int64) string {
	if unix <= 0 {
		return ""
	}
	return time.Unix(unix, 0).UTC().Format(time.RFC3339)
}

// scannedAddedAt is the added_at value for an item a scan inserts. Items found by a later
// scan were added now. A library's first scan imports an existing collection, so its items
// use their primary file's modification time instead of all sharing the import moment.
func scannedAddedAt(initialImport bool, primaryMTime int64, now time.Time) int64 {
	if initialImport && primaryMTime > 0 && primaryMTime < now.Unix() {
		return primaryMTime
	}
	return now.Unix()
}

func rowToItem(row interface{ Scan(...any) error }) (Item, string, error) {
	var item Item
	var assetsJSON, metadataJSON string
	var addedAt int64
	err := row.Scan(&item.ID, &item.LibraryID, &item.Type, &item.Title, &item.SortTitle, &item.Summary, &item.Description, &item.Series, &item.Number, &item.Platform, &assetsJSON, &metadataJSON, &addedAt)
	if err != nil {
		return item, "", err
	}
	item.AddedAt = formatAddedAt(addedAt)
	_ = json.Unmarshal([]byte(assetsJSON), &item.Assets)
	_ = json.Unmarshal([]byte(metadataJSON), &item.Media)
	if item.Assets == nil {
		item.Assets = map[string][]string{}
	}
	return item, assetsJSON, nil
}

func (a *App) populateFiles(item *Item) error {
	rows, err := a.db.Query("SELECT id,role,ordinal,relative_path,path,media_type,size,mtime,sha256 FROM item_files WHERE item_id=? ORDER BY ordinal", item.ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	item.Files = []ItemFile{}
	for rows.Next() {
		var f ItemFile
		if err := rows.Scan(&f.ID, &f.Role, &f.Order, &f.RelativePath, &f.Path, &f.MediaType, &f.Size, &f.MTime, &f.SHA256); err != nil {
			return err
		}
		f.Name = filepath.Base(f.RelativePath)
		f.ETag = `"sha256-` + f.SHA256 + `"`
		f.ContentURL = "/api/v1/items/" + item.ID + "/files/" + f.ID + "/content"
		item.Files = append(item.Files, f)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	if len(item.Files) == 0 {
		return fmt.Errorf("item %s has no files", item.ID)
	}
	primary := item.Files[0]
	for _, f := range item.Files {
		if f.Role == "primary" {
			primary = f
			break
		}
	}
	item.RelativePath, item.Path, item.MediaType = primary.RelativePath, primary.Path, primary.MediaType
	item.Size, item.MTime, item.SHA256, item.ETag = primary.Size, primary.MTime, primary.SHA256, primary.ETag
	item.FileURL = primary.ContentURL
	item.Package = discoverPackageRecord(*item)
	// Keep route identities stable and version the artwork itself. Stat on each
	// catalog read so replacing a sidecar does not require a media rescan.
	for role, values := range item.Assets {
		urls := make([]string, len(values))
		for index, path := range values {
			if path == embeddedMusicCover && item.Type == "music" {
				path = item.Path
			}
			url := fmt.Sprintf("/api/v1/items/%s/assets/%s/%d", item.ID, role, index)
			urls[index] = versionedArtworkURL(url, artworkFileRevision(path))
		}
		item.Assets[role] = urls
	}
	if item.Type == "comic" && strings.EqualFold(filepath.Ext(primary.Path), ".cbz") && len(item.Assets["cover"]) == 0 {
		item.Assets["cover"] = []string{versionedArtworkURL("/api/v1/items/"+item.ID+"/pages/0", comicArtworkRevision(*item))}
	}
	if item.Type == "game" {
		language := ""
		if item.Media.Game != nil {
			language = item.Media.Game.Language
		}
		item.Media.Game = gameMetadata(item.Platform, primary.ID)
		item.Media.Game.Language = language
		item.Media.Game.PlatformName = localizedPlatformName(item.Platform, language)
	}
	if item.Type == "book" {
		a.attachNarration(item)
	}
	return nil
}

func (a *App) itemByID(id string) (Item, error) {
	item, _, err := rowToItem(a.db.QueryRow("SELECT "+itemColumns+" FROM items WHERE id=?", id))
	if err == nil {
		err = a.populateFiles(&item)
		return item, err
	}
	if err != sql.ErrNoRows {
		return item, err
	}
	notebook, notebookErr := a.notebookByID(id)
	if notebookErr != nil {
		return item, notebookErr
	}
	return notebookItem(notebook), nil
}

func (a *App) fileByID(itemID, fileID string) (ItemFile, error) {
	var f ItemFile
	err := a.db.QueryRow("SELECT id,role,ordinal,relative_path,path,media_type,size,mtime,sha256 FROM item_files WHERE item_id=? AND id=?", itemID, fileID).Scan(&f.ID, &f.Role, &f.Order, &f.RelativePath, &f.Path, &f.MediaType, &f.Size, &f.MTime, &f.SHA256)
	if err == nil {
		f.Name = filepath.Base(f.RelativePath)
		f.ETag = `"sha256-` + f.SHA256 + `"`
	}
	return f, err
}

func isNotFound(err error) bool { return err == sql.ErrNoRows }

var cueFilePattern = regexp.MustCompile(`(?im)^\s*FILE\s+"([^"]+)"`)

func cueReferencedPaths(item Item) ([]string, error) {
	data, err := os.ReadFile(item.Path)
	if err != nil {
		return nil, err
	}
	base := pathpkg.Dir(item.RelativePath)
	result := []string{}
	seen := map[string]bool{}
	for _, match := range cueFilePattern.FindAllSubmatch(data, -1) {
		name := strings.ReplaceAll(string(match[1]), "\\", "/")
		clean := pathpkg.Clean(name)
		if name == "" || strings.HasPrefix(name, "/") || clean == ".." || strings.HasPrefix(clean, "../") || strings.Contains(clean, ":") {
			return nil, fmt.Errorf("unsafe CUE reference %q", name)
		}
		rel := strings.TrimPrefix(pathpkg.Join(base, clean), "./")
		if seen[rel] {
			return nil, fmt.Errorf("duplicate CUE reference %q", name)
		}
		seen[rel] = true
		result = append(result, rel)
	}
	return result, nil
}

// loadFileFingerprints reads the change fingerprints recorded by earlier scans, keyed like
// contentFingerprints. A read error starts empty, which only costs one full rehash.
func (a *App) loadFileFingerprints() map[string]string {
	fingerprints := map[string]string{}
	rows, err := a.db.Query("SELECT library_id,relative_path,fingerprint FROM file_fingerprints")
	if err != nil {
		log.Printf("load file fingerprints: %v", err)
		return fingerprints
	}
	defer rows.Close()
	for rows.Next() {
		var libraryID, rel, fingerprint string
		if rows.Scan(&libraryID, &rel, &fingerprint) == nil {
			fingerprints[libraryID+"\x00"+rel] = fingerprint
		}
	}
	return fingerprints
}
