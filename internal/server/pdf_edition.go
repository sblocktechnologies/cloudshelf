package server

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash/crc32"
	"html"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
)

// The text edition is a reflowable EPUB rebuilt from a PDF's text layer, so the EPUB reader's
// typography, themes, rapid reader and highlights work on PDFs. It keeps reading order and
// paragraphs, drops running headers and page numbers, joins hyphenated line ends and paragraphs
// split across pages, and marks every PDF page so readers can move between the two views.
//
// Changing how the text is rebuilt changes the EPUB's chapters and word ordinals. Bump
// pdfEditionVersion when that happens so clients fetch the new file.
const (
	pdfEditionVersion       = 1
	pdfEditionTimeout       = 10 * time.Minute
	pdfEditionMaxChapter    = 40 // pages per chapter file before it is split
	pdfEditionChunkPages    = 20 // pages per chapter when the PDF has no outline
	pdfEditionMaxFigures    = 160
	pdfEditionFigureEdge    = 1200.0 // pixels across a full page width
	pdfEditionFigureShare   = 0.15   // a picture this much of the page is a figure
	pdfEditionBackdropShare = 0.85   // a picture this much of a text page is a backdrop or a scan
	pdfFigureTextWords      = 40     // a page with fewer words is not a text page
)

var (
	errPDFHasNoText     = errors.New("this PDF has no text layer")
	errPDFNotReflowable = errors.New("this PDF's layout does not reflow")
)

// pdfEditionPageMap is stored inside the EPUB as OEBPS/cloudshelf-pages.json. For each chapter it
// lists the PDF pages it holds and how far into the chapter's text each page starts (0 to 1), which
// lets a reader turn a chapter position into a PDF page and back without parsing the chapter.
type pdfEditionPageMap struct {
	Version        int                     `json:"version"`
	DocumentSHA256 string                  `json:"documentSha256"`
	PageCount      int                     `json:"pageCount"`
	Chapters       []pdfEditionChapterPage `json:"chapters"`
}

type pdfEditionChapterPage struct {
	Href      string    `json:"href"`
	FirstPage int       `json:"firstPage"`
	LastPage  int       `json:"lastPage"`
	Starts    []float64 `json:"starts"` // one per page from firstPage to lastPage
}

type pdfEditionMeta struct {
	SHA256   string
	Title    string
	Author   string
	Language string
}

// A paragraph of rebuilt text. HTML holds escaped inline markup; Chars counts its visible characters.
type pdfParagraph struct {
	Kind  string // "p", "h1", "h2", "h3", "note" or "figure"
	HTML  string
	Chars int
	Page  int
	// OpenEnded is true when the text stops mid-sentence, so the next page may continue it.
	OpenEnded bool
	// Continues is true when the paragraph starts mid-sentence.
	Continues bool
	// EndsFull is true when the last line runs to the right margin, as a line cut by the page does.
	EndsFull bool
	// StartsFlush is true when the first line has no paragraph indent.
	StartsFlush bool
}

// pdfTextEdition returns the path of the cached text edition for a PDF, building it when missing.
func (a *App) pdfTextEdition(ctx context.Context, item Item) (string, error) {
	path := a.pdfCachePath(item, fmt.Sprintf("text-edition-v%d.epub", pdfEditionVersion))
	if info, err := os.Stat(path); err == nil && info.Size() > 0 {
		return path, nil
	}
	extract, err := a.pdfExtractFor(ctx, item)
	if err != nil {
		return "", err
	}
	if !extract.hasText() {
		return "", errPDFHasNoText
	}
	if !extract.reflowable() {
		return "", errPDFNotReflowable
	}
	unlock := a.pdfDocs.lock("edition-" + strings.ToLower(item.SHA256))
	defer unlock()
	if info, statErr := os.Stat(path); statErr == nil && info.Size() > 0 {
		return path, nil
	}
	buildCtx, cancel := context.WithTimeout(ctx, pdfEditionTimeout)
	defer cancel()
	analysis, figures := preparePDFFigures(buildCtx, a.pdfTools(), item.Path, extract)
	meta := pdfEditionMeta{SHA256: strings.ToLower(item.SHA256), Title: item.Title}
	if item.Media.Book != nil {
		meta.Author = item.Media.Book.Author
		meta.Language = item.Media.Book.Language
	}
	data, err := buildPDFTextEdition(extract, meta, analysis, figures)
	if err != nil {
		return "", err
	}
	if err = writeFileAtomically(path, data); err != nil {
		return "", err
	}
	return path, nil
}

// pdfFigureBand is a horizontal strip of a page that holds a picture or a chart instead of running
// text. It is embedded in the text edition as an image and the label fragments inside it are dropped.
type pdfFigureBand struct {
	Page   int
	Y0, Y1 float64 // in PDF points from the top of the page
}

func (b pdfFigureBand) name() string {
	return fmt.Sprintf("p%05d-%05d", b.Page+1, int(b.Y0*10+0.5))
}

type pdfBlockRole int

const (
	pdfRoleFurniture pdfBlockRole = iota // running header, footer or page number: dropped
	pdfRoleBody                          // running text
	pdfRoleHeading                       // a heading, by outline or by size
	pdfRoleSmall                         // smaller text: footnotes, captions, tables
	pdfRoleFragment                      // a short loose label, as in a chart or on a title page
	pdfRoleDropCap                       // an oversized first letter, joined to the paragraph after it
)

type pdfAnalyzedBlock struct {
	role    pdfBlockRole
	heading string // "h1" to "h3" for headings
	anchor  bool   // running text or an outline heading: figure bands lie between anchors
	band    int    // index into the page's bands, or -1
}

type pdfPageAnalysis struct {
	blocks []pdfAnalyzedBlock
	bands  []pdfFigureBand
}

