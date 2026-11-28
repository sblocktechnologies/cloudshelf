package server

import (
	"archive/zip"
	"bytes"
	"compress/zlib"
	"io"
	"net/url"
	"os"
	"path"
	"regexp"
	"strconv"
	"unicode"
	"unicode/utf8"
)

// Typical print density: a trade paperback page holds about 300 English words,
// and a Japanese bunko page about 600 characters.
const (
	wordsPerPrintPage = 300
	cjkCharsPerPage   = 600
	maxEPUBTextBytes  = 64 << 20
	maxPDFBytes       = 512 << 20
	maxPDFInflated    = 256 << 20
)

// epubPageEstimate converts the reading-order text into an approximate print page count.
func epubPageEstimate(files map[string]*zip.File, opfPath string, pkg epubPackage) int {
	hrefs := map[string]string{}
	for _, item := range pkg.Manifest {
		hrefs[item.ID] = item.Href
	}
	base := path.Dir(opfPath)
	words, cjk := 0, 0
	budget := int64(maxEPUBTextBytes)
	for _, ref := range pkg.Spine {
		href := hrefs[ref.IDRef]
		if href == "" || budget <= 0 {
			continue
		}
		if unescaped, err := url.PathUnescape(href); err == nil {
			href = unescaped
		}
		file := files[path.Clean(path.Join(base, href))]
		if file == nil {
			continue
		}
		stream, err := file.Open()
		if err != nil {
			continue
		}
		data, _ := io.ReadAll(io.LimitReader(stream, budget))
		stream.Close()
		budget -= int64(len(data))
		w, c := countMarkupText(data)
		words, cjk = words+w, cjk+c
	}
	pages := (words*cjkCharsPerPage + cjk*wordsPerPrintPage) / (wordsPerPrintPage * cjkCharsPerPage)
	if pages == 0 && words+cjk > 0 {
		pages = 1
	}
	return pages
}

// countMarkupText counts Latin-style words and CJK characters in visible XHTML text.
// Ruby readings are skipped so furigana does not inflate Japanese books.
func countMarkupText(data []byte) (words, cjk int) {
	skip := ""
	inWord := false
	for i := 0; i < len(data); {
		if data[i] == '<' {
			end := bytes.IndexByte(data[i:], '>')
			if end < 0 {
				break
			}
			tag := bytes.ToLower(data[i+1 : i+end])
			i += end + 1
			inWord = false
			closing := len(tag) > 0 && tag[0] == '/'
			name := string(bytes.TrimLeft(tag, "/"))
			if n := bytes.IndexAny([]byte(name), " \t\r\n/"); n >= 0 {
				name = name[:n]
			}
			switch name {
			case "script", "style", "rt", "rp", "head":
				if closing && skip == name {
					skip = ""
				} else if !closing && skip == "" && !bytes.HasSuffix(tag, []byte("/")) {
					skip = name
				}
			}
			continue
		}
		if skip != "" {
			i++
			continue
		}
		if data[i] == '&' {
			// Entities such as &nbsp; separate words. Skip the whole reference.
			if end := bytes.IndexByte(data[i:min(len(data), i+12)], ';'); end > 0 {
				i += end + 1
				inWord = false
				continue
			}
		}
		r, size := utf8.DecodeRune(data[i:])
		i += size
		switch {
		case unicode.In(r, unicode.Han, unicode.Hiragana, unicode.Katakana, unicode.Hangul):
			cjk++
			inWord = false
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			if !inWord {
				words++
				inWord = true
			}
		case r == '\'' || r == '’' || r == '-':
			// Apostrophes and hyphens stay inside the current word.
		default:
			inWord = false
		}
	}
	return words, cjk
}

var (
	pdfPagesType  = regexp.MustCompile(`/Type\s*/Pages\b`)
	pdfPageType   = regexp.MustCompile(`/Type\s*/Page\b`)
	pdfCount      = regexp.MustCompile(`/Count\s+(\d+)`)
	pdfStreamOpen = regexp.MustCompile(`stream\r?\n`)
)

// pdfPageCount reads the page tree's /Count, inflating compressed object streams when the
// tree is not in plain text. It falls back to counting page objects.
func pdfPageCount(filePath string) int {
	info, err := os.Stat(filePath)
	if err != nil || info.Size() > maxPDFBytes {
		return 0
	}
	data, err := os.ReadFile(filePath)
	if err != nil || !bytes.HasPrefix(data, []byte("%PDF")) {
		return 0
	}
	if count := pdfTreeCount(data); count > 0 {
		return count
	}
	inflated := inflatePDFStreams(data)
	if count := pdfTreeCount(inflated); count > 0 {
		return count
	}
	return len(pdfPageType.FindAllIndex(data, -1)) + len(pdfPageType.FindAllIndex(inflated, -1))
}

// pdfTreeCount returns the largest /Count among /Pages dictionaries, which is the root's total.
func pdfTreeCount(data []byte) int {
	best := 0
	for _, match := range pdfPagesType.FindAllIndex(data, -1) {
		dict := enclosingPDFDict(data, match[0])
		for _, count := range pdfCount.FindAllSubmatch(dict, -1) {
			if value, err := strconv.Atoi(string(count[1])); err == nil && value > best && value < 1_000_000 {
				best = value
			}
		}
	}
	return best
}

// enclosingPDFDict returns the << ... >> dictionary containing index, without nested dictionaries.
func enclosingPDFDict(data []byte, index int) []byte {
	start, depth := -1, 0
	for i := index; i > 0 && index-i < 8192; i-- {
		if data[i-1] == '>' && data[i] == '>' {
			depth++
			i--
		} else if data[i-1] == '<' && data[i] == '<' {
			if depth == 0 {
				start = i - 1
				break
			}
			depth--
			i--
		}
	}
	if start < 0 {
		return nil
	}
	depth = 0
	for i := start + 2; i+1 < len(data) && i-start < 16384; i++ {
		if data[i] == '<' && data[i+1] == '<' {
			depth++
			i++
		} else if data[i] == '>' && data[i+1] == '>' {
			if depth == 0 {
				return pdfStripNested(data[start+2 : i])
			}
			depth--
			i++
		}
	}
	return nil
}

// pdfStripNested drops nested dictionaries so an outline or resource /Count is not mistaken for pages.
func pdfStripNested(dict []byte) []byte {
	out := make([]byte, 0, len(dict))
	depth := 0
	for i := 0; i < len(dict); i++ {
		if i+1 < len(dict) && dict[i] == '<' && dict[i+1] == '<' {
			depth++
			i++
			continue
		}
		if i+1 < len(dict) && dict[i] == '>' && dict[i+1] == '>' {
			depth--
			i++
			continue
		}
		if depth == 0 {
			out = append(out, dict[i])
		}
	}
	return out
}

// inflatePDFStreams concatenates every zlib stream that decodes, up to a fixed budget.
func inflatePDFStreams(data []byte) []byte {
	var out bytes.Buffer
	for _, match := range pdfStreamOpen.FindAllIndex(data, -1) {
		if out.Len() >= maxPDFInflated {
			break
		}
		body := data[match[1]:]
		if end := bytes.Index(body, []byte("endstream")); end >= 0 {
			body = body[:end]
		}
		reader, err := zlib.NewReader(bytes.NewReader(body))
		if err != nil {
			continue
		}
		_, _ = io.Copy(&out, io.LimitReader(reader, int64(maxPDFInflated-out.Len())))
		reader.Close()
		out.WriteByte('\n')
	}
	return out.Bytes()
}
