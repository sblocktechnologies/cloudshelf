package server

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestConfigNotebookValidationAndAtomicPersistence(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "config.json")
	original := `{"database":"` + filepath.Join(root, "catalog.db") + `","libraries":[{"id":"notes","name":"Notes","type":"notebook"}]}`
	if err := os.WriteFile(path, []byte(original), 0o644); err != nil {
		t.Fatal(err)
	}
	cfg, err := LoadConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.sourcePath != path || cfg.Libraries[0].Path != "" {
		t.Fatalf("loaded config=%+v source=%q", cfg, cfg.sourcePath)
	}
	cfg.Libraries = append(cfg.Libraries, LibraryConfig{ID: "books", Name: "Books", Type: "book", Path: filepath.Join(root, "books")})
	if err := saveConfig(cfg); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Fatalf("config mode=%o", info.Mode().Perm())
	}
	var persisted Config
	data, _ := os.ReadFile(path)
	if err := json.Unmarshal(data, &persisted); err != nil || len(persisted.Libraries) != 2 {
		t.Fatalf("persisted config=%s err=%v", data, err)
	}
	if matches, _ := filepath.Glob(filepath.Join(root, ".cloudshelf-config-*")); len(matches) != 0 {
		t.Fatalf("temporary files remain: %v", matches)
	}
}

func TestAdminPasswordFileMustBeOwnerOnly(t *testing.T) {
	root := t.TempDir()
	password := filepath.Join(root, "password")
	if err := os.WriteFile(password, []byte("long enough password"), 0o644); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), AdminPasswordFile: password}
	app, err := New(cfg)
	if err == nil {
		app.Close()
		t.Fatal("expected permissive password file to be rejected")
	}
}

func TestConfigAcceptsAnimeAndValidatesVideoTools(t *testing.T) {
	root := t.TempDir()
	ffmpeg := filepath.Join(root, "ffmpeg")
	ffprobe := filepath.Join(root, "ffprobe")
	if err := os.WriteFile(ffmpeg, []byte("tool"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(ffprobe, []byte("tool"), 0o700); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "db.sqlite"), FFmpegPath: ffmpeg, FFprobePath: ffprobe, TranscodeCache: filepath.Join(root, "cache"), Libraries: []LibraryConfig{{ID: "anime", Name: "Anime", Type: "anime", Path: filepath.Join(root, "anime")}}}
	if err := normalizeAndValidateConfig(&cfg); err != nil {
		t.Fatal(err)
	}
	if cfg.TranscodeMaxConcurrent != 1 || cfg.TranscodeCacheMaxBytes < 256<<20 {
		t.Fatalf("defaults=%+v", cfg)
	}
	cfg.FFmpegPath = "relative.exe"
	if err := normalizeAndValidateConfig(&cfg); err == nil {
		t.Fatal("expected relative FFmpeg path rejection")
	}
}

func TestConfigRejectsPathShapeByLibraryType(t *testing.T) {
	for name, lib := range map[string]LibraryConfig{
		"notebook path":   {ID: "notes", Name: "Notes", Type: "notebook", Path: "/tmp/notes"},
		"scanner no path": {ID: "books", Name: "Books", Type: "book"},
	} {
		t.Run(name, func(t *testing.T) {
			cfg := Config{Database: filepath.Join(t.TempDir(), "db.sqlite"), Libraries: []LibraryConfig{lib}}
			if err := normalizeAndValidateConfig(&cfg); err == nil {
				t.Fatal("expected validation error")
			}
		})
	}
}