// analyzePDFPages classifies every block and, when figures is true, finds the figure bands.
// rasterShare gives, per page, how much of it the largest embedded picture covers.
func analyzePDFPages(extract pdfExtract, rasterShare map[int]float64, figures bool) []pdfPageAnalysis {
	bodySize := pdfBodyLineHeight(extract.Pages)
	furniture := pdfPageFurniture(extract.Pages)
	headings := pdfOutlineHeadings(extract)
	analysis := make([]pdfPageAnalysis, len(extract.Pages))
	for index, page := range extract.Pages {
		blocks := make([]pdfAnalyzedBlock, len(page.Blocks))
		for blockIndex, block := range page.Blocks {
			current := pdfAnalyzedBlock{band: -1}
			words := 0
			for _, line := range block.Lines {
				words += len(line.Words)
			}
			text := pdfBlockText(block)
			height := pdfBlockLineHeight(block)
			level, outlined := headings[pdfHeadingKey{index, pdfNormalizeTitle(text)}]
			switch {
			case furniture[pdfFurnitureKey(page, block)] || pdfIsPageNumber(page, block):
				current.role = pdfRoleFurniture
			case outlined && words <= 30:
				current.role, current.heading, current.anchor = pdfRoleHeading, fmt.Sprintf("h%d", min(level+1, 3)), true
			case words == 1 && len([]rune(text)) <= 2 && height >= bodySize*1.5 && unicode.IsUpper([]rune(text)[len([]rune(text))-1]):
				current.role = pdfRoleDropCap
			case pdfIsRotated(block):
				current.role = pdfRoleFragment
			case len(block.Lines) == 1 && words <= 5 && (height <= bodySize*0.9 || !pdfEndsSentence(text)):
				current.role = pdfRoleFragment
				if height >= bodySize*1.25 {
					// Kept as a heading unless it turns out to sit inside a figure.
					current.heading = "h2"
					if height >= bodySize*1.7 {
						current.heading = "h1"
					}
				}
			case words <= 30 && height >= bodySize*1.25:
				current.role, current.heading = pdfRoleHeading, "h2"
				if height >= bodySize*1.7 {
					current.heading = "h1"
				}
			case height <= bodySize*0.9:
				current.role = pdfRoleSmall
			default:
				current.role, current.anchor = pdfRoleBody, true
			}
			blocks[blockIndex] = current
		}
		analysis[index] = pdfPageAnalysis{blocks: blocks}
		if figures {
			analysis[index].bands = pdfFindFigureBands(index, page, blocks, rasterShare[index])
		}
	}
	return analysis
}

// pdfIsRotated spots text set sideways, such as a chart's axis title: tall, narrow word boxes.
func pdfIsRotated(block pdfBlock) bool {
	rotated, total := 0, 0
	for _, line := range block.Lines {
		for _, word := range line.Words {
			if len([]rune(word.Text)) < 3 {
				continue
			}
			total++
			if word.Y1-word.Y0 > (word.X1-word.X0)*1.8 {
				rotated++
			}
		}
	}
	return total > 0 && rotated*2 > total
}

// pdfFindFigureBands looks at the strips of a page between its running text. A strip is a figure
// when it holds a cluster of loose labels (a chart drawn with vector graphics) or, on a page with a
// large embedded picture, when it is the tallest strip. Blocks inside a figure get its band index.
func pdfFindFigureBands(pageIndex int, page pdfPage, blocks []pdfAnalyzedBlock, rasterShare float64) []pdfFigureBand {
	type span struct{ y0, y1 float64 }
	var anchors []span
	// Running text bounds a figure, and so do running headers and footers, which stay out of it. Each
	// is padded a little so a crop never shaves the line next to it.
	for index, block := range page.Blocks {
		if blocks[index].anchor || blocks[index].role == pdfRoleFurniture {
			anchors = append(anchors, span{block.Y0 - 2, block.Y1 + 2})
		}
	}
	sort.Slice(anchors, func(i, j int) bool { return anchors[i].y0 < anchors[j].y0 })
	top, bottom := page.Height*0.04, page.Height*0.96
	var gaps []span
	cursor := top
	for _, anchor := range anchors {
		if anchor.y0 > cursor {
			gaps = append(gaps, span{cursor, anchor.y0})
		}
		cursor = max(cursor, anchor.y1)
	}
	if cursor < bottom {
		gaps = append(gaps, span{cursor, bottom})
	}
	tallest := -1
	for index, gap := range gaps {
		if gap.y1-gap.y0 >= page.Height*0.15 && (tallest < 0 || gap.y1-gap.y0 > gaps[tallest].y1-gaps[tallest].y0) {
			tallest = index
		}
	}
	var bands []pdfFigureBand
	for gapIndex, gap := range gaps {
		var inside, fragments []int
		for index, block := range page.Blocks {
			if blocks[index].anchor || blocks[index].role == pdfRoleFurniture {
				continue
			}
			if middle := (block.Y0 + block.Y1) / 2; middle >= gap.y0 && middle <= gap.y1 {
				inside = append(inside, index)
				if blocks[index].role == pdfRoleFragment {
					fragments = append(fragments, index)
				}
			}
		}
		chart := len(fragments) >= 5 && pdfLooksLikeChart(page, fragments)
		picture := rasterShare >= pdfEditionFigureShare && gapIndex == tallest
		if !chart && !picture {
			continue
		}
		band := pdfFigureBand{Page: pageIndex, Y0: gap.y0, Y1: gap.y1}
		if chart && !picture && len(inside) > 0 {
			// Trim a chart's strip to its labels plus some room for the axes and legend.
			first, last := page.Blocks[inside[0]].Y0, page.Blocks[inside[0]].Y1
			for _, index := range inside {
				first, last = min(first, page.Blocks[index].Y0), max(last, page.Blocks[index].Y1)
			}
			room := page.Height * 0.03
			band.Y0, band.Y1 = max(gap.y0, first-room), min(gap.y1, last+room)
		}
		if band.Y1-band.Y0 < page.Height*0.05 {
			continue
		}
		for _, index := range inside {
			blocks[index].band = len(bands)
		}
		bands = append(bands, band)
	}
	return bands
}

