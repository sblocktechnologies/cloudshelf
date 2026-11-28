package server

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"html"
	"io"
	"math"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

// PDF documents get the same reader features as EPUBs through three derived resources, all keyed by
// the PDF's SHA-256 so renames keep them and a changed file loses them:
//
//   - the document summary: page sizes, the outline (table of contents), and whether there is text
//   - the text layer: every line with its words and boxes, for search, selection and lookups
//   - the text edition: a reflowable EPUB rebuilt from the text layer (pdf_edition.go)
//
// They are made on first request by poppler's command line tools and cached under
// data/pdf-documents/<sha>/. The PDF itself is never changed. Without poppler the routes answer 503
// and clients still read the pages.
const (
	pdfDocumentVersion = 1
	pdfUnitsPerPoint   = 10 // coordinates are integers in tenths of a PDF point
	maxPDFSourceBytes  = 1 << 30
	maxPDFPages        = 10_000
	pdfTextTimeout     = 3 * time.Minute
	pdfMinWordsForText = 200
	pdfMinWordsPerPage = 12
)

var errPDFToolsMissing = errors.New("PDF tools are not installed on this server")

// pdfTools names the poppler binaries the server found. Text is required; the others add features.
type pdfTools struct {
	Text   string // pdftotext: words and boxes
	HTML   string // pdftohtml: the outline
	Render string // pdftoppm: page images inside the text edition
	Images string // pdfimages: which pages are pictures
}

func (t pdfTools) available() bool { return t.Text != "" }

// findPDFTools looks in the configured directory, or else on PATH and the usual install locations.
// A launchd service has a minimal PATH, so Homebrew's directories are checked explicitly.
func findPDFTools(configuredDir string) pdfTools {
	find := func(name string) string {
		if runtime.GOOS == "windows" {
			name += ".exe"
		}
		if configuredDir != "" {
			candidate := filepath.Join(configuredDir, name)
			if isExecutableFile(candidate) {
				return candidate
			}
			return ""
		}
		if found, err := exec.LookPath(name); err == nil {
			if absolute, absErr := filepath.Abs(found); absErr == nil {
				return absolute
			}
		}
		for _, dir := range []string{"/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"} {
			candidate := filepath.Join(dir, name)
			if isExecutableFile(candidate) {
				return candidate
			}
		}
		return ""
	}
	return pdfTools{Text: find("pdftotext"), HTML: find("pdftohtml"), Render: find("pdftoppm"), Images: find("pdfimages")}
}

func isExecutableFile(path string) bool {
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		return false
	}
	return runtime.GOOS == "windows" || info.Mode().Perm()&0o111 != 0
}

// Extracted structure, in PDF points with the origin at the top left of the crop box.

type pdfWord struct {
	X0, Y0, X1, Y1 float64
	Text           string
}

type pdfLine struct {
	X0, Y0, X1, Y1 float64
	Words          []pdfWord
}

func (l pdfLine) text() string {
	parts := make([]string, len(l.Words))
	for i, word := range l.Words {
		parts[i] = word.Text
	}
	return strings.Join(parts, " ")
}

type pdfBlock struct {
	X0, Y0, X1, Y1 float64
	Lines          []pdfLine
}

type pdfPage struct {
	Width, Height float64
	Blocks        []pdfBlock
}

func (p pdfPage) wordCount() int {
	count := 0
	for _, block := range p.Blocks {
		for _, line := range block.Lines {
			count += len(line.Words)
		}
	}
	return count
}

type pdfOutlineItem struct {
	Title string `json:"title"`
	Page  int    `json:"page"`  // zero-based
	Level int    `json:"level"` // zero is the top level
}

type pdfExtract struct {
	Pages   []pdfPage
	Outline []pdfOutlineItem
	// PageImages counts the embedded pictures on each page, or is nil when pdfimages was not available.
	PageImages []int
}

func (e pdfExtract) wordCount() int {
	count := 0
	for _, page := range e.Pages {
		count += page.wordCount()
	}
	return count
}

