package server

import (
	"database/sql"
	"os"
	"path/filepath"
	"testing"
	"time"

	_ "modernc.org/sqlite"
)

func scannedItemAddedAt(t *testing.T, app *App, id string) string {
	t.Helper()
	item, err := app.itemByID(id)
	if err != nil {
		t.Fatal(err)
	}
	return item.AddedAt
}

func TestScanRecordsWhenItemsWereAdded(t *testing.T) {
	root := t.TempDir()
	games := filepath.Join(root, "games", "gba")
	if err := os.MkdirAll(games, 0755); err != nil {
		t.Fatal(err)
	}
	old := filepath.Join(games, "Old.gba")
	if err := os.WriteFile(old, []byte("old"), 0644); err != nil {
		t.Fatal(err)
	}
	oldTime := time.Date(2024, 3, 4, 5, 6, 7, 0, time.UTC)
	if err := os.Chtimes(old, oldTime, oldTime); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: filepath.Join(root, "games")}}}
	db, err := openDatabase(cfg.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := &App{cfg: cfg, db: db}
	app.scanAll()

	oldID := stableID("games", "gba/Old.gba")
	// The first scan of a library imports an existing collection, so file times order it.
	if got := scannedItemAddedAt(t, app, oldID); got != "2024-03-04T05:06:07Z" {
		t.Fatalf("initial import addedAt=%q", got)
	}

	// A file found by a later scan was added now, whatever its modification time says.
	newer := filepath.Join(games, "New.gba")
	if err := os.WriteFile(newer, []byte("new"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(newer, oldTime, oldTime); err != nil {
		t.Fatal(err)
	}
	before := time.Now().Add(-time.Second)
	app.scanAll()
	added, err := time.Parse(time.RFC3339, scannedItemAddedAt(t, app, stableID("games", "gba/New.gba")))
	if err != nil || added.Before(before.Truncate(time.Second)) || added.After(time.Now().Add(time.Second)) {
		t.Fatalf("new item addedAt=%v err=%v", added, err)
	}

	// Rescanning a modified file keeps its original added time.
	if err := os.WriteFile(old, []byte("changed"), 0644); err != nil {
		t.Fatal(err)
	}
	app.scanAll()
	if got := scannedItemAddedAt(t, app, oldID); got != "2024-03-04T05:06:07Z" {
		t.Fatalf("rescanned addedAt=%q", got)
	}
}

func TestSchema9BackfillsAddedAtFromPrimaryFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "catalog.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	future := time.Now().Add(48 * time.Hour).Unix()
	_, err = db.Exec(schemaV3+`
INSERT INTO items(id,library_id,type,title,sort_title,summary,description,series,number,platform,assets_json,metadata_json,scan_id)
 VALUES('a','games','game','A','A','','','',0,'gba','{}','{}','s'),('b','games','game','B','B','','','',0,'gba','{}','{}','s');
INSERT INTO item_files(id,item_id,role,ordinal,relative_path,path,media_type,size,mtime,sha256) VALUES
 ('a0','a','primary',0,'a.cue','/a.cue','x',1,1700000000,'h'),('a1','a','disc-data',1,'a.bin','/a.bin','x',1,1600000000,'h'),
 ('b0','b','primary',0,'b.gba','/b.gba','x',1,?,'h');
PRAGMA user_version=8;`, future)
	if err != nil {
		t.Fatal(err)
	}
	db.Close()

	db, err = openDatabase(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var a, b int64
	if err := db.QueryRow("SELECT added_at FROM items WHERE id='a'").Scan(&a); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow("SELECT added_at FROM items WHERE id='b'").Scan(&b); err != nil {
		t.Fatal(err)
	}
	if a != 1700000000 {
		t.Fatalf("primary mtime backfill=%d", a)
	}
	if b <= 0 || b > time.Now().Unix()+1 {
		t.Fatalf("future mtime was not clamped: %d", b)
	}
	// Reopening an already migrated database leaves the values alone.
	db.Close()
	db, err = openDatabase(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow("SELECT added_at FROM items WHERE id='a'").Scan(&a); err != nil || a != 1700000000 {
		t.Fatalf("after reopen added_at=%d err=%v", a, err)
	}
}

func TestNotebookAddedAtIsCreationTime(t *testing.T) {
	item := notebookItem(notebookRecord{ID: "n", LibraryID: "notes", Title: "N", CreatedAt: "2026-01-02T03:04:05.123Z"})
	if item.AddedAt != "2026-01-02T03:04:05Z" {
		t.Fatalf("notebook addedAt=%q", item.AddedAt)
	}
}