// pdfLooksLikeChart tells a chart or table from a list of short lines such as a contents page: a
// chart has labels side by side on one row (axis ticks, table cells) or text set sideways.
func pdfLooksLikeChart(page pdfPage, fragments []int) bool {
	for _, index := range fragments {
		block := page.Blocks[index]
		if pdfIsRotated(block) {
			return true
		}
		sameRow := 0
		for _, other := range fragments {
			candidate := page.Blocks[other]
			overlap := min(block.Y1, candidate.Y1) - max(block.Y0, candidate.Y0)
			if overlap > (block.Y1-block.Y0)*0.5 {
				sameRow++
			}
		}
		if sameRow >= 3 {
			return true
		}
	}
	return false
}

// pdfRasterShares reads `pdfimages -list` and returns, per page, the share of the page its largest
// picture covers. scanned is true when most text pages sit on a full-page picture: a scan with OCR
// text behind it, where pictures of the page would only repeat the text.
func pdfRasterShares(listing []byte, extract pdfExtract) (share map[int]float64, scanned bool) {
	share = map[int]float64{}
	for _, line := range strings.Split(string(listing), "\n") {
		fields := strings.Fields(line)
		// page num type width height color comp bpc enc interp object ID x-ppi y-ppi size ratio
		if len(fields) < 14 || fields[2] != "image" {
			continue
		}
		page, pageErr := strconv.Atoi(fields[0])
		width, widthErr := strconv.ParseFloat(fields[3], 64)
		height, heightErr := strconv.ParseFloat(fields[4], 64)
		xppi, xErr := strconv.ParseFloat(fields[12], 64)
		yppi, yErr := strconv.ParseFloat(fields[13], 64)
		if pageErr != nil || widthErr != nil || heightErr != nil || xErr != nil || yErr != nil || page < 1 || page > len(extract.Pages) || xppi <= 0 || yppi <= 0 {
			continue
		}
		size := extract.Pages[page-1]
		area := (width / xppi * 72) * (height / yppi * 72) / (size.Width * size.Height)
		if area > share[page-1] {
			share[page-1] = area
		}
	}
	textPages, backedTextPages := 0, 0
	for index, page := range extract.Pages {
		if page.wordCount() < pdfFigureTextWords {
			continue
		}
		textPages++
		if share[index] >= pdfEditionBackdropShare {
			backedTextPages++
			// Text over a full-page picture is a backdrop or a scan, not a figure.
			delete(share, index)
		}
	}
	return share, textPages > 0 && backedTextPages*2 > textPages
}

// renderPDFFigures renders each figure band to a JPEG with pdftoppm, at most pdfEditionMaxFigures of
// them. Bands that could not be rendered are left out, and their text stays in the edition.
func renderPDFFigures(ctx context.Context, tools pdfTools, path string, extract pdfExtract, analysis []pdfPageAnalysis) map[string][]byte {
	figures := map[string][]byte{}
	if tools.Render == "" {
		return figures
	}
	work, err := os.MkdirTemp("", "cloudshelf-pdf-figures-*")
	if err != nil {
		return figures
	}
	defer os.RemoveAll(work)
	for _, page := range analysis {
		for _, band := range page.bands {
			if len(figures) >= pdfEditionMaxFigures || ctx.Err() != nil {
				return figures
			}
			size := extract.Pages[band.Page]
			dpi := min(max(pdfEditionFigureEdge*72/size.Width, 20), 200)
			scale := dpi / 72
			number := strconv.Itoa(band.Page + 1)
			prefix := filepath.Join(work, band.name())
			args := []string{"-jpeg", "-jpegopt", "quality=76", "-r", strconv.FormatFloat(dpi, 'f', 2, 64), "-cropbox",
				"-f", number, "-l", number, "-singlefile",
				"-x", "0", "-y", strconv.Itoa(int(band.Y0 * scale)),
				"-W", strconv.Itoa(int(size.Width*scale + 0.5)), "-H", strconv.Itoa(max(int((band.Y1-band.Y0)*scale+0.5), 1)),
				path, prefix}
			if _, err = runPDFTool(ctx, work, tools.Render, args...); err != nil {
				continue
			}
			if data, readErr := os.ReadFile(prefix + ".jpg"); readErr == nil && len(data) > 0 && len(data) < 4<<20 {
				figures[band.name()] = data
			}
		}
	}
	return figures
}

// preparePDFFigures analyses the pages and renders their figure bands. Without the picture and
// render tools the analysis still runs and the edition is text only.
func preparePDFFigures(ctx context.Context, tools pdfTools, path string, extract pdfExtract) ([]pdfPageAnalysis, map[string][]byte) {
	if tools.Images == "" || tools.Render == "" {
		return analyzePDFPages(extract, nil, false), map[string][]byte{}
	}
	listing, err := runPDFTool(ctx, os.TempDir(), tools.Images, "-list", path)
	if err != nil {
		return analyzePDFPages(extract, nil, false), map[string][]byte{}
	}
	shares, scanned := pdfRasterShares(listing, extract)
	analysis := analyzePDFPages(extract, shares, !scanned)
	return analysis, renderPDFFigures(ctx, tools, path, extract, analysis)
}

