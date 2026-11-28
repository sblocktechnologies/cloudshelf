package server

import (
	"os"
	"path/filepath"
	"testing"
)

func TestComicSourceWindowsExcludesOpenWriters(t *testing.T) {
	path := filepath.Join(t.TempDir(), "book.cbz")
	if err := os.WriteFile(path, []byte("source"), 0600); err != nil {
		t.Fatal(err)
	}
	writer, err := os.OpenFile(path, os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	if reader, err := openComicSource(path); err == nil {
		reader.Close()
		writer.Close()
		t.Fatal("accepted pending writer")
	}
	writer.Close()
	reader, err := openComicSource(path)
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	if writer, err := os.OpenFile(path, os.O_WRONLY, 0600); err == nil {
		writer.Close()
		t.Fatal("writer can change source during validation")
	}
}
