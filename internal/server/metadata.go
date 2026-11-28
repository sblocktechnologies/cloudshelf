package server

import (
	"archive/zip"
	"encoding/xml"
	"io"
	"path/filepath"
	"strconv"
	"strings"
)

type embeddedMetadata struct {
	Title         string
	Summary       string
	Description   string
	Series        string
	Number        float64
	Media         MediaMetadata
	embeddedCover bool
	lyrics        string // unsynchronized lyrics tag text of a music file
}

type comicInfoXML struct {
	Title     string `xml:"Title"`
	Series    string `xml:"Series"`
	Number    string `xml:"Number"`
	Volume    int    `xml:"Volume"`
	Summary   string `xml:"Summary"`
	Publisher string `xml:"Publisher"`
	Year      int    `xml:"Year"`
	PageCount int    `xml:"PageCount"`
	Manga     string `xml:"Manga"`
	Genre     string `xml:"Genre"`
}

type epubContainer struct {
	Rootfiles []struct {
		FullPath string `xml:"full-path,attr"`
	} `xml:"rootfiles>rootfile"`
}

type epubPackage struct {
	Metadata struct {
		Titles      []string `xml:"title"`
		Creators    []string `xml:"creator"`
		Publishers  []string `xml:"publisher"`
		Dates       []string `xml:"date"`
		Languages   []string `xml:"language"`
		Identifiers []string `xml:"identifier"`
		Subjects    []string `xml:"subject"`
		Description string   `xml:"description"`
		Metas       []struct {
			Name     string `xml:"name,attr"`
			Property string `xml:"property,attr"`
			Content  string `xml:"content,attr"`
			Value    string `xml:",chardata"`
		} `xml:"meta"`
	} `xml:"metadata"`
	Manifest []struct {
		ID   string `xml:"id,attr"`
		Href string `xml:"href,attr"`
	} `xml:"manifest>item"`
	Spine []struct {
		IDRef string `xml:"idref,attr"`
	} `xml:"spine>itemref"`
}

func extractEmbeddedMetadata(kind, path string) embeddedMetadata {
	ext := strings.ToLower(filepath.Ext(path))
	if kind == "comic" && ext == ".cbz" {
		return extractComicInfo(path)
	}
	if kind == "book" && ext == ".epub" {
		return extractEPUB(path)
	}
	if kind == "book" && ext == ".pdf" {
		if pages := pdfPageCount(path); pages > 0 {
			return embeddedMetadata{Media: MediaMetadata{Book: &BookMetadata{PageCount: pages}}}
		}
	}
	if kind == "music" {
		return extractMusicMetadata(path)
	}
	return embeddedMetadata{}
}

func extractComicInfo(path string) embeddedMetadata {
	reader, err := zip.OpenReader(path)
	if err != nil {
		return embeddedMetadata{}
	}
	defer reader.Close()
	var info comicInfoXML
	pages := 0
	for _, file := range reader.File {
		lower := strings.ToLower(file.Name)
		if isPageImage(lower) {
			pages++
		}
		if filepath.Base(lower) != "comicinfo.xml" {
			continue
		}
		stream, err := file.Open()
		if err == nil {
			_ = xml.NewDecoder(io.LimitReader(stream, 2<<20)).Decode(&info)
			stream.Close()
		}
	}
	if info.PageCount <= 0 {
		info.PageCount = pages
	}
	number, _ := strconv.ParseFloat(strings.TrimSpace(info.Number), 64)
	direction := "left-to-right"
	manga := strings.ToLower(strings.TrimSpace(info.Manga))
	if manga == "yes" || manga == "yesandrighttoleft" || strings.Contains(manga, "righttoleft") {
		direction = "right-to-left"
	}
	genres := splitTags(info.Genre)
	return embeddedMetadata{
		Title: info.Title, Summary: info.Summary, Description: info.Summary, Series: info.Series, Number: number,
		Media: MediaMetadata{Comic: &ComicMetadata{Series: info.Series, Number: number, Volume: info.Volume, Publisher: info.Publisher, Year: info.Year, PageCount: info.PageCount, ReadingDirection: direction, Genres: genres}},
	}
}

