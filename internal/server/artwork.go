package server

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"mime"
	"net/http"
	"os"
	"path/filepath"
)

// Artwork versions use source metadata, not the unrelated game/book checksum.
// The fingerprint includes nanosecond mtime, size, inode and ctime on Mac/Linux.
// Hash it so catalog URLs never expose private source paths or filesystem data.
func artworkRevision(path string, info os.FileInfo) string {
	return artworkVersion(path + ":" + fileChangeFingerprint(info))
}

func artworkVersion(value string) string {
	sum := sha256.Sum256([]byte(value))
	return hex.EncodeToString(sum[:16])
}

func artworkFileRevision(path string) string {
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		return ""
	}
	return artworkRevision(path, info)
}

func versionedArtworkURL(url, revision string) string {
	if revision == "" {
		return url // Missing sources remain uncached and can recover after repair.
	}
	return url + "?artworkRevision=" + revision
}

func comicArtworkRevision(item Item) string {
	return artworkVersion("comic-cover-v1:" + item.SHA256)
}

// Never serve a replacement image under an old, immutable cache identity.
// Unversioned URLs remain available to older clients, but require revalidation.
func checkArtworkRevision(w http.ResponseWriter, r *http.Request, revision string) bool {
	expected := r.URL.Query().Get("artworkRevision")
	if expected != "" && (revision == "" || expected != revision) {
		w.Header().Set("Cache-Control", "no-store")
		http.Error(w, "Artwork changed. Refresh the catalog.", http.StatusConflict)
		return false
	}
	if expected != "" {
		w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	} else {
		w.Header().Set("Cache-Control", "private, no-cache")
	}
	return true
}

func serveArtworkFile(w http.ResponseWriter, r *http.Request, path string) {
	file, err := os.Open(path)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}
	revision := artworkRevision(path, info)
	if !checkArtworkRevision(w, r, revision) {
		return
	}
	w.Header().Set("Content-Type", mime.TypeByExtension(filepath.Ext(path)))
	w.Header().Set("ETag", fmt.Sprintf(`"artwork-%s"`, revision))
	http.ServeContent(w, r, filepath.Base(path), info.ModTime(), file)
}