// hasText reports whether the PDF carries enough real text for search, selection and a text edition.
// A scan with a stray watermark or page stamps does not count.
func (e pdfExtract) hasText() bool {
	words := e.wordCount()
	return words >= pdfMinWordsForText && words >= len(e.Pages)*pdfMinWordsPerPage/4
}

// reflowable reports whether the text can be rebuilt as running prose. A designed book, where the
// meaning sits in the layout (chat bubbles with avatars, a magazine, a picture book), reads badly
// reflowed, so it keeps its pages only. The sign is several pictures on a large share of its text pages.
func (e pdfExtract) reflowable() bool {
	if !e.hasText() {
		return false
	}
	textPages, designedPages := 0, 0
	for index, page := range e.Pages {
		if page.wordCount() < pdfFigureTextWords {
			continue
		}
		textPages++
		if index < len(e.PageImages) && e.PageImages[index] >= pdfDesignedPageImages {
			designedPages++
		}
	}
	return textPages == 0 || float64(designedPages) < float64(textPages)*pdfDesignedPageShare
}

const (
	pdfDesignedPageImages = 3    // this many pictures make a text page a designed page
	pdfDesignedPageShare  = 0.25 // this share of designed pages makes a designed book
	pdfExtractCacheFormat = 2    // bump when the cached extract gains fields
)

// API shapes.

type pdfDocumentSummary struct {
	Version        int              `json:"version"`
	DocumentSHA256 string           `json:"documentSha256"`
	PageCount      int              `json:"pageCount"`
	UnitsPerPoint  int              `json:"unitsPerPoint"`
	PageSizes      [][2]int         `json:"pageSizes"`
	Outline        []pdfOutlineItem `json:"outline"`
	Text           pdfTextSummary   `json:"text"`
}

type pdfTextSummary struct {
	Available bool `json:"available"`
	Words     int  `json:"words"`
	Pages     int  `json:"pages"`   // pages that have any text
	Edition   bool `json:"edition"` // the text reads well reflowed, so a text edition can be built
}

type pdfTextLayer struct {
	Version        int                `json:"version"`
	DocumentSHA256 string             `json:"documentSha256"`
	PageCount      int                `json:"pageCount"`
	UnitsPerPoint  int                `json:"unitsPerPoint"`
	Pages          []pdfTextLayerPage `json:"pages"`
}

type pdfTextLayerPage struct {
	Index  int                `json:"index"`
	Width  int                `json:"width"`
	Height int                `json:"height"`
	Lines  []pdfTextLayerLine `json:"lines"`
}

// A line carries its box, its text with single spaces between words, the left and right edge of each
// word in order, and the index of the paragraph it belongs to on its page.
type pdfTextLayerLine struct {
	Box   [4]int `json:"box"`
	Text  string `json:"text"`
	Words []int  `json:"words"`
	Block int    `json:"block"`
}

func pdfUnits(points float64) int { return int(math.Round(points * pdfUnitsPerPoint)) }

func (e pdfExtract) summary(sha string) pdfDocumentSummary {
	sizes := make([][2]int, len(e.Pages))
	textPages := 0
	for i, page := range e.Pages {
		sizes[i] = [2]int{pdfUnits(page.Width), pdfUnits(page.Height)}
		if page.wordCount() > 0 {
			textPages++
		}
	}
	outline := e.Outline
	if outline == nil {
		outline = []pdfOutlineItem{}
	}
	hasText := e.hasText()
	return pdfDocumentSummary{
		Version: pdfDocumentVersion, DocumentSHA256: sha, PageCount: len(e.Pages), UnitsPerPoint: pdfUnitsPerPoint,
		PageSizes: sizes, Outline: outline,
		Text: pdfTextSummary{Available: hasText, Words: e.wordCount(), Pages: textPages, Edition: e.reflowable()},
	}
}

