package server

import (
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

// A dot-delimited suffix is allowed, but the longest primary stem owns it.
// Equal stems (for example two containers) require an explicit library rename.
func associateVideoSidecars(paths []string, candidates map[string]scannedFile) map[string][]scannedFile {
	result := map[string][]scannedFile{}
	for _, sub := range paths {
		if !animeSubtitleExtensions[strings.ToLower(filepath.Ext(sub))] {
			continue
		}
		subStem := strings.ToLower(strings.TrimSuffix(sub, filepath.Ext(sub)))
		owners := []string{}
		longest := -1
		for _, video := range paths {
			if !animePrimaryExtensions[strings.ToLower(filepath.Ext(video))] {
				continue
			}
			stem := strings.ToLower(strings.TrimSuffix(video, filepath.Ext(video)))
			if filepath.Dir(stem) != filepath.Dir(subStem) || (subStem != stem && !strings.HasPrefix(subStem, stem+".")) {
				continue
			}
			if len(stem) > longest {
				owners = nil
				longest = len(stem)
			}
			if len(stem) == longest {
				owners = append(owners, video)
			}
		}
		if len(owners) == 1 {
			result[owners[0]] = append(result[owners[0]], candidates[sub])
		} else if len(owners) > 1 {
			log.Printf("ambiguous video sidecar association: %s", sub)
		}
	}
	return result
}

// Source subtitle delivery preserves overlapping cues, styling and original bytes.
func (a *App) serveSourceSubtitle(w http.ResponseWriter, r *http.Request, itemID, fileID string) {
	item, err := a.itemByID(itemID)
	if err != nil || item.Type != "anime" {
		http.NotFound(w, r)
		return
	}
	file, err := a.fileByID(itemID, fileID)
	if err != nil || file.Role != "subtitle" || !a.safeLibraryFile(item.LibraryID, file.Path) {
		http.NotFound(w, r)
		return
	}
	if sha := r.URL.Query().Get("sha"); sha != "" && !strings.EqualFold(sha, file.SHA256) {
		http.Error(w, "subtitle revision changed", http.StatusConflict)
		return
	}
	stream, err := os.Open(file.Path)
	if err != nil {
		http.Error(w, "subtitle unavailable", 422)
		return
	}
	defer stream.Close()
	info, err := stream.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() > maxSubtitleBytes {
		http.Error(w, "subtitle exceeds the 16 MiB limit or is not a regular file", 422)
		return
	}
	w.Header().Set("Content-Type", file.MediaType)
	w.Header().Set("ETag", file.ETag)
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	http.ServeContent(w, r, file.Name, info.ModTime(), stream)
}

func sidecarMetadata(primary, file scannedFile, ordinal int) SubtitleStreamMetadata {
	stem := strings.TrimSuffix(filepath.Base(primary.path), filepath.Ext(primary.path))
	name := strings.TrimSuffix(filepath.Base(file.path), filepath.Ext(file.path))
	suffix := ""
	for index, c := range name {
		if c == '.' && strings.EqualFold(name[:index], stem) {
			suffix = name[index+1:]
			break
		}
	}
	value := SubtitleStreamMetadata{Index: ordinal, Codec: strings.TrimPrefix(strings.ToLower(filepath.Ext(file.path)), "."), External: true, FileID: file.id, FileSHA256: file.sha256, Title: suffix, LanguageKnown: true}
	// Filename hints are not container language declarations. Keep them separate.
	first := strings.Split(suffix, ".")[0]
	base := strings.Split(first, "-")[0]
	if len(base) == 2 || len(base) == 3 {
		valid := true
		for _, c := range base {
			if c < 'a' || c > 'z' {
				valid = false
			}
		}
		if valid {
			value.LanguageHint = normalizedLanguage(first)
			value.HintBasis = "filename suffix (not verified)"
		}
	}
	return value
}
