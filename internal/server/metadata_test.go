package server

import (
	"archive/zip"
	"os"
	"path/filepath"
	"testing"
)

func writeTestZip(t *testing.T, entries map[string]string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "media.zip")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	writer := zip.NewWriter(file)
	for name, value := range entries {
		entry, err := writer.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = entry.Write([]byte(value)); err != nil {
			t.Fatal(err)
		}
	}
	if err = writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err = file.Close(); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestExtractComicInfo(t *testing.T) {
	path := writeTestZip(t, map[string]string{
		"ComicInfo.xml": `<ComicInfo><Title>Issue title</Title><Series>Paper Heroes</Series><Number>7.5</Number><Volume>2</Volume><Publisher>Cloud Press</Publisher><Year>2025</Year><Manga>YesAndRightToLeft</Manga><Genre>Adventure, Fantasy</Genre></ComicInfo>`,
		"001.jpg":       "one", "002.png": "two",
	})
	value := extractComicInfo(path)
	if value.Title != "Issue title" || value.Series != "Paper Heroes" || value.Number != 7.5 {
		t.Fatalf("unexpected common metadata: %#v", value)
	}
	comic := value.Media.Comic
	if comic == nil || comic.PageCount != 2 || comic.Volume != 2 || comic.ReadingDirection != "right-to-left" || len(comic.Genres) != 2 {
		t.Fatalf("unexpected comic metadata: %#v", comic)
	}
}

func TestExtractEPUBMetadata(t *testing.T) {
	path := writeTestZip(t, map[string]string{
		"META-INF/container.xml": `<container><rootfiles><rootfile full-path="OPS/content.opf"/></rootfiles></container>`,
		"OPS/content.opf":        `<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:title>The Collected Cloud</dc:title><dc:creator>Sam Reader</dc:creator><dc:publisher>Shelf House</dc:publisher><dc:language>en</dc:language><dc:identifier>9780000000000</dc:identifier><dc:subject>Essays</dc:subject><dc:description>A private library.</dc:description><meta name="calibre:series" content="Cloud Library"/><meta name="calibre:series_index" content="3"/></metadata></package>`,
	})
	value := extractEPUB(path)
	book := value.Media.Book
	if value.Title != "The Collected Cloud" || book == nil || book.Author != "Sam Reader" || book.Series != "Cloud Library" || book.Number != 3 || book.Language != "en" {
		t.Fatalf("unexpected EPUB metadata: %#v %#v", value, book)
	}
}

func TestSidecarOverridesEmbeddedMediaMetadata(t *testing.T) {
	base := MediaMetadata{Comic: &ComicMetadata{Publisher: "Embedded", Genres: []string{"Old"}}}
	got := mergeMediaMetadata("comic", base, sidecar{Publisher: "Sidecar", Language: "ja", ReadingDirection: "right-to-left", Genres: []string{"New"}}, "Series", 4)
	if got.Comic.Publisher != "Sidecar" || got.Comic.Series != "Series" || got.Comic.Number != 4 || got.Comic.Language != "ja" || got.Comic.Genres[0] != "New" {
		t.Fatalf("unexpected merge: %#v", got.Comic)
	}
}

func TestGameSidecarAddsContentLanguage(t *testing.T) {
	got := mergeMediaMetadata("game", MediaMetadata{}, sidecar{Language: "en"}, "", 0)
	if got.Game == nil || got.Game.Language != "en" {
		t.Fatalf("unexpected game metadata: %#v", got.Game)
	}
}

func TestISBNFromSkipsNonISBNIdentifiers(t *testing.T) {
	cases := []struct {
		identifiers []string
		want        string
	}{
		{[]string{"urn:uuid:6e647d07-6a2a-550c-b56d-aa286e1addc0"}, ""},
		{[]string{"urn:uuid:6e647d07-6a2a-550c-b56d-aa286e1addc0", "urn:isbn:9781524731663"}, "9781524731663"},
		{[]string{"978-0-8125-3635-5"}, "978-0-8125-3635-5"},
		{[]string{"ISBN 0812536355"}, "0812536355"},
		{[]string{"080442957X"}, "080442957X"},
		{[]string{"calibre:1234"}, ""},
		{nil, ""},
	}
	for _, c := range cases {
		if got := isbnFrom(c.identifiers); got != c.want {
			t.Errorf("isbnFrom(%q) = %q, want %q", c.identifiers, got, c.want)
		}
	}
}