func (e pdfExtract) textLayer(sha string) pdfTextLayer {
	layer := pdfTextLayer{Version: pdfDocumentVersion, DocumentSHA256: sha, PageCount: len(e.Pages), UnitsPerPoint: pdfUnitsPerPoint}
	layer.Pages = make([]pdfTextLayerPage, len(e.Pages))
	for i, page := range e.Pages {
		out := pdfTextLayerPage{Index: i, Width: pdfUnits(page.Width), Height: pdfUnits(page.Height), Lines: []pdfTextLayerLine{}}
		paragraph := 0
		for _, block := range page.Blocks {
			// "block" numbers paragraphs, split the same way the text edition splits them, so a reader
			// that picks the block under a finger gets one paragraph.
			for _, lines := range pdfParagraphLines(block) {
				for _, line := range lines {
					edges := make([]int, 0, len(line.Words)*2)
					for _, word := range line.Words {
						edges = append(edges, pdfUnits(word.X0), pdfUnits(word.X1))
					}
					out.Lines = append(out.Lines, pdfTextLayerLine{
						Box:  [4]int{pdfUnits(line.X0), pdfUnits(line.Y0), pdfUnits(line.X1), pdfUnits(line.Y1)},
						Text: line.text(), Words: edges, Block: paragraph,
					})
				}
				paragraph++
			}
		}
		layer.Pages[i] = out
	}
	return layer
}

// parsePDFBBoxLayout reads the XHTML that `pdftotext -bbox-layout` writes: pages of flows of blocks
// of lines of words, each with its box. Flow and block order is poppler's reading order.
func parsePDFBBoxLayout(reader io.Reader) ([]pdfPage, error) {
	decoder := xml.NewDecoder(reader)
	decoder.Strict = false
	decoder.Entity = xml.HTMLEntity
	var pages []pdfPage
	var page *pdfPage
	var block *pdfBlock
	var line *pdfLine
	var word *pdfWord
	var text strings.Builder
	number := func(element xml.StartElement, name string) float64 {
		for _, attribute := range element.Attr {
			if attribute.Name.Local == name {
				value, err := strconv.ParseFloat(attribute.Value, 64)
				if err == nil && !math.IsNaN(value) && !math.IsInf(value, 0) {
					return value
				}
			}
		}
		return 0
	}
	for {
		token, err := decoder.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, fmt.Errorf("read PDF text: %w", err)
		}
		switch element := token.(type) {
		case xml.StartElement:
			switch element.Name.Local {
			case "page":
				if len(pages) >= maxPDFPages {
					return nil, fmt.Errorf("PDF has too many pages")
				}
				pages = append(pages, pdfPage{Width: number(element, "width"), Height: number(element, "height")})
				page = &pages[len(pages)-1]
			case "block":
				if page != nil {
					page.Blocks = append(page.Blocks, pdfBlock{X0: number(element, "xMin"), Y0: number(element, "yMin"), X1: number(element, "xMax"), Y1: number(element, "yMax")})
					block = &page.Blocks[len(page.Blocks)-1]
				}
			case "line":
				if block != nil {
					block.Lines = append(block.Lines, pdfLine{X0: number(element, "xMin"), Y0: number(element, "yMin"), X1: number(element, "xMax"), Y1: number(element, "yMax")})
					line = &block.Lines[len(block.Lines)-1]
				}
			case "word":
				if line != nil {
					line.Words = append(line.Words, pdfWord{X0: number(element, "xMin"), Y0: number(element, "yMin"), X1: number(element, "xMax"), Y1: number(element, "yMax")})
					word = &line.Words[len(line.Words)-1]
					text.Reset()
				}
			}
		case xml.CharData:
			if word != nil {
				text.Write(element)
			}
		case xml.EndElement:
			switch element.Name.Local {
			case "word":
				if word != nil && line != nil {
					word.Text = cleanPDFText(text.String())
					if word.Text == "" {
						line.Words = line.Words[:len(line.Words)-1]
					}
				}
				word = nil
			case "line":
				if line != nil && block != nil && len(line.Words) == 0 {
					block.Lines = block.Lines[:len(block.Lines)-1]
				}
				line = nil
			case "block":
				if block != nil && page != nil && len(block.Lines) == 0 {
					page.Blocks = page.Blocks[:len(page.Blocks)-1]
				}
				block = nil
			case "page":
				page = nil
			}
		}
	}
	for i := range pages {
		if pages[i].Width <= 0 || pages[i].Height <= 0 {
			return nil, fmt.Errorf("PDF page %d has no size", i+1)
		}
	}
	return pages, nil
}