// buildPDFTextEdition writes the EPUB. The output depends only on its arguments, so the same PDF
// and version always give the same bytes.
func buildPDFTextEdition(extract pdfExtract, meta pdfEditionMeta, analysis []pdfPageAnalysis, figures map[string][]byte) ([]byte, error) {
	if !extract.hasText() {
		return nil, errPDFHasNoText
	}
	if analysis == nil {
		analysis = analyzePDFPages(extract, nil, false)
	}
	pages := rebuildPDFParagraphs(extract, analysis, figures)
	chapters := planPDFChapters(extract, meta.Title)
	language := strings.TrimSpace(meta.Language)
	if language == "" {
		language = "en"
	}
	title := strings.TrimSpace(meta.Title)
	if title == "" {
		title = "Untitled"
	}

	pageMap := pdfEditionPageMap{Version: pdfEditionVersion, DocumentSHA256: meta.SHA256, PageCount: len(extract.Pages)}
	type chapterFile struct {
		href, title string
		body        []byte
	}
	files := make([]chapterFile, 0, len(chapters))
	for index, chapter := range chapters {
		href := fmt.Sprintf("text/c%04d.xhtml", index+1)
		var out strings.Builder
		starts := make([]float64, 0, chapter.last-chapter.first+1)
		offsets := make([]int, 0, chapter.last-chapter.first+1)
		chars := 0
		// The last body paragraph is held back until the next one arrives, because the next page may
		// continue it. Footnotes wait behind it so they follow the whole paragraph.
		var carried *pdfParagraph
		var heldNotes []pdfParagraph
		flush := func() {
			if carried != nil {
				writePDFParagraph(&out, *carried)
				carried = nil
			}
			for _, note := range heldNotes {
				writePDFParagraph(&out, note)
			}
			heldNotes = nil
		}
		for page := chapter.first; page <= chapter.last; page++ {
			offsets = append(offsets, chars)
			// Every page takes up a little of the chapter even with no text, so each page has its own
			// start and a reader that opens at a page's start is on that page, not the next one.
			chars++
			marker := fmt.Sprintf(`<span class="cs-pdf-page" id="page-%d" data-page="%d"></span>`, page+1, page+1)
			placed := false
			body := pages[page].body
			// A paragraph cut by the page turn continues in the first running paragraph of this page,
			// even when a figure or caption sits above it. The continuation moves up to close it.
			if carried != nil && carried.Kind == "p" && carried.OpenEnded {
				for i, paragraph := range body {
					if paragraph.Kind == "p" {
						// It continues when it starts in lower case, or when the sentence was cut at a full
						// line and picks up without a paragraph indent (as before a name or "I").
						if paragraph.Continues || carried.EndsFull && paragraph.StartsFlush {
							carried.HTML = joinPDFLines(carried.HTML, marker+paragraph.HTML)
							carried.Chars += paragraph.Chars
							carried.OpenEnded = paragraph.OpenEnded
							chars += paragraph.Chars
							placed = true
							body = append(append([]pdfParagraph{}, body[:i]...), body[i+1:]...)
						}
						break
					}
					if paragraph.Kind != "figure" && paragraph.Kind != "note" {
						break
					}
				}
			}
			for _, paragraph := range body {
				chars += paragraph.Chars
				flush()
				if !placed {
					if paragraph.Kind == "figure" {
						out.WriteString("<p class=\"cs-pdf-empty\">" + marker + "</p>\n")
					} else {
						paragraph.HTML = marker + paragraph.HTML
					}
					placed = true
				}
				held := paragraph
				carried = &held
			}
			if !placed {
				flush()
				out.WriteString("<p class=\"cs-pdf-empty\">" + marker + "</p>\n")
			}
			for _, note := range pages[page].notes {
				chars += note.Chars
				heldNotes = append(heldNotes, note)
			}
		}
		flush()
		for _, offset := range offsets {
			if chars == 0 {
				starts = append(starts, 0)
			} else {
				starts = append(starts, float64(int(float64(offset)/float64(chars)*1e6+0.5))/1e6)
			}
		}
		pageMap.Chapters = append(pageMap.Chapters, pdfEditionChapterPage{Href: href, FirstPage: chapter.first, LastPage: chapter.last, Starts: starts})
		files = append(files, chapterFile{href, chapter.title, []byte(pdfChapterDocument(chapter.title, language, out.String()))})
	}

	var out bytes.Buffer
	archive := zip.NewWriter(&out)
	fixed := time.Date(2000, 1, 1, 0, 0, 0, 0, time.UTC)
	add := func(name string, data []byte, store bool) error {
		header := &zip.FileHeader{Name: name, Method: zip.Deflate, Modified: fixed}
		if store {
			header.Method = zip.Store
			header.CRC32 = crc32.ChecksumIEEE(data)
			header.CompressedSize64 = uint64(len(data))
			header.UncompressedSize64 = uint64(len(data))
		}
		writer, err := archive.CreateHeader(header)
		if err != nil {
			return err
		}
		_, err = writer.Write(data)
		return err
	}
	if err := add("mimetype", []byte("application/epub+zip"), true); err != nil {
		return nil, err
	}
	container := `<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
`
	if err := add("META-INF/container.xml", []byte(container), false); err != nil {
		return nil, err
	}

	figureNames := make([]string, 0, len(figures))
	for name := range figures {
		figureNames = append(figureNames, name)
	}
	sort.Strings(figureNames)

	var manifest, spine strings.Builder
	manifest.WriteString(`    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>` + "\n")
	manifest.WriteString(`    <item id="style" href="style.css" media-type="text/css"/>` + "\n")
	manifest.WriteString(`    <item id="pages" href="cloudshelf-pages.json" media-type="application/json"/>` + "\n")
	for index, file := range files {
		fmt.Fprintf(&manifest, "    <item id=\"c%04d\" href=\"%s\" media-type=\"application/xhtml+xml\"/>\n", index+1, file.href)
		fmt.Fprintf(&spine, "    <itemref idref=\"c%04d\"/>\n", index+1)
	}
	for _, name := range figureNames {
		fmt.Fprintf(&manifest, "    <item id=\"f-%s\" href=\"figures/%s.jpg\" media-type=\"image/jpeg\"/>\n", name, name)
	}
	creator := ""
	if author := strings.TrimSpace(meta.Author); author != "" {
		creator = "    <dc:creator>" + html.EscapeString(author) + "</dc:creator>\n"
	}
	opf := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">urn:cloudshelf:pdf-text:%s:v%d</dc:identifier>
    <dc:title>%s</dc:title>
    <dc:language>%s</dc:language>
%s    <meta property="dcterms:modified">2000-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
%s  </manifest>
  <spine>
%s  </spine>
</package>
`, meta.SHA256, pdfEditionVersion, html.EscapeString(title), html.EscapeString(language), creator, manifest.String(), spine.String())
	if err := add("OEBPS/content.opf", []byte(opf), false); err != nil {
		return nil, err
	}

	var nav strings.Builder
	nav.WriteString(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="` + html.EscapeString(language) + `">
<head><meta charset="utf-8"/><title>Contents</title></head>
<body>
<nav epub:type="toc"><h1>Contents</h1>
<ol>
`)
	// Every chapter file is linked first by its own entry, then the outline entries inside it follow
	// with page anchors. Readers that name chapters by their first link get the chapter title.
	for index, file := range files {
		chapter := chapters[index]
		fmt.Fprintf(&nav, "<li><a href=\"%s\">%s</a>", file.href, html.EscapeString(file.title))
		var inside []pdfOutlineItem
		for _, item := range extract.Outline {
			if item.Page >= chapter.first && item.Page <= chapter.last && !(item.Page == chapter.first && item.Title == chapter.outlineTitle) {
				inside = append(inside, item)
			}
		}
		if len(inside) > 0 {
			nav.WriteString("\n<ol>\n")
			for _, item := range inside {
				fmt.Fprintf(&nav, "<li><a href=\"%s#page-%d\">%s</a></li>\n", file.href, item.Page+1, html.EscapeString(item.Title))
			}
			nav.WriteString("</ol>\n")
		}
		nav.WriteString("</li>\n")
	}
	nav.WriteString("</ol>\n</nav>\n</body>\n</html>\n")
	if err := add("OEBPS/nav.xhtml", []byte(nav.String()), false); err != nil {
		return nil, err
	}
	if err := add("OEBPS/style.css", []byte(pdfEditionCSS), false); err != nil {
		return nil, err
	}
	mapJSON, err := json.Marshal(pageMap)
	if err != nil {
		return nil, err
	}
	if err = add("OEBPS/cloudshelf-pages.json", mapJSON, false); err != nil {
		return nil, err
	}
	for _, file := range files {
		if err = add("OEBPS/"+file.href, file.body, false); err != nil {
			return nil, err
		}
	}
	for _, name := range figureNames {
		if err = add("OEBPS/figures/"+name+".jpg", figures[name], true); err != nil {
			return nil, err
		}
	}
	if err = archive.Close(); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}

