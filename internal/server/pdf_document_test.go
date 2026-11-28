package server

import (
	"archive/zip"
	"bytes"
	"compress/gzip"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const pdfLayoutFixture = `<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd"><html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Fixture</title></head>
<body>
<doc>
  <page width="400.000000" height="600.000000">
    <flow>
      <block xMin="50.0" yMin="100.0" xMax="350.0" yMax="124.0">
        <line xMin="50.0" yMin="100.0" xMax="350.0" yMax="110.0">
          <word xMin="50.0" yMin="100.0" xMax="90.0" yMax="110.0">Tom &amp; Jerry</word>
          <word xMin="95.0" yMin="100.0" xMax="140.0" yMax="110.0">sprinted</word>
        </line>
        <line xMin="50.0" yMin="114.0" xMax="200.0" yMax="124.0">
          <word xMin="50.0" yMin="114.0" xMax="80.0" yMax="124.0">home.</word>
        </line>
      </block>
    </flow>
  </page>
  <page width="400.000000" height="600.000000">
  </page>
</doc>
</body>
</html>
`

func TestPDFLayoutParsingKeepsPagesBlocksLinesAndWords(t *testing.T) {
	pages, err := parsePDFBBoxLayout(strings.NewReader(pdfLayoutFixture))
	if err != nil {
		t.Fatal(err)
	}
	if len(pages) != 2 || pages[0].Width != 400 || pages[0].Height != 600 || len(pages[0].Blocks) != 1 || len(pages[1].Blocks) != 0 {
		t.Fatalf("pages=%+v", pages)
	}
	block := pages[0].Blocks[0]
	if len(block.Lines) != 2 || block.Lines[0].text() != "Tom & Jerry sprinted" || block.Lines[1].Words[0].X1 != 80 {
		t.Fatalf("block=%+v", block)
	}
	layer := pdfExtract{Pages: pages}.textLayer("abc")
	line := layer.Pages[0].Lines[0]
	if layer.UnitsPerPoint != 10 || layer.Pages[0].Width != 4000 || line.Box != [4]int{500, 1000, 3500, 1100} ||
		fmt.Sprint(line.Words) != "[500 900 950 1400]" || line.Block != 0 || len(layer.Pages[1].Lines) != 0 {
		t.Fatalf("layer=%+v", layer)
	}
}

func TestPDFLayoutParsingSurvivesControlCharacters(t *testing.T) {
	broken := strings.Replace(pdfLayoutFixture, "sprinted", "sprin\x02ted\x0c", 1)
	pages, err := parsePDFBBoxLayout(bytes.NewReader(sanitizePDFToolXML([]byte(broken))))
	if err != nil {
		t.Fatal(err)
	}
	if got := pages[0].Blocks[0].Lines[0].Words[1].Text; got != "sprin ted" {
		t.Fatalf("word=%q", got)
	}
}

func TestPDFOutlineParsingReadsNestedLevelsAndIgnoresBadEntries(t *testing.T) {
	output := []byte(`<pdf2xml>
<page number="1"><text>broken <b>markup</page>
<outline>
<item page="1">Cover</item>
<item page="3">Part One &amp; Two</item>
<outline>
<item page="4">Chapter 1</item>
<outline>
<item page="5">Section</item>
</outline>
<item page="99">Beyond the last page</item>
</outline>
<item page="9">Index</item>
</outline>
</pdf2xml>`)
	items := parsePDFOutline(output, 10)
	want := []pdfOutlineItem{{"Cover", 0, 0}, {"Part One & Two", 2, 0}, {"Chapter 1", 3, 1}, {"Section", 4, 2}, {"Index", 8, 0}}
	if fmt.Sprint(items) != fmt.Sprint(want) {
		t.Fatalf("items=%v", items)
	}
	if got := parsePDFOutline([]byte("<pdf2xml></pdf2xml>"), 10); len(got) != 0 {
		t.Fatalf("empty outline=%v", got)
	}
}

// textPage builds a page of body text: a running header, the given paragraphs as blocks of
// 60-character lines, and a page number in the footer.
func textPage(number int, paragraphs ...string) pdfPage {
	page := pdfPage{Width: 400, Height: 600}
	line := func(y, x float64, text string, height float64) pdfLine {
		var words []pdfWord
		cursor := x
		for _, word := range strings.Fields(text) {
			width := float64(len([]rune(word))) * height * 0.5
			words = append(words, pdfWord{X0: cursor, Y0: y, X1: cursor + width, Y1: y + height, Text: word})
			cursor += width + height*0.3
		}
		return pdfLine{X0: x, Y0: y, X1: cursor, Y1: y + height, Words: words}
	}
	block := func(lines ...pdfLine) pdfBlock {
		result := pdfBlock{X0: lines[0].X0, Y0: lines[0].Y0, X1: lines[0].X1, Y1: lines[len(lines)-1].Y1, Lines: lines}
		for _, each := range lines {
			result.X0, result.X1 = min(result.X0, each.X0), max(result.X1, each.X1)
		}
		return result
	}
	page.Blocks = append(page.Blocks, block(line(20, 150, "THE RUNNING HEADER", 8)))
	y := 80.0
	for _, paragraph := range paragraphs {
		var lines []pdfLine
		words := strings.Fields(paragraph)
		for len(words) > 0 {
			count := min(8, len(words))
			lines = append(lines, line(y, 50, strings.Join(words[:count], " "), 10))
			words = words[count:]
			y += 14
		}
		page.Blocks = append(page.Blocks, block(lines...))
		y += 20
	}
	page.Blocks = append(page.Blocks, block(line(570, 195, fmt.Sprint(number), 8)))
	return page
}

func sampleExtract() pdfExtract {
	filler := strings.Repeat("Plain words fill the page so the document counts as text. ", 12)
	return pdfExtract{
		Pages: []pdfPage{
			textPage(1, "Chapter One", "The long story begins on a quiet morn- ing by the sea. "+filler, "A second paragraph ends without a full stop and runs"),
			textPage(2, "over to the next page, where it finally ends. "+filler, "Another paragraph stands alone here. "+filler),
			textPage(3, "Chapter Two", "The second chapter opens. "+filler),
			textPage(4, "It closes soon after. "+filler),
		},
		Outline: []pdfOutlineItem{{"Chapter One", 0, 0}, {"Chapter Two", 2, 0}},
	}
}

func readZip(t *testing.T, data []byte) (names []string, files map[string]string) {
	t.Helper()
	reader, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	files = map[string]string{}
	for _, entry := range reader.File {
		handle, openErr := entry.Open()
		if openErr != nil {
			t.Fatal(openErr)
		}
		content, readErr := io.ReadAll(handle)
		handle.Close()
		if readErr != nil {
			t.Fatal(readErr)
		}
		names = append(names, entry.Name)
		files[entry.Name] = string(content)
	}
	return names, files
}

func TestPDFTextEditionRebuildsParagraphsChaptersAndPageMap(t *testing.T) {
	extract := sampleExtract()
	meta := pdfEditionMeta{SHA256: strings.Repeat("a", 64), Title: "Sample <Book>", Author: "A. Writer"}
	data, err := buildPDFTextEdition(extract, meta, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	again, err := buildPDFTextEdition(extract, meta, nil, nil)
	if err != nil || !bytes.Equal(data, again) {
		t.Fatalf("the edition must be deterministic: err=%v equal=%v", err, bytes.Equal(data, again))
	}
	names, files := readZip(t, data)
	if names[0] != "mimetype" || files["mimetype"] != "application/epub+zip" {
		t.Fatalf("mimetype must be first: %v", names)
	}
	first, second := files["OEBPS/text/c0001.xhtml"], files["OEBPS/text/c0002.xhtml"]
	if first == "" || second == "" || files["OEBPS/text/c0003.xhtml"] != "" {
		t.Fatalf("expected two chapters, got %v", names)
	}
	for _, unwanted := range []string{"RUNNING HEADER", "<p>1</p>", "morn- ing", "morn-ing"} {
		if strings.Contains(first+second, unwanted) {
			t.Fatalf("edition still contains %q", unwanted)
		}
	}
	if !strings.Contains(first, `<h1><span class="cs-pdf-page" id="page-1" data-page="1"></span>Chapter One</h1>`) ||
		!strings.Contains(first, "quiet morning by the sea.") {
		t.Fatalf("first chapter=%s", first)
	}
	// The paragraph cut by the page turn is one paragraph with the page marker inside it.
	if !strings.Contains(first, `and runs <span class="cs-pdf-page" id="page-2" data-page="2"></span>over to the next page`) {
		t.Fatalf("cross-page paragraph was not joined: %s", first)
	}
	if !strings.Contains(second, `id="page-3"`) || !strings.Contains(second, `id="page-4"`) || !strings.Contains(second, "<h1>") {
		t.Fatalf("second chapter=%s", second)
	}
	nav := files["OEBPS/nav.xhtml"]
	if !strings.Contains(nav, `<a href="text/c0001.xhtml">Chapter One</a>`) || !strings.Contains(nav, `<a href="text/c0002.xhtml">Chapter Two</a>`) {
		t.Fatalf("nav=%s", nav)
	}
	if !strings.Contains(files["OEBPS/content.opf"], "<dc:title>Sample &lt;Book&gt;</dc:title>") ||
		!strings.Contains(files["OEBPS/content.opf"], "<dc:creator>A. Writer</dc:creator>") {
		t.Fatalf("opf=%s", files["OEBPS/content.opf"])
	}
	var pageMap pdfEditionPageMap
	if err = json.Unmarshal([]byte(files["OEBPS/cloudshelf-pages.json"]), &pageMap); err != nil {
		t.Fatal(err)
	}
	if pageMap.PageCount != 4 || len(pageMap.Chapters) != 2 || pageMap.Chapters[0].FirstPage != 0 || pageMap.Chapters[0].LastPage != 1 ||
		pageMap.Chapters[1].FirstPage != 2 || len(pageMap.Chapters[0].Starts) != 2 || pageMap.Chapters[0].Starts[0] != 0 ||
		pageMap.Chapters[0].Starts[1] < 0.3 || pageMap.Chapters[0].Starts[1] > 0.7 {
		t.Fatalf("page map=%+v", pageMap)
	}
}

func TestPDFParagraphContinuesAcrossAPageBeforeACapital(t *testing.T) {
	filler := strings.Repeat("Plain words fill the page so the document counts as text. ", 12)
	// The first page ends mid-sentence on a full line; the second starts with a name, flush left.
	first := textPage(1, filler+"The sentence is cut by the page before the word")
	second := textPage(2, "Clinton and it carries on here for a while longer. "+filler)
	last := &first.Blocks[1].Lines[len(first.Blocks[1].Lines)-1]
	last.X1, first.Blocks[1].X1 = 350, 350
	data, err := buildPDFTextEdition(pdfExtract{Pages: []pdfPage{first, second}}, pdfEditionMeta{SHA256: strings.Repeat("a", 64)}, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	_, files := readZip(t, data)
	if !strings.Contains(files["OEBPS/text/c0001.xhtml"], `before the word <span class="cs-pdf-page" id="page-2" data-page="2"></span>Clinton and it carries on`) {
		t.Fatalf("paragraph was not joined: %s", files["OEBPS/text/c0001.xhtml"])
	}
}

func TestPDFTextLayerNumbersParagraphsNotLayoutBlocks(t *testing.T) {
	page := textPage(1, "One two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen. Short end.")
	body := &page.Blocks[1]
	// Indent a new first line after the short last line: a second paragraph inside the same block.
	extra := body.Lines[0]
	extra.Y0, extra.Y1 = body.Y1+4, body.Y1+14
	extra.X0 += 14
	body.Lines = append(body.Lines, extra)
	body.Y1 = extra.Y1
	layer := pdfExtract{Pages: []pdfPage{page}}.textLayer("abc")
	var blocks []int
	for _, line := range layer.Pages[0].Lines {
		blocks = append(blocks, line.Block)
	}
	if fmt.Sprint(blocks) != "[0 1 1 1 2 3]" {
		t.Fatalf("paragraph numbers=%v", blocks)
	}
}

func TestPDFTextEditionGivesEveryPageItsOwnStart(t *testing.T) {
	filler := strings.Repeat("Plain words fill the page so the document counts as text. ", 12)
	blank := pdfPage{Width: 400, Height: 600}
	extract := pdfExtract{Pages: []pdfPage{textPage(1, filler), blank, blank, textPage(4, filler), blank}}
	data, err := buildPDFTextEdition(extract, pdfEditionMeta{SHA256: strings.Repeat("a", 64), Title: "Gaps"}, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	_, files := readZip(t, data)
	var pageMap pdfEditionPageMap
	if err = json.Unmarshal([]byte(files["OEBPS/cloudshelf-pages.json"]), &pageMap); err != nil {
		t.Fatal(err)
	}
	starts := pageMap.Chapters[0].Starts
	if len(starts) != 5 {
		t.Fatalf("starts=%v", starts)
	}
	for index := 1; index < len(starts); index++ {
		if starts[index] <= starts[index-1] {
			t.Fatalf("page %d does not start after page %d: %v", index+1, index, starts)
		}
	}
	// Pages without text still get a marker to open at.
	for page := 1; page <= 5; page++ {
		if !strings.Contains(files["OEBPS/text/c0001.xhtml"], fmt.Sprintf(`id="page-%d"`, page)) {
			t.Fatalf("page %d has no marker", page)
		}
	}
}

func TestPDFTextEditionSplitsLongDocumentsWithoutAnOutline(t *testing.T) {
	filler := strings.Repeat("Plain words fill the page so the document counts as text. ", 12)
	var extract pdfExtract
	for page := 1; page <= 45; page++ {
		extract.Pages = append(extract.Pages, textPage(page, filler))
	}
	chapters := planPDFChapters(extract, "Untitled")
	if len(chapters) != 3 || chapters[0].title != "Pages 1–20" || chapters[2].first != 40 || chapters[2].last != 44 {
		t.Fatalf("chapters=%+v", chapters)
	}
	extract.Outline = []pdfOutlineItem{{"Everything", 2, 0}}
	chapters = planPDFChapters(extract, "Untitled")
	if len(chapters) != 3 || chapters[0].title != "Front matter" || chapters[1].title != "Everything" || chapters[2].title != "Everything (part 2)" ||
		chapters[1].first != 2 || chapters[2].last != 44 {
		t.Fatalf("outlined chapters=%+v", chapters)
	}
}

func TestPDFWithoutTextHasNoTextLayerOrEdition(t *testing.T) {
	scan := pdfExtract{Pages: []pdfPage{{Width: 400, Height: 600}, {Width: 400, Height: 600}}}
	if scan.hasText() || scan.summary("abc").Text.Edition {
		t.Fatal("a scan must not claim text")
	}
	if _, err := buildPDFTextEdition(scan, pdfEditionMeta{}, nil, nil); err != errPDFHasNoText {
		t.Fatalf("err=%v", err)
	}
}

func TestDesignedPDFsAreNotOfferedAsReflowedText(t *testing.T) {
	filler := strings.Repeat("Plain words fill the page so the document counts as text. ", 12)
	extract := pdfExtract{Pages: []pdfPage{textPage(1, filler), textPage(2, filler), textPage(3, filler), textPage(4, filler)}}
	if !extract.reflowable() || !extract.summary("abc").Text.Edition {
		t.Fatal("a plain text PDF must be reflowable")
	}
	// A figure here and there is still a book.
	extract.PageImages = []int{1, 0, 0, 5}
	if extract.reflowable() {
		t.Fatal("one designed page in four is the limit, not below it")
	}
	extract.PageImages = []int{1, 0, 0, 2}
	if !extract.reflowable() {
		t.Fatal("pages with a picture or two stay reflowable")
	}
	// Chat bubbles with avatars on most pages: the layout is the content.
	extract.PageImages = []int{6, 9, 4, 0}
	summary := extract.summary("abc")
	if extract.reflowable() || summary.Text.Edition || !summary.Text.Available {
		t.Fatalf("a designed PDF keeps search but not reflow: %+v", summary.Text)
	}
	counts := pdfPageImageCounts([]byte("page   num  type   width height\n----\n   1     0 image    1000  1500\n   1     1 smask     150   150\n   2     2 image     150   150\n   2     3 image     150   150\n   9     4 image 1 1\n"), 3)
	if fmt.Sprint(counts) != "[1 2 0]" {
		t.Fatalf("counts=%v", counts)
	}
}

func TestPDFChartsBecomeFiguresAndContentsListsStayText(t *testing.T) {
	page := textPage(1, strings.Repeat("Body text before the chart keeps this page a text page. ", 6))
	label := func(x, y float64, text string) pdfBlock {
		width := float64(len(text)) * 3.5
		word := pdfWord{X0: x, Y0: y, X1: x + width, Y1: y + 7, Text: text}
		return pdfBlock{X0: x, Y0: y, X1: x + width, Y1: y + 7, Lines: []pdfLine{{X0: x, Y0: y, X1: x + width, Y1: y + 7, Words: []pdfWord{word}}}}
	}
	footer := page.Blocks[len(page.Blocks)-1]
	page.Blocks = page.Blocks[:len(page.Blocks)-1]
	for index, tick := range []string{"0", "10", "20", "30", "40", "50"} {
		page.Blocks = append(page.Blocks, label(60+float64(index)*50, 400, tick))
	}
	page.Blocks = append(page.Blocks, footer)
	extract := pdfExtract{Pages: []pdfPage{page}}
	analysis := analyzePDFPages(extract, nil, true)
	if len(analysis[0].bands) != 1 || analysis[0].bands[0].Y0 >= 400 || analysis[0].bands[0].Y1 <= 407 {
		t.Fatalf("bands=%+v", analysis[0].bands)
	}
	band := analysis[0].bands[0]
	content := rebuildPDFParagraphs(extract, analysis, map[string][]byte{band.name(): []byte("jpeg")})
	figures, loose := 0, 0
	for _, paragraph := range content[0].body {
		if paragraph.Kind == "figure" {
			figures++
		}
		if paragraph.HTML == "10" || paragraph.HTML == "20" {
			loose++
		}
	}
	if figures != 1 || loose != 0 {
		t.Fatalf("figures=%d loose labels=%d body=%+v", figures, loose, content[0].body)
	}
	// Without a rendering the labels stay as text, so nothing is lost.
	content = rebuildPDFParagraphs(extract, analysis, nil)
	if len(content[0].body)+len(content[0].notes) < 7 {
		t.Fatalf("unrendered chart lost its labels: %+v %+v", content[0].body, content[0].notes)
	}

	contents := textPage(2)
	footer = contents.Blocks[len(contents.Blocks)-1]
	contents.Blocks = contents.Blocks[:len(contents.Blocks)-1]
	for index, title := range []string{"Introduction", "The First Part", "The Second Part", "The Third Part", "Afterword", "Index"} {
		contents.Blocks = append(contents.Blocks, label(60, 100+float64(index)*30, title))
	}
	contents.Blocks = append(contents.Blocks, footer)
	if bands := analyzePDFPages(pdfExtract{Pages: []pdfPage{contents}}, nil, true)[0].bands; len(bands) != 0 {
		t.Fatalf("a contents list became a figure: %+v", bands)
	}
}

// writeTestPDF writes a small valid PDF with one line of text per entry of each page and an outline
// entry per page, without any PDF library.
func writeTestPDF(t *testing.T, path string, pages [][]string) {
	t.Helper()
	var out bytes.Buffer
	var offsets []int
	object := func(body string) int {
		offsets = append(offsets, out.Len())
		fmt.Fprintf(&out, "%d 0 obj\n%s\nendobj\n", len(offsets), body)
		return len(offsets)
	}
	out.WriteString("%PDF-1.4\n")
	// Object numbers: 1 catalog, 2 pages, 3 font, 4 outlines, then per page: page, content, outline item.
	pageObject := func(index int) int { return 5 + index*3 }
	var kids []string
	for index := range pages {
		kids = append(kids, fmt.Sprintf("%d 0 R", pageObject(index)))
	}
	object("<< /Type /Catalog /Pages 2 0 R /Outlines 4 0 R >>")
	object(fmt.Sprintf("<< /Type /Pages /Kids [%s] /Count %d >>", strings.Join(kids, " "), len(pages)))
	object("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
	object(fmt.Sprintf("<< /Type /Outlines /First %d 0 R /Last %d 0 R /Count %d >>", pageObject(0)+2, pageObject(len(pages)-1)+2, len(pages)))
	for index, lines := range pages {
		var content strings.Builder
		content.WriteString("BT /F1 11 Tf 14 TL 60 720 Td\n")
		for _, line := range lines {
			escaped := strings.NewReplacer(`\`, `\\`, "(", `\(`, ")", `\)`).Replace(line)
			content.WriteString("(" + escaped + ") Tj T*\n")
		}
		content.WriteString("ET")
		object(fmt.Sprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>", pageObject(index)+1))
		object(fmt.Sprintf("<< /Length %d >>\nstream\n%s\nendstream", content.Len(), content.String()))
		links := ""
		if index > 0 {
			links += fmt.Sprintf(" /Prev %d 0 R", pageObject(index-1)+2)
		}
		if index < len(pages)-1 {
			links += fmt.Sprintf(" /Next %d 0 R", pageObject(index+1)+2)
		}
		object(fmt.Sprintf("<< /Title (Part %d) /Parent 4 0 R /Dest [%d 0 R /Fit]%s >>", index+1, pageObject(index), links))
	}
	xref := out.Len()
	fmt.Fprintf(&out, "xref\n0 %d\n0000000000 65535 f \n", len(offsets)+1)
	for _, offset := range offsets {
		fmt.Fprintf(&out, "%010d 00000 n \n", offset)
	}
	fmt.Fprintf(&out, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(offsets)+1, xref)
	if err := os.WriteFile(path, out.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

func pdfTestApp(t *testing.T, popplerDir string) (*App, Item) {
	t.Helper()
	root := t.TempDir()
	books := filepath.Join(root, "books")
	if err := os.MkdirAll(books, 0o755); err != nil {
		t.Fatal(err)
	}
	var pages [][]string
	for page := 0; page < 3; page++ {
		lines := []string{fmt.Sprintf("Heading of part %d", page+1)}
		for line := 0; line < 12; line++ {
			lines = append(lines, "These plain words fill the page so the document has a real text layer.")
		}
		pages = append(pages, lines)
	}
	writeTestPDF(t, filepath.Join(books, "Sample.pdf"), pages)
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Token: "secret", PopplerDir: popplerDir,
		Libraries: []LibraryConfig{{ID: "books", Name: "Books", Type: "book", Path: books}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	item, err := app.itemByID(stableID("books", "Sample.pdf"))
	if err != nil {
		t.Fatal(err)
	}
	return app, item
}

func TestPDFDocumentRoutesServeSummaryTextAndEdition(t *testing.T) {
	if !findPDFTools("").available() {
		t.Skip("poppler is not installed")
	}
	app, item := pdfTestApp(t, "")
	headers := map[string]string{"Authorization": "Bearer secret"}
	base := "/api/v1/items/" + item.ID + "/document"

	response := request(t, app, http.MethodGet, base, headers)
	if response.Code != http.StatusOK || response.Header().Get("ETag") == "" {
		t.Fatalf("summary status=%d body=%s", response.Code, response.Body.String())
	}
	var summary struct {
		Data pdfDocumentSummary `json:"data"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &summary); err != nil {
		t.Fatal(err)
	}
	got := summary.Data
	if got.PageCount != 3 || got.DocumentSHA256 != strings.ToLower(item.SHA256) || len(got.PageSizes) != 3 || got.PageSizes[0] != [2]int{6120, 7920} ||
		!got.Text.Available || !got.Text.Edition || got.Text.Pages != 3 {
		t.Fatalf("summary=%+v", got)
	}
	if findPDFTools("").HTML != "" && (len(got.Outline) != 3 || got.Outline[2] != pdfOutlineItem{"Part 3", 2, 0}) {
		t.Fatalf("outline=%+v", got.Outline)
	}
	conditional := request(t, app, http.MethodGet, base, map[string]string{"Authorization": "Bearer secret", "If-None-Match": response.Header().Get("ETag")})
	if conditional.Code != http.StatusNotModified {
		t.Fatalf("conditional status=%d", conditional.Code)
	}
	if anonymous := request(t, app, http.MethodGet, base, nil); anonymous.Code != http.StatusUnauthorized {
		t.Fatalf("anonymous status=%d", anonymous.Code)
	}

	text := request(t, app, http.MethodGet, base+"/text", map[string]string{"Authorization": "Bearer secret", "Accept-Encoding": "gzip"})
	if text.Code != http.StatusOK || text.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("text status=%d encoding=%q", text.Code, text.Header().Get("Content-Encoding"))
	}
	unzipped, err := gzip.NewReader(text.Body)
	if err != nil {
		t.Fatal(err)
	}
	var layer struct {
		Data pdfTextLayer `json:"data"`
	}
	if err = json.NewDecoder(unzipped).Decode(&layer); err != nil {
		t.Fatal(err)
	}
	if layer.Data.PageCount != 3 || len(layer.Data.Pages[1].Lines) != 13 || layer.Data.Pages[1].Lines[0].Text != "Heading of part 2" ||
		len(layer.Data.Pages[1].Lines[0].Words) != 8 {
		t.Fatalf("layer page=%+v", layer.Data.Pages[1])
	}
	plain := request(t, app, http.MethodGet, base+"/text", headers)
	if plain.Code != http.StatusOK || plain.Header().Get("Content-Encoding") != "" || !strings.Contains(plain.Body.String(), `"Heading of part 3"`) {
		t.Fatalf("plain text status=%d", plain.Code)
	}

	edition := request(t, app, http.MethodGet, base+"/text-edition", headers)
	if edition.Code != http.StatusOK || edition.Header().Get("Content-Type") != "application/epub+zip" || edition.Header().Get("ETag") == "" {
		t.Fatalf("edition status=%d type=%q", edition.Code, edition.Header().Get("Content-Type"))
	}
	_, files := readZip(t, edition.Body.Bytes())
	if !strings.Contains(files["OEBPS/text/c0001.xhtml"], "Heading of part 1") || !strings.Contains(files["OEBPS/cloudshelf-pages.json"], strings.ToLower(item.SHA256)) {
		t.Fatalf("edition files=%v", files["OEBPS/text/c0001.xhtml"])
	}
	// The second request is served from the cache, byte for byte.
	cached := request(t, app, http.MethodGet, base+"/text-edition", headers)
	if !bytes.Equal(cached.Body.Bytes(), edition.Body.Bytes()) {
		t.Fatal("cached edition differs")
	}
	if unknown := request(t, app, http.MethodGet, base+"/nothing", headers); unknown.Code != http.StatusNotFound {
		t.Fatalf("unknown resource status=%d", unknown.Code)
	}
	capabilities := request(t, app, http.MethodGet, "/api/v1/capabilities", headers)
	if !strings.Contains(capabilities.Body.String(), `"pdf-documents"`) {
		t.Fatalf("capabilities=%s", capabilities.Body.String())
	}
}

func TestPDFDocumentRoutesWithoutPopplerAnswerUnavailable(t *testing.T) {
	app, item := pdfTestApp(t, t.TempDir())
	headers := map[string]string{"Authorization": "Bearer secret"}
	for _, resource := range []string{"", "/text", "/text-edition"} {
		response := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/document"+resource, headers)
		if response.Code != http.StatusServiceUnavailable || !strings.Contains(response.Body.String(), "PDF tools") {
			t.Fatalf("%q status=%d body=%s", resource, response.Code, response.Body.String())
		}
	}
	capabilities := request(t, app, http.MethodGet, "/api/v1/capabilities", headers)
	if strings.Contains(capabilities.Body.String(), `"pdf-documents"`) {
		t.Fatalf("capability advertised without poppler: %s", capabilities.Body.String())
	}
}

func TestPDFDocumentRoutesRejectOtherItems(t *testing.T) {
	app, game, comic := testApp(t)
	headers := map[string]string{"Authorization": "Bearer secret"}
	for _, item := range []Item{game, comic} {
		if response := request(t, app, http.MethodGet, "/api/v1/items/"+item.ID+"/document", headers); response.Code != http.StatusNotFound {
			t.Fatalf("%s status=%d", item.Type, response.Code)
		}
	}
}