// sanitizePDFToolXML blanks the control characters XML forbids, which pdftotext copies through from
// PDFs with broken character maps.
func sanitizePDFToolXML(data []byte) []byte {
	for index, value := range data {
		if value < 0x20 && value != '\n' && value != '\r' && value != '\t' {
			data[index] = ' '
		}
	}
	return data
}

// cleanPDFText drops control characters and the replacement character, which some PDFs emit for
// glyphs without a Unicode mapping, and collapses whitespace.
func cleanPDFText(value string) string {
	var out strings.Builder
	for _, r := range value {
		switch {
		case r == 0xFFFD || r == 0xFEFF: // replacement character and byte order mark
			continue
		case r < 0x20 || r == 0x7f:
			out.WriteByte(' ')
		default:
			out.WriteRune(r)
		}
	}
	return strings.Join(strings.Fields(out.String()), " ")
}

var pdfOutlineItemPattern = regexp.MustCompile(`^<item page="(\d+)">(.*)</item>$`)

// parsePDFOutline reads the nested <outline> list at the end of `pdftohtml -xml` output. Only that
// part is parsed, line by line, because the page text before it is not always well-formed XML.
func parsePDFOutline(output []byte, pageCount int) []pdfOutlineItem {
	start := bytes.LastIndex(output, []byte("</page>"))
	if start < 0 {
		start = 0
	}
	var items []pdfOutlineItem
	level := -1
	for _, raw := range strings.Split(string(output[start:]), "\n") {
		line := strings.TrimSpace(raw)
		switch {
		case line == "<outline>":
			level++
		case line == "</outline>":
			if level >= 0 {
				level--
			}
		case level >= 0:
			match := pdfOutlineItemPattern.FindStringSubmatch(line)
			if match == nil {
				continue
			}
			page, err := strconv.Atoi(match[1])
			title := cleanPDFText(html.UnescapeString(match[2]))
			if err != nil || page < 1 || page > pageCount || title == "" {
				continue
			}
			if len(items) >= 5000 {
				return items
			}
			if len([]rune(title)) > 300 {
				title = string([]rune(title)[:300])
			}
			items = append(items, pdfOutlineItem{Title: title, Page: page - 1, Level: min(level, 8)})
		}
	}
	return items
}

// pdfDocuments runs extraction once per PDF at a time and caches the results on disk.
type pdfDocuments struct {
	mu       sync.Mutex
	inflight map[string]*sync.Mutex
	slots    chan struct{}
}

func (d *pdfDocuments) lock(sha string) func() {
	d.mu.Lock()
	if d.inflight == nil {
		d.inflight = map[string]*sync.Mutex{}
		d.slots = make(chan struct{}, 2)
	}
	entry := d.inflight[sha]
	if entry == nil {
		entry = &sync.Mutex{}
		d.inflight[sha] = entry
	}
	slots := d.slots
	d.mu.Unlock()
	entry.Lock()
	slots <- struct{}{}
	return func() { <-slots; entry.Unlock() }
}

func (a *App) pdfDocumentRoot() string {
	return filepath.Join(filepath.Dir(a.configSnapshot().Database), "pdf-documents")
}

func (a *App) pdfTools() pdfTools { return findPDFTools(a.configSnapshot().PopplerDir) }

func isPDFItem(item Item) bool {
	if item.Type != "book" && item.Type != "comic" {
		return false
	}
	return strings.EqualFold(filepath.Ext(item.Path), ".pdf") || strings.EqualFold(item.MediaType, "application/pdf")
}

func (a *App) pdfCachePath(item Item, name string) string {
	return filepath.Join(a.pdfDocumentRoot(), strings.ToLower(item.SHA256), name)
}

