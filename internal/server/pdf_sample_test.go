package server

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestPDFSampleEdition is a developer harness, skipped unless CLOUDSHELF_PDF_SAMPLE names a PDF.
// It writes the text edition and a plain-text dump of the rebuilt paragraphs to
// CLOUDSHELF_PDF_SAMPLE_OUT (or the test's temporary directory) so the result can be read by eye:
//
//	CLOUDSHELF_PDF_SAMPLE=book.pdf CLOUDSHELF_PDF_SAMPLE_OUT=/tmp/out go test ./internal/server -run PDFSampleEdition -v
func TestPDFSampleEdition(t *testing.T) {
	source := os.Getenv("CLOUDSHELF_PDF_SAMPLE")
	if source == "" {
		t.Skip("set CLOUDSHELF_PDF_SAMPLE to a PDF to build its text edition")
	}
	tools := findPDFTools("")
	if !tools.available() {
		t.Skip("poppler is not installed")
	}
	out := os.Getenv("CLOUDSHELF_PDF_SAMPLE_OUT")
	if out == "" {
		out = t.TempDir()
	}
	if err := os.MkdirAll(out, 0o755); err != nil {
		t.Fatal(err)
	}
	extract, err := extractPDF(context.Background(), tools, source)
	if err != nil {
		t.Fatal(err)
	}
	summary := extract.summary(strings.Repeat("0", 64))
	t.Logf("pages=%d words=%d textPages=%d outline=%d hasText=%v", summary.PageCount, summary.Text.Words, summary.Text.Pages, len(summary.Outline), summary.Text.Available)
	if !extract.hasText() {
		return
	}
	analysis, figures := preparePDFFigures(context.Background(), tools, source, extract)
	name := strings.TrimSuffix(filepath.Base(source), filepath.Ext(source))
	data, err := buildPDFTextEdition(extract, pdfEditionMeta{SHA256: strings.Repeat("0", 64), Title: name}, analysis, figures)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(out, name+".epub"), data, 0o644); err != nil {
		t.Fatal(err)
	}
	var dump strings.Builder
	for index, page := range rebuildPDFParagraphs(extract, analysis, figures) {
		dump.WriteString("\n===== page " + itoa(index+1) + " =====\n")
		for _, paragraph := range append(page.body, page.notes...) {
			dump.WriteString("[" + paragraph.Kind + "] " + paragraph.HTML + "\n")
		}
	}
	if err = os.WriteFile(filepath.Join(out, name+".txt"), []byte(dump.String()), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Logf("wrote %s (%d bytes, %d figures) to %s", name+".epub", len(data), len(figures), out)
}

func itoa(value int) string {
	digits := ""
	if value == 0 {
		return "0"
	}
	for value > 0 {
		digits = string(rune('0'+value%10)) + digits
		value /= 10
	}
	return digits
}
