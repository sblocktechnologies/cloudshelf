package server

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestGameCubeScanAndReplacement(t *testing.T) {
	for _, ext := range []string{".ciso", ".rvz", ".gcm", ".iso"} {
		t.Run(ext, func(t *testing.T) {
			root := t.TempDir()
			games := filepath.Join(root, "games")
			if err := os.MkdirAll(filepath.Join(games, "gc"), 0755); err != nil {
				t.Fatal(err)
			}
			path := filepath.Join(games, "gc", "Game"+ext)
			if err := os.WriteFile(path, []byte("disc-a"), 0644); err != nil {
				t.Fatal(err)
			}
			cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: games}}}
			db, err := openDatabase(cfg.Database)
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			app := &App{cfg: cfg, db: db}
			app.scanAll()
			item, err := app.itemByID(stableID("games", "gc/Game"+ext))
			if err != nil {
				t.Fatal(err)
			}
			if item.Media.Game == nil || item.Media.Game.PlatformName != "Nintendo GameCube" || item.Media.Game.Launch.Type != "dolphin" || item.Media.Game.Launch.SuggestedCore != "" || item.Media.Game.Launch.ContentFileID != item.Files[0].ID {
				t.Fatalf("wrong metadata: %+v", item)
			}
			oldHash := item.Files[0].SHA256
			info, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte("disc-b"), 0644); err != nil {
				t.Fatal(err)
			}
			if err := os.Chtimes(path, info.ModTime(), info.ModTime()); err != nil {
				t.Fatal(err)
			}
			app.scanAll()
			updated, err := app.itemByID(item.ID)
			if err != nil {
				t.Fatal(err)
			}
			if updated.Files[0].SHA256 == oldHash {
				t.Fatal("replacement with identical size/time was not rehashed")
			}
		})
	}
	launch, ok := pegasusLaunch("gc")
	if !ok || !strings.Contains(launch, "org.dolphinemu.dolphinemu.ui.main.MainActivity") || !strings.Contains(launch, "{file.documenturi}") {
		t.Fatalf("invalid Pegasus launcher: %s", launch)
	}
}