// pdfExtractFor returns the extracted structure of a PDF, from the cache when the file is unchanged.
func (a *App) pdfExtractFor(ctx context.Context, item Item) (pdfExtract, error) {
	if !isPDFItem(item) || !syncHash.MatchString(item.SHA256) {
		return pdfExtract{}, os.ErrNotExist
	}
	cachePath := a.pdfCachePath(item, fmt.Sprintf("extract-v%d.json", pdfExtractCacheFormat))
	if extract, err := readPDFExtract(cachePath); err == nil {
		return extract, nil
	}
	tools := a.pdfTools()
	if !tools.available() {
		return pdfExtract{}, errPDFToolsMissing
	}
	unlock := a.pdfDocs.lock(strings.ToLower(item.SHA256))
	defer unlock()
	if extract, err := readPDFExtract(cachePath); err == nil {
		return extract, nil
	}
	info, err := os.Stat(item.Path)
	if err != nil {
		return pdfExtract{}, err
	}
	if info.Size() > maxPDFSourceBytes {
		return pdfExtract{}, fmt.Errorf("PDF is too large to analyse")
	}
	extract, err := extractPDF(ctx, tools, item.Path)
	if err != nil {
		return pdfExtract{}, err
	}
	data, err := json.Marshal(extract)
	if err != nil {
		return pdfExtract{}, err
	}
	if err = writeFileAtomically(cachePath, data); err != nil {
		return pdfExtract{}, err
	}
	return extract, nil
}

func readPDFExtract(path string) (pdfExtract, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return pdfExtract{}, err
	}
	var extract pdfExtract
	if err = json.Unmarshal(data, &extract); err != nil || len(extract.Pages) == 0 {
		return pdfExtract{}, fmt.Errorf("unreadable PDF cache")
	}
	return extract, nil
}

func writeFileAtomically(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	temp, err := os.CreateTemp(filepath.Dir(path), ".tmp-*")
	if err != nil {
		return err
	}
	defer os.Remove(temp.Name())
	if _, err = temp.Write(data); err != nil {
		temp.Close()
		return err
	}
	if err = temp.Close(); err != nil {
		return err
	}
	return os.Rename(temp.Name(), path)
}

// extractPDF runs pdftotext for the words and, when available, pdftohtml for the outline. Both get
// the PDF path as a plain argument, never through a shell, and a time limit.
func extractPDF(parent context.Context, tools pdfTools, path string) (pdfExtract, error) {
	ctx, cancel := context.WithTimeout(parent, pdfTextTimeout)
	defer cancel()
	work, err := os.MkdirTemp("", "cloudshelf-pdf-*")
	if err != nil {
		return pdfExtract{}, err
	}
	defer os.RemoveAll(work)
	layout := filepath.Join(work, "layout.xhtml")
	if output, runErr := runPDFTool(ctx, work, tools.Text, "-bbox-layout", "-cropbox", "-enc", "UTF-8", path, layout); runErr != nil {
		return pdfExtract{}, fmt.Errorf("pdftotext: %w: %s", runErr, strings.TrimSpace(string(output)))
	}
	data, err := os.ReadFile(layout)
	if err != nil {
		return pdfExtract{}, err
	}
	pages, err := parsePDFBBoxLayout(bytes.NewReader(sanitizePDFToolXML(data)))
	if err != nil {
		return pdfExtract{}, err
	}
	if len(pages) == 0 {
		return pdfExtract{}, fmt.Errorf("PDF has no pages")
	}
	extract := pdfExtract{Pages: pages}
	if tools.HTML != "" {
		// The outline is a bonus: a PDF that pdftohtml cannot read still gets its text.
		if output, runErr := runPDFTool(ctx, work, tools.HTML, "-xml", "-i", "-stdout", "-enc", "UTF-8", path); runErr == nil {
			extract.Outline = parsePDFOutline(output, len(pages))
		}
	}
	if tools.Images != "" {
		if listing, runErr := runPDFTool(ctx, work, tools.Images, "-list", path); runErr == nil {
			extract.PageImages = pdfPageImageCounts(listing, len(pages))
		}
	}
	return extract, nil
}

// pdfPageImageCounts reads `pdfimages -list` and counts the pictures on each page. Masks do not count.
func pdfPageImageCounts(listing []byte, pageCount int) []int {
	counts := make([]int, pageCount)
	for _, line := range strings.Split(string(listing), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 3 || fields[2] != "image" {
			continue
		}
		if page, err := strconv.Atoi(fields[0]); err == nil && page >= 1 && page <= pageCount {
			counts[page-1]++
		}
	}
	return counts
}

