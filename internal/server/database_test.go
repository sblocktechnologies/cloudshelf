package server

import (
	"database/sql"
	"path/filepath"
	"testing"

	_ "modernc.org/sqlite"
)

func TestLegacyDatabaseMigrationPreservesStableItem(t *testing.T) {
	path := filepath.Join(t.TempDir(), "catalog.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE items (
 id TEXT PRIMARY KEY, library_id TEXT NOT NULL, type TEXT NOT NULL,
 title TEXT NOT NULL, sort_title TEXT NOT NULL, summary TEXT NOT NULL,
 description TEXT NOT NULL, series TEXT NOT NULL, number REAL NOT NULL,
 platform TEXT NOT NULL, relative_path TEXT NOT NULL, path TEXT NOT NULL,
 media_type TEXT NOT NULL, size INTEGER NOT NULL, mtime INTEGER NOT NULL,
 sha256 TEXT NOT NULL, assets_json TEXT NOT NULL, scan_id TEXT NOT NULL);
INSERT INTO items VALUES('stable','games','game','Game','Game','','','',0,'gba','gba/Game.gba','/roms/gba/Game.gba','application/octet-stream',3,10,'abc','{}','scan');`)
	if err != nil {
		t.Fatal(err)
	}
	db.Close()

	db, err = openDatabase(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var itemID, fileID, role string
	if err := db.QueryRow("SELECT i.id,f.id,f.role FROM items i JOIN item_files f ON f.item_id=i.id").Scan(&itemID, &fileID, &role); err != nil {
		t.Fatal(err)
	}
	if itemID != "stable" || fileID != "stable" || role != "primary" {
		t.Fatalf("item=%q file=%q role=%q", itemID, fileID, role)
	}
	var version int
	if err := db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != databaseSchemaVersion {
		t.Fatalf("schema version=%d err=%v", version, err)
	}
	for _, table := range []string{"authored_notebooks", "notebook_pages", "music_favorites", "music_playlists", "music_playlist_tracks", "music_play_history", "activity_sessions"} {
		var name string
		if err := db.QueryRow("SELECT name FROM sqlite_master WHERE type='table' AND name=?", table).Scan(&name); err != nil {
			t.Fatalf("missing v4 table %s: %v", table, err)
		}
	}
}
