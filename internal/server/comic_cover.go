package server

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const maxComicCoverCacheBytes = 128 << 20
const maxComicRevisions = 4096

// Revision records and exact, CRC-checked cover bytes live only in this process.
// Never trust a persisted cache or second-resolution catalog mtime as validation.
// The gate bounds expensive work to one reader and coalesces concurrent misses.
// It is released before HTTP delivery; waiting and reads honor cancellation.
type comicCoverCache struct {
	once    sync.Once
	gate    chan struct{}
	entries map[string]*comicCoverRevision
	bytes   int
	clock   uint64
	hashes  uint64 // Whole-source validations, protected by gate.
}

type comicCoverRevision struct {
	stamp, hash string
	data        []byte
	name        string
	crc         uint32
	used        uint64
}

type comicContextReader struct {
	ctx context.Context
	r   io.Reader
}

func (r comicContextReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.r.Read(p)
}

func (c *comicCoverCache) lock(ctx context.Context) error {
	c.once.Do(func() {
		c.gate = make(chan struct{}, 1)
		c.entries = make(map[string]*comicCoverRevision)
	})
	select {
	case c.gate <- struct{}{}:
		if err := ctx.Err(); err != nil {
			<-c.gate
			return err
		}
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (c *comicCoverCache) drop(path string) {
	if old := c.entries[path]; old != nil {
		c.bytes -= cap(old.data)
	}
	delete(c.entries, path)
}

// seed records a source revision whose hash the catalog already trusts, so a later cover
// request for the same unchanged file does not rehash it.
func (c *comicCoverCache) seed(path, hash string) error {
	if err := c.lock(context.Background()); err != nil {
		return err
	}
	defer func() { <-c.gate }()
	file, err := openComicSource(path)
	if err != nil {
		return err
	}
	defer file.Close()
	stamp, err := comicSourceStamp(file)
	if err != nil {
		return err
	}
	if entry := c.entries[path]; entry != nil && entry.stamp == stamp && strings.EqualFold(entry.hash, hash) {
		return nil
	}
	c.drop(path)
	c.clock++
	c.entries[path] = &comicCoverRevision{stamp: stamp, hash: hash, used: c.clock}
	c.trim()
	return nil
}

func (c *comicCoverCache) trim() {
	for c.bytes > maxComicCoverCacheBytes || len(c.entries) > maxComicRevisions {
		oldest := ""
		for path, entry := range c.entries {
			if c.bytes > maxComicCoverCacheBytes && len(entry.data) == 0 {
				continue
			}
			if oldest == "" || entry.used < c.entries[oldest].used {
				oldest = path
			}
		}
		if c.bytes > maxComicCoverCacheBytes {
			entry := c.entries[oldest]
			c.bytes -= cap(entry.data)
			// Keep validation when evicting image bytes. A later miss only reads
			// the ZIP directory and cover, not the whole book.
			entry.data = nil
		} else {
			c.drop(oldest)
		}
	}
}

// expected is empty only for indexing. Request callers must supply the catalog
// hash. A changed known source fails closed until indexing accepts its revision.
func (c *comicCoverCache) load(ctx context.Context, path, expected string, cover bool) (comicCoverRevision, error) {
	if err := c.lock(ctx); err != nil {
		return comicCoverRevision{}, err
	}
	defer func() { <-c.gate }()
	fail := func(err error) (comicCoverRevision, error) { return comicCoverRevision{}, err }
	file, err := openComicSource(path)
	if err != nil {
		c.drop(path)
		return fail(err)
	}
	defer file.Close()
	stamp, err := comicSourceStamp(file)
	if err != nil {
		c.drop(path)
		return fail(err)
	}
	entry := c.entries[path]
	if entry != nil && entry.stamp != stamp {
		// Do not discard the changed marker on a request: repeated requests
		// must not rehash a changed multi-GB book ahead of the next scan.
		if expected != "" {
			return fail(fmt.Errorf("document revision changed"))
		}
		c.drop(path)
		entry = nil
	}
	if entry == nil {
		c.hashes++
		hash := sha256.New()
		if _, err := io.CopyBuffer(hash, comicContextReader{ctx, file}, make([]byte, 128<<10)); err != nil {
			return fail(err)
		}
		entry = &comicCoverRevision{stamp: stamp, hash: hex.EncodeToString(hash.Sum(nil))}
	}
	if expected != "" && !strings.EqualFold(expected, entry.hash) {
		return fail(fmt.Errorf("document revision changed"))
	}
	result := *entry
	if cover && result.data == nil {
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
		page := pages[0]
		reader, err := page.Open()
		if err != nil {
			return fail(err)
		}
		// Read one byte beyond the declared size so ZIP EOF/CRC validation
		// completes before headers, without ReadAll's capacity growth.
		data := make([]byte, int(page.UncompressedSize64)+1)
		n, readErr := io.ReadFull(comicContextReader{ctx, reader}, data)
		closeErr := reader.Close()
		validEOF := readErr == io.ErrUnexpectedEOF || (n == 0 && readErr == io.EOF)
		if !validEOF || closeErr != nil || uint64(n) != page.UncompressedSize64 {
			return fail(fmt.Errorf("comic page failed archive validation"))
		}
		result.data, result.name, result.crc = data[:n], page.Name, page.CRC32
	}
	// Validate the same open object AND the current pathname after all reads.
	// This catches in-place writes, restored mtimes and atomic replacements.
	after, err := comicSourceStamp(file)
	if err != nil || after != stamp {
		return fail(fmt.Errorf("document revision changed"))
	}
	current, err := openComicSource(path)
	if err != nil {
		return fail(fmt.Errorf("document revision changed"))
	}
	currentStamp, stampErr := comicSourceStamp(current)
	current.Close()
	if stampErr != nil || currentStamp != stamp {
		return fail(fmt.Errorf("document revision changed"))
	}
	if err := ctx.Err(); err != nil {
		return fail(err)
	}
	c.clock++
	result.used = c.clock
	c.drop(path)
	stored := result
	c.entries[path] = &stored
	c.bytes += cap(stored.data)
	c.trim()
	return result, nil
}

func (a *App) serveComicCover(w http.ResponseWriter, r *http.Request, item Item) {
	if err := validateComicType(item); err != nil {
		writeComicArchiveError(w, err)
		return
	}
	if !a.safeLibraryFile(item.LibraryID, item.Path) {
		http.NotFound(w, r)
		return
	}
	if decoded, err := hex.DecodeString(item.SHA256); err != nil || len(decoded) != sha256.Size {
		writeComicArchiveError(w, fmt.Errorf("document revision changed"))
		return
	}
	cover, err := a.comicCovers.load(r.Context(), item.Path, item.SHA256, true)
	if err != nil {
		if strings.Contains(err.Error(), "comic page failed archive validation") {
			http.Error(w, err.Error(), http.StatusInternalServerError)
		} else {
			writeComicArchiveError(w, err)
		}
		return
	}
	if !a.safeLibraryFile(item.LibraryID, item.Path) {
		http.NotFound(w, r)
		return
	}
	if !checkArtworkRevision(w, r, comicArtworkRevision(item)) {
		return
	}
	w.Header().Set("Content-Type", comicPageMIME(cover.name))
	w.Header().Set("ETag", fmt.Sprintf(`"page-%s-0-%08x"`, cover.hash, cover.crc))
	http.ServeContent(w, r, filepath.Base(cover.name), time.Time{}, bytes.NewReader(cover.data))
}