func runPDFTool(ctx context.Context, dir, tool string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, tool, args...)
	cmd.Dir = dir
	cmd.Stdin = nil
	var stdout bytes.Buffer
	var stderr bytes.Buffer
	cmd.Stdout = &limitedBuffer{buffer: &stdout, limit: 256 << 20}
	cmd.Stderr = &limitedBuffer{buffer: &stderr, limit: 64 << 10}
	if err := cmd.Run(); err != nil {
		return stderr.Bytes(), err
	}
	return stdout.Bytes(), nil
}

// limitedBuffer keeps the first limit bytes and discards the rest, so a runaway tool cannot fill memory.
type limitedBuffer struct {
	buffer *bytes.Buffer
	limit  int
}

func (b *limitedBuffer) Write(data []byte) (int, error) {
	if room := b.limit - b.buffer.Len(); room > 0 {
		b.buffer.Write(data[:min(room, len(data))])
	}
	return len(data), nil
}

// pdfDocumentRoutes serves /api/v1/items/{id}/document, /document/text and /document/text-edition.
func (a *App) pdfDocumentRoutes(w http.ResponseWriter, r *http.Request, item Item, parts []string) bool {
	if len(parts) < 2 || parts[1] != "document" || len(parts) > 3 {
		return false
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return true
	}
	if !isPDFItem(item) {
		http.NotFound(w, r)
		return true
	}
	resource := ""
	if len(parts) == 3 {
		resource = parts[2]
	}
	if resource != "" && resource != "text" && resource != "text-edition" {
		http.NotFound(w, r)
		return true
	}
	sha := strings.ToLower(item.SHA256)
	// The summary's tag also changes when the cached analysis gains fields, so clients refetch it.
	etag := fmt.Sprintf(`"pdf-document-%s-v%d.%d"`, sha[:24], pdfDocumentVersion, pdfExtractCacheFormat)
	switch resource {
	case "text":
		etag = fmt.Sprintf(`"pdf-text-%s-v%d"`, sha[:24], pdfDocumentVersion)
	case "text-edition":
		etag = fmt.Sprintf(`"pdf-text-edition-%s-v%d"`, sha[:24], pdfEditionVersion)
	}
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return true
	}
	fail := func(err error) {
		status := http.StatusInternalServerError
		switch {
		case errors.Is(err, errPDFToolsMissing):
			status = http.StatusServiceUnavailable
		case errors.Is(err, os.ErrNotExist), errors.Is(err, errPDFHasNoText), errors.Is(err, errPDFNotReflowable):
			status = http.StatusNotFound
		}
		writeJSON(w, status, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
	}
	if resource == "text-edition" {
		path, err := a.pdfTextEdition(r.Context(), item)
		if err != nil {
			fail(err)
			return true
		}
		w.Header().Set("ETag", etag)
		w.Header().Set("Content-Type", "application/epub+zip")
		http.ServeFile(w, r, path)
		return true
	}
	extract, err := a.pdfExtractFor(r.Context(), item)
	if err != nil {
		fail(err)
		return true
	}
	w.Header().Set("ETag", etag)
	if resource == "text" {
		if !extract.hasText() {
			fail(errPDFHasNoText)
			return true
		}
		writeCompressedJSON(w, r, envelope{"cloudshelf/v1", extract.textLayer(sha)})
		return true
	}
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", extract.summary(sha)})
	return true
}

// writeCompressedJSON gzips a large JSON answer for clients that accept it. A book's text layer is a
// few megabytes of JSON and about a fifth of that compressed.
func writeCompressedJSON(w http.ResponseWriter, r *http.Request, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Add("Vary", "Accept-Encoding")
	if !strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
		w.WriteHeader(http.StatusOK)
		_ = json.NewEncoder(w).Encode(value)
		return
	}
	w.Header().Set("Content-Encoding", "gzip")
	w.WriteHeader(http.StatusOK)
	compressor := gzip.NewWriter(w)
	_ = json.NewEncoder(compressor).Encode(value)
	_ = compressor.Close()
}