func extractEPUB(path string) embeddedMetadata {
	reader, err := zip.OpenReader(path)
	if err != nil {
		return embeddedMetadata{}
	}
	defer reader.Close()
	files := map[string]*zip.File{}
	for _, file := range reader.File {
		files[filepath.ToSlash(file.Name)] = file
	}
	opfPath := ""
	if container := files["META-INF/container.xml"]; container != nil {
		var value epubContainer
		if decodeZipXML(container, &value) == nil && len(value.Rootfiles) > 0 {
			opfPath = filepath.ToSlash(value.Rootfiles[0].FullPath)
		}
	}
	if opfPath == "" {
		for name := range files {
			if strings.HasSuffix(strings.ToLower(name), ".opf") {
				opfPath = name
				break
			}
		}
	}
	if opfPath == "" || files[opfPath] == nil {
		return embeddedMetadata{}
	}
	var pkg epubPackage
	if decodeZipXML(files[opfPath], &pkg) != nil {
		return embeddedMetadata{}
	}
	first := func(values []string) string {
		if len(values) > 0 {
			return strings.TrimSpace(values[0])
		}
		return ""
	}
	series, number := "", 0.0
	for _, meta := range pkg.Metadata.Metas {
		name := strings.ToLower(meta.Name + " " + meta.Property)
		value := strings.TrimSpace(meta.Content)
		if value == "" {
			value = strings.TrimSpace(meta.Value)
		}
		if strings.Contains(name, "series") && !strings.Contains(name, "index") {
			series = value
		}
		if strings.Contains(name, "series_index") || strings.Contains(name, "group-position") {
			number, _ = strconv.ParseFloat(value, 64)
		}
	}
	book := &BookMetadata{Author: first(pkg.Metadata.Creators), Series: series, Number: number, Publisher: first(pkg.Metadata.Publishers), Published: first(pkg.Metadata.Dates), Language: first(pkg.Metadata.Languages), ISBN: isbnFrom(pkg.Metadata.Identifiers), Genres: cleanTags(pkg.Metadata.Subjects), PageCount: epubPageEstimate(files, opfPath, pkg)}
	return embeddedMetadata{Title: first(pkg.Metadata.Titles), Summary: pkg.Metadata.Description, Description: pkg.Metadata.Description, Series: series, Number: number, Media: MediaMetadata{Book: book}}
}

func decodeZipXML(file *zip.File, target any) error {
	stream, err := file.Open()
	if err != nil {
		return err
	}
	defer stream.Close()
	return xml.NewDecoder(io.LimitReader(stream, 4<<20)).Decode(target)
}

func splitTags(value string) []string {
	return cleanTags(strings.FieldsFunc(value, func(r rune) bool { return r == ',' || r == ';' }))
}
func cleanTags(values []string) []string {
	result := []string{}
	seen := map[string]bool{}
	for _, value := range values {
		value = strings.TrimSpace(value)
		key := strings.ToLower(value)
		if value != "" && !seen[key] {
			seen[key] = true
			result = append(result, value)
		}
	}
	return result
}
func isPageImage(name string) bool {
	return strings.HasSuffix(name, ".jpg") || strings.HasSuffix(name, ".jpeg") || strings.HasSuffix(name, ".png") || strings.HasSuffix(name, ".webp") || strings.HasSuffix(name, ".gif")
}

// isbnFrom returns the first OPF identifier that is an ISBN-10 or ISBN-13, without any
// "urn:isbn:" prefix. Books without one (a UUID, a URL, a calibre ID) have no ISBN.
func isbnFrom(identifiers []string) string {
	for _, raw := range identifiers {
		value := strings.TrimSpace(raw)
		lower := strings.ToLower(value)
		for _, prefix := range []string{"urn:isbn:", "isbn:", "isbn"} {
			if strings.HasPrefix(lower, prefix) {
				value = strings.TrimSpace(value[len(prefix):])
				break
			}
		}
		digits := strings.NewReplacer("-", "", " ", "").Replace(strings.ToUpper(value))
		isDigits := func(text string) bool {
			for _, r := range text {
				if r < '0' || r > '9' {
					return false
				}
			}
			return text != ""
		}
		switch {
		case len(digits) == 13 && isDigits(digits) && (strings.HasPrefix(digits, "978") || strings.HasPrefix(digits, "979")):
			return value
		case len(digits) == 10 && isDigits(digits[:9]) && (isDigits(digits[9:]) || digits[9] == 'X'):
			return value
		}
	}
	return ""
}
