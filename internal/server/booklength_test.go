package server

import (
	"bytes"
	"compress/zlib"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEPUBPageEstimateCountsReadingOrderText(t *testing.T) {
	english := "<p>" + strings.Repeat("word ", 600) + "</p>"
	japanese := "<p>" + strings.Repeat("森<ruby>林<rt>りん</rt></ruby>", 300) + "</p>"
	path := writeTestZip(t, map[string]string{
		"META-INF/container.xml": `<container><rootfiles><rootfile full-path="OPS/content.opf"/></rootfiles></container>`,
		"OPS/content.opf":        `<package><metadata></metadata><manifest><item id="a" href="text/one.xhtml"/><item id="b" href="text/two%20ja.xhtml"/><item id="c" href="unused.xhtml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>`,
		"OPS/text/one.xhtml":     `<html><head><style>p { margin: 0 }</style></head><body>` + english + `<script>var skipped = "many words here";</script></body></html>`,
		"OPS/text/two ja.xhtml":  `<html><body>` + japanese + `</body></html>`,
		"OPS/unused.xhtml":       `<html><body>` + strings.Repeat("ignored ", 3000) + `</body></html>`,
	})
	book := extractEPUB(path).Media.Book
	// 600 words is two pages; 600 kanji with furigana skipped is one page.
	if book == nil || book.PageCount != 3 {
		t.Fatalf("unexpected page estimate: %#v", book)
	}
}

func TestCountMarkupTextTreatsEntitiesAsSeparators(t *testing.T) {
	words, cjk := countMarkupText([]byte(`<p>one&nbsp;two don't well-known</p><p>three</p>`))
	if words != 5 || cjk != 0 {
		t.Fatalf("words=%d cjk=%d", words, cjk)
	}
}

func TestPDFPageCountReadsPlainPageTree(t *testing.T) {
	pdf := "%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R /Outlines << /Count 99 >> >> endobj\n" +
		"2 0 obj << /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >> endobj\n" +
		"3 0 obj << /Type /Page /Parent 2 0 R >> endobj\n4 0 obj << /Type /Page /Parent 2 0 R >> endobj\n%%EOF"
	if got := pdfPageCount(writeTestFile(t, "plain.pdf", []byte(pdf))); got != 2 {
		t.Fatalf("pages=%d", got)
	}
}

func TestPDFPageCountInflatesObjectStreams(t *testing.T) {
	var objects bytes.Buffer
	objects.WriteString("<< /Type /Pages /Kids [3 0 R] /Count 41 /Resources << /Count 7 >> >>")
	for i := 0; i < 3; i++ {
		objects.WriteString("<< /Type /Page /Parent 2 0 R >>")
	}
	var compressed bytes.Buffer
	writer := zlib.NewWriter(&compressed)
	writer.Write(objects.Bytes())
	writer.Close()
	pdf := fmt.Sprintf("%%PDF-1.5\n5 0 obj << /Type /ObjStm /Filter /FlateDecode /Length %d >>\nstream\n%s\nendstream\nendobj\n%%%%EOF", compressed.Len(), compressed.String())
	if got := pdfPageCount(writeTestFile(t, "compressed.pdf", []byte(pdf))); got != 41 {
		t.Fatalf("pages=%d", got)
	}
}

func TestPDFPageCountRejectsNonPDF(t *testing.T) {
	if got := pdfPageCount(writeTestFile(t, "fake.pdf", []byte("<< /Type /Pages /Count 9 >>"))); got != 0 {
		t.Fatalf("pages=%d", got)
	}
}

func writeTestFile(t *testing.T, name string, data []byte) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}