const pdfEditionCSS = `h1, h2, h3 { line-height: 1.25; margin: 1.2em 0 .6em; text-align: left; }
h1 { font-size: 1.5em; }
h2 { font-size: 1.25em; }
h3 { font-size: 1.08em; }
p { margin: 0; text-indent: 1.4em; }
h1 + p, h2 + p, h3 + p, p.cs-pdf-first, p.cs-pdf-empty { text-indent: 0; }
p.cs-pdf-note { font-size: .86em; text-indent: 0; margin: .5em 0; opacity: .85; }
p.cs-pdf-empty { margin: 0; height: 0; }
figure.cs-pdf-figure { margin: 1em 0; text-align: center; }
figure.cs-pdf-figure img { max-width: 100%; max-height: 90vh; }
`

func pdfChapterDocument(title, language, body string) string {
	return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="` + html.EscapeString(language) + `">
<head><meta charset="utf-8"/><title>` + html.EscapeString(title) + `</title><link rel="stylesheet" type="text/css" href="../style.css"/></head>
<body>
` + body + `</body>
</html>
`
}

func writePDFParagraph(out *strings.Builder, paragraph pdfParagraph) {
	switch paragraph.Kind {
	case "h1", "h2", "h3":
		out.WriteString("<" + paragraph.Kind + ">" + paragraph.HTML + "</" + paragraph.Kind + ">\n")
	case "note":
		out.WriteString("<p class=\"cs-pdf-note\">" + paragraph.HTML + "</p>\n")
	case "figure":
		out.WriteString(paragraph.HTML + "\n")
	default:
		out.WriteString("<p>" + paragraph.HTML + "</p>\n")
	}
}

type pdfChapterPlan struct {
	first, last  int
	title        string
	outlineTitle string // the outline entry that starts the chapter, if any
}

// planPDFChapters splits the page range into chapter files: at the outline's top entries (and the
// second level when the top one is only a handful of parts), or every few pages without an outline.
func planPDFChapters(extract pdfExtract, documentTitle string) []pdfChapterPlan {
	pageCount := len(extract.Pages)
	var plans []pdfChapterPlan
	if len(extract.Outline) > 0 {
		depth := 0
		topPages := map[int]bool{}
		deeper := false
		for _, item := range extract.Outline {
			if item.Level == 0 {
				topPages[item.Page] = true
			} else {
				deeper = true
			}
		}
		if len(topPages) < 6 && deeper {
			depth = 1
		}
		startTitle := map[int]string{}
		var starts []int
		for _, item := range extract.Outline {
			if item.Level > depth {
				continue
			}
			if _, seen := startTitle[item.Page]; !seen {
				startTitle[item.Page] = item.Title
				starts = append(starts, item.Page)
			}
		}
		sort.Ints(starts)
		if len(starts) == 0 || starts[0] != 0 {
			title := strings.TrimSpace(documentTitle)
			if title == "" || len(starts) > 0 {
				title = "Front matter"
			}
			startTitle[0] = title
			starts = append([]int{0}, starts...)
		}
		for index, first := range starts {
			last := pageCount - 1
			if index+1 < len(starts) {
				last = starts[index+1] - 1
			}
			outlineTitle := startTitle[first]
			plans = append(plans, pdfChapterPlan{first: first, last: last, title: outlineTitle, outlineTitle: outlineTitle})
		}
	} else {
		for first := 0; first < pageCount; first += pdfEditionChunkPages {
			last := min(first+pdfEditionChunkPages, pageCount) - 1
			plans = append(plans, pdfChapterPlan{first: first, last: last, title: fmt.Sprintf("Pages %d–%d", first+1, last+1)})
		}
	}
	// Very long chapters are split so a reader never lays out hundreds of pages at once.
	var split []pdfChapterPlan
	for _, plan := range plans {
		length := plan.last - plan.first + 1
		if length <= pdfEditionMaxChapter {
			split = append(split, plan)
			continue
		}
		parts := (length + pdfEditionMaxChapter - 1) / pdfEditionMaxChapter
		size := (length + parts - 1) / parts
		for part := 0; part < parts; part++ {
			first := plan.first + part*size
			last := min(first+size-1, plan.last)
			if first > last {
				break
			}
			piece := pdfChapterPlan{first: first, last: last, title: plan.title}
			if part == 0 {
				piece.outlineTitle = plan.outlineTitle
			} else {
				piece.title = fmt.Sprintf("%s (part %d)", plan.title, part+1)
			}
			split = append(split, piece)
		}
	}
	return split
}

type pdfPageContent struct {
	body  []pdfParagraph
	notes []pdfParagraph
}

// rebuildPDFParagraphs turns each page's blocks into paragraphs, headings, notes and figures.
// figures holds the rendered bands by name; a band without a rendering keeps its text.
func rebuildPDFParagraphs(extract pdfExtract, analysis []pdfPageAnalysis, figures map[string][]byte) []pdfPageContent {
	bodySize := pdfBodyLineHeight(extract.Pages)
	pages := make([]pdfPageContent, len(extract.Pages))
	for index, page := range extract.Pages {
		var content pdfPageContent
		type built struct {
			paragraphs []pdfParagraph
			small      bool
			block      int
		}
		var blocks []built
		lastBody := -1
		placedBands := map[int]bool{}
		dropCap := ""
		for blockIndex, block := range page.Blocks {
			info := analysis[index].blocks[blockIndex]
			if info.role == pdfRoleFurniture {
				continue
			}
			if info.role == pdfRoleDropCap {
				dropCap = html.EscapeString(pdfBlockText(block))
				continue
			}
			if info.band >= 0 {
				band := analysis[index].bands[info.band]
				if _, rendered := figures[band.name()]; rendered {
					if !placedBands[info.band] {
						placedBands[info.band] = true
						blocks = append(blocks, built{[]pdfParagraph{pdfFigureParagraph(band)}, false, blockIndex})
						lastBody = len(blocks) - 1
					}
					continue
				}
			}
			if info.heading != "" {
				escaped, chars := pdfInlineHTML(block.Lines, false)
				blocks = append(blocks, built{[]pdfParagraph{{Kind: info.heading, HTML: escaped, Chars: chars, Page: index}}, false, blockIndex})
				lastBody = len(blocks) - 1
				continue
			}
			small := info.role == pdfRoleSmall || info.role == pdfRoleFragment && pdfBlockLineHeight(block) <= bodySize*0.9
			paragraphs := pdfSplitParagraphs(block, index)
			if dropCap != "" && len(paragraphs) > 0 {
				paragraphs[0].HTML = dropCap + paragraphs[0].HTML
				paragraphs[0].Chars += len([]rune(dropCap))
				paragraphs[0].Continues = false
				dropCap = ""
			}
			if small {
				for i := range paragraphs {
					paragraphs[i].Kind = "note"
				}
			} else {
				lastBody = len(blocks)
			}
			blocks = append(blocks, built{paragraphs, small, blockIndex})
		}
		// A picture with no text blocks inside it still needs a place: after the text of its page.
		for bandIndex, band := range analysis[index].bands {
			if _, rendered := figures[band.name()]; rendered && !placedBands[bandIndex] {
				blocks = append(blocks, built{[]pdfParagraph{pdfFigureParagraph(band)}, false, -1})
				lastBody = len(blocks) - 1
			}
		}
		for position, block := range blocks {
			// Small text after the last body block is the page's footnotes; small text elsewhere (a
			// caption, a table) stays where it is.
			if block.small && position > lastBody && lastBody >= 0 && block.block >= 0 && page.Blocks[block.block].Y0 > page.Height*0.5 {
				content.notes = append(content.notes, block.paragraphs...)
			} else {
				content.body = append(content.body, block.paragraphs...)
			}
		}
		content.notes = pdfJoinNoteMarks(content.notes)
		pages[index] = content
	}
	return pages
}

// pdfFigureChars is how much text a figure counts as when placing page starts: about what it
// displaces on a page.
const pdfFigureChars = 300

func pdfFigureParagraph(band pdfFigureBand) pdfParagraph {
	return pdfParagraph{Kind: "figure", Page: band.Page, Chars: pdfFigureChars, HTML: fmt.Sprintf(
		`<figure class="cs-pdf-figure"><img src="../figures/%s.jpg" alt="Figure from page %d"/></figure>`, band.name(), band.Page+1)}
}

// pdfJoinNoteMarks puts a footnote's number, which PDFs often set as its own block, in front of its text.
func pdfJoinNoteMarks(notes []pdfParagraph) []pdfParagraph {
	var joined []pdfParagraph
	for index := 0; index < len(notes); index++ {
		note := notes[index]
		if note.Chars <= 4 && !strings.Contains(note.HTML, "<") && index+1 < len(notes) && notes[index+1].Chars > 4 {
			next := notes[index+1]
			next.HTML = "<sup>" + note.HTML + "</sup> " + next.HTML
			next.Chars += note.Chars
			joined = append(joined, next)
			index++
			continue
		}
		joined = append(joined, note)
	}
	return joined
}

// pdfParagraphLines splits a block's lines into paragraphs: at a first-line indent, at a short last
// line that ends a sentence, and at extra space between lines.
func pdfParagraphLines(block pdfBlock) [][]pdfLine {
	var groups [][]pdfLine
	var current []pdfLine
	left, right := block.X0, block.X1
	for index, line := range block.Lines {
		if index > 0 {
			previous := block.Lines[index-1]
			height := max(line.Y1-line.Y0, 1)
			indent := line.X0 - left
			previousIndent := previous.X0 - left
			indented := indent > height*0.6 && indent < height*6 && previousIndent < height*0.3
			shortEnd := previous.X1 < right-height*2.5 && pdfEndsSentence(previous.text()) && !pdfStartsMidSentence(line.text())
			spaced := line.Y0-previous.Y1 > height*0.9
			if (indented || shortEnd || spaced) && len(current) > 0 {
				groups = append(groups, current)
				current = nil
			}
		}
		current = append(current, line)
	}
	if len(current) > 0 {
		groups = append(groups, current)
	}
	return groups
}

// pdfSplitParagraphs builds the paragraphs of a block.
func pdfSplitParagraphs(block pdfBlock, page int) []pdfParagraph {
	var paragraphs []pdfParagraph
	for _, lines := range pdfParagraphLines(block) {
		escaped, chars := pdfInlineHTML(lines, true)
		text := pdfLinesText(lines)
		first, last := lines[0], lines[len(lines)-1]
		height := max(last.Y1-last.Y0, 1)
		paragraphs = append(paragraphs, pdfParagraph{
			Kind: "p", HTML: escaped, Chars: chars, Page: page,
			OpenEnded: !pdfEndsSentence(text), Continues: pdfStartsMidSentence(text),
			EndsFull:    last.X1 >= block.X1-height*1.5,
			StartsFlush: len(block.Lines) > 1 && first.X0 <= block.X0+height*0.3,
		})
	}
	return paragraphs
}

// pdfInlineHTML joins lines into escaped inline HTML: hyphenated line ends are closed up and raised
// small words (footnote marks) become superscripts. It returns the HTML and its visible characters.
func pdfInlineHTML(lines []pdfLine, joinHyphens bool) (string, int) {
	var out strings.Builder
	chars := 0
	for lineIndex, line := range lines {
		heights := make([]float64, 0, len(line.Words))
		for _, word := range line.Words {
			heights = append(heights, word.Y1-word.Y0)
		}
		sort.Float64s(heights)
		typical := 0.0
		if len(heights) > 0 {
			typical = heights[len(heights)/2]
		}
		lineBottom := line.Y1
		for wordIndex, word := range line.Words {
			text := word.Text
			raised := len(line.Words) > 1 && typical > 0 && word.Y1-word.Y0 < typical*0.82 && word.Y1 < lineBottom-typical*0.18 && len([]rune(text)) <= 4
			last := wordIndex == len(line.Words)-1
			if last && joinHyphens && lineIndex < len(lines)-1 {
				if joined, ok := pdfCloseHyphen(text, lines[lineIndex+1]); ok {
					out.WriteString(html.EscapeString(joined))
					chars += len([]rune(joined))
					continue
				}
			}
			if raised {
				// A footnote mark sits against the word before it.
				out.WriteString("<sup>" + html.EscapeString(text) + "</sup>")
			} else {
				out.WriteString(html.EscapeString(text))
			}
			chars += len([]rune(text))
			nextRaised := false
			if !last {
				next := line.Words[wordIndex+1]
				nextRaised = typical > 0 && next.Y1-next.Y0 < typical*0.82 && next.Y1 < lineBottom-typical*0.18 && len([]rune(next.Text)) <= 4 && next.X0-word.X1 < typical*0.2
			}
			if !(last && lineIndex == len(lines)-1) && !nextRaised {
				out.WriteByte(' ')
			}
		}
	}
	return strings.TrimSpace(out.String()), chars
}

// pdfCloseHyphen returns the last word of a line without its end-of-line hyphen when the next line
// carries on the same word in lower case.
func pdfCloseHyphen(word string, next pdfLine) (string, bool) {
	runes := []rune(word)
	if len(runes) < 2 || len(next.Words) == 0 {
		return "", false
	}
	end := runes[len(runes)-1]
	if !pdfIsHyphen(end) {
		return "", false
	}
	if !unicode.IsLetter(runes[len(runes)-2]) {
		return "", false
	}
	following := []rune(next.Words[0].Text)
	if len(following) == 0 || !unicode.IsLower(following[0]) {
		return "", false
	}
	return string(runes[:len(runes)-1]), true
}

// pdfIsHyphen reports a hyphen-minus, a typographic hyphen (U+2010) or a soft hyphen (U+00AD).
func pdfIsHyphen(r rune) bool { return r == '-' || r == 0x2010 || r == 0x00AD }

func joinPDFLines(first, second string) string {
	trimmed := strings.TrimRight(first, " ")
	runes := []rune(trimmed)
	if len(runes) >= 2 {
		end := runes[len(runes)-1]
		if pdfIsHyphen(end) && unicode.IsLetter(runes[len(runes)-2]) {
			return string(runes[:len(runes)-1]) + second
		}
	}
	return trimmed + " " + second
}

func pdfLinesText(lines []pdfLine) string {
	parts := make([]string, len(lines))
	for i, line := range lines {
		parts[i] = line.text()
	}
	return strings.Join(parts, " ")
}

func pdfBlockText(block pdfBlock) string { return pdfLinesText(block.Lines) }

func pdfEndsSentence(text string) bool {
	runes := []rune(strings.TrimSpace(text))
	for len(runes) > 0 {
		end := runes[len(runes)-1]
		switch end {
		case '.', '!', '?', ':', ';', '…', '。', '！', '？':
			return true
		case '"', '\'', '”', '’', ')', ']', '»', '*':
			runes = runes[:len(runes)-1]
			continue
		}
		// A trailing footnote number after the full stop still ends the sentence.
		if unicode.IsDigit(end) && len(runes) > 1 {
			runes = runes[:len(runes)-1]
			continue
		}
		return false
	}
	return false
}

func pdfStartsMidSentence(text string) bool {
	for _, r := range strings.TrimSpace(text) {
		if unicode.IsLetter(r) {
			return unicode.IsLower(r)
		}
		if unicode.IsDigit(r) {
			return false
		}
		// Opening quotes and brackets say nothing; keep looking.
		if !strings.ContainsRune("\"'“‘([—–-", r) {
			return false
		}
	}
	return false
}

func pdfBlockLineHeight(block pdfBlock) float64 {
	heights := make([]float64, 0, len(block.Lines))
	for _, line := range block.Lines {
		heights = append(heights, pdfLineWordHeight(line))
	}
	if len(heights) == 0 {
		return 0
	}
	sort.Float64s(heights)
	return heights[len(heights)/2]
}

// pdfLineWordHeight is the median word height of a line, which follows the font size and ignores a
// raised footnote mark or a tall drop cap.
func pdfLineWordHeight(line pdfLine) float64 {
	heights := make([]float64, 0, len(line.Words))
	for _, word := range line.Words {
		heights = append(heights, word.Y1-word.Y0)
	}
	if len(heights) == 0 {
		return line.Y1 - line.Y0
	}
	sort.Float64s(heights)
	return heights[len(heights)/2]
}

// pdfBodyLineHeight is the line height most of the words are set in.
func pdfBodyLineHeight(pages []pdfPage) float64 {
	weight := map[int]int{}
	for _, page := range pages {
		for _, block := range page.Blocks {
			for _, line := range block.Lines {
				weight[int(pdfLineWordHeight(line)*4+0.5)] += len(line.Words)
			}
		}
	}
	best, bestWeight := 0, 0
	for height, count := range weight {
		if count > bestWeight || count == bestWeight && height < best {
			best, bestWeight = height, count
		}
	}
	if best == 0 {
		return 10
	}
	return float64(best) / 4
}

const pdfMarginShare = 0.1

func pdfMarginZone(page pdfPage, block pdfBlock) string {
	if page.Height <= 0 {
		return ""
	}
	if block.Y1 <= page.Height*pdfMarginShare {
		return "top"
	}
	if block.Y0 >= page.Height*(1-pdfMarginShare) {
		return "bottom"
	}
	return ""
}

// pdfFurnitureKey identifies a short block in a page's top or bottom margin by its zone and text,
// with digits masked so "12 CHAPTER TWO" and "14 CHAPTER TWO" are the same running header.
func pdfFurnitureKey(page pdfPage, block pdfBlock) string {
	zone := pdfMarginZone(page, block)
	if zone == "" {
		return ""
	}
	words := 0
	for _, line := range block.Lines {
		words += len(line.Words)
	}
	if words == 0 || words > 14 || len(block.Lines) > 2 {
		return ""
	}
	var key strings.Builder
	key.WriteString(zone + ":")
	for _, r := range strings.ToLower(pdfBlockText(block)) {
		switch {
		case unicode.IsDigit(r):
			key.WriteByte('#')
		case unicode.IsLetter(r):
			key.WriteRune(r)
		}
	}
	return key.String()
}

// pdfPageFurniture finds running headers and footers: the same margin text on several pages.
func pdfPageFurniture(pages []pdfPage) map[string]bool {
	seen := map[string]int{}
	for _, page := range pages {
		onPage := map[string]bool{}
		for _, block := range page.Blocks {
			if key := pdfFurnitureKey(page, block); key != "" && !onPage[key] {
				onPage[key] = true
				seen[key]++
			}
		}
	}
	furniture := map[string]bool{}
	for key, count := range seen {
		if count >= 3 {
			furniture[key] = true
		}
	}
	delete(furniture, "")
	return furniture
}

// pdfIsPageNumber spots a lone page number in a margin, in digits or roman numerals.
func pdfIsPageNumber(page pdfPage, block pdfBlock) bool {
	if pdfMarginZone(page, block) == "" || len(block.Lines) != 1 || len(block.Lines[0].Words) > 3 {
		return false
	}
	text := strings.ToLower(strings.Trim(pdfBlockText(block), " -–—·•[]()"))
	if text == "" || len(text) > 12 {
		return false
	}
	text = strings.TrimPrefix(text, "page ")
	digits, roman := true, true
	for _, r := range text {
		if !unicode.IsDigit(r) {
			digits = false
		}
		if !strings.ContainsRune("ivxlcdm", r) {
			roman = false
		}
	}
	return digits || roman
}

type pdfHeadingKey struct {
	page  int
	title string
}

// pdfOutlineHeadings maps the normalized text of each outline entry, on its page, to its level, so
// the block that prints the entry's title becomes a heading even when it is set in body size.
func pdfOutlineHeadings(extract pdfExtract) map[pdfHeadingKey]int {
	headings := map[pdfHeadingKey]int{}
	for _, item := range extract.Outline {
		key := pdfHeadingKey{item.Page, pdfNormalizeTitle(item.Title)}
		if key.title == "" {
			continue
		}
		if _, seen := headings[key]; !seen {
			headings[key] = item.Level
		}
	}
	return headings
}

func pdfNormalizeTitle(value string) string {
	var out strings.Builder
	for _, r := range strings.ToLower(value) {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			out.WriteRune(r)
		}
	}
	return out.String()
}
