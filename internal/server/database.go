package server

import (
	"database/sql"
	"fmt"
	"os"
	"path/filepath"

	_ "modernc.org/sqlite"
)

const databaseSchemaVersion = 9

const schemaV3 = `
CREATE TABLE IF NOT EXISTS items (
 id TEXT PRIMARY KEY, library_id TEXT NOT NULL, type TEXT NOT NULL,
 title TEXT NOT NULL, sort_title TEXT NOT NULL, summary TEXT NOT NULL,
 description TEXT NOT NULL, series TEXT NOT NULL, number REAL NOT NULL,
 platform TEXT NOT NULL, assets_json TEXT NOT NULL, metadata_json TEXT NOT NULL DEFAULT '{}', scan_id TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_items_library ON items(library_id, sort_title);
CREATE TABLE IF NOT EXISTS item_files (
 id TEXT PRIMARY KEY, item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
 role TEXT NOT NULL, ordinal INTEGER NOT NULL, relative_path TEXT NOT NULL,
 path TEXT NOT NULL, media_type TEXT NOT NULL, size INTEGER NOT NULL,
 mtime INTEGER NOT NULL, sha256 TEXT NOT NULL,
 UNIQUE(item_id, ordinal), UNIQUE(item_id, relative_path)
);
CREATE INDEX IF NOT EXISTS idx_item_files_item ON item_files(item_id, ordinal);
`

// schemaFileFingerprints keeps the scanner's change fingerprints across restarts, so a
// restart does not rehash every tracked file. The table is additive and older releases
// ignore it, so it does not need a schema version of its own.
const schemaFileFingerprints = `
CREATE TABLE IF NOT EXISTS file_fingerprints (
 library_id TEXT NOT NULL, relative_path TEXT NOT NULL, fingerprint TEXT NOT NULL,
 PRIMARY KEY(library_id, relative_path)
);
`

// schemaFileMetadata keeps music tags and durations and book lengths across restarts; reading
// them walks whole files. Rows carry the extractor version, and like file_fingerprints the
// table is additive.
const schemaFileMetadata = `
CREATE TABLE IF NOT EXISTS file_metadata (
 cache_key TEXT PRIMARY KEY, library_id TEXT NOT NULL, version INTEGER NOT NULL, value_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_file_metadata_library ON file_metadata(library_id);
`

const schemaV4 = `
CREATE TABLE IF NOT EXISTS authored_notebooks (
 id TEXT PRIMARY KEY,
 library_id TEXT NOT NULL,
 title TEXT NOT NULL,
 description TEXT NOT NULL,
 cover_color TEXT NOT NULL,
 cover_style TEXT NOT NULL,
 cover_image_path TEXT NOT NULL,
 binding_style TEXT NOT NULL,
 page_width_mm REAL NOT NULL,
 page_height_mm REAL NOT NULL,
 paper_style TEXT NOT NULL,
 line_spacing_mm REAL NOT NULL,
 page_count INTEGER NOT NULL,
 revision INTEGER NOT NULL,
 created_at TEXT NOT NULL,
 updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_authored_notebooks_library ON authored_notebooks(library_id, title);
CREATE TABLE IF NOT EXISTS notebook_pages (
 notebook_id TEXT NOT NULL REFERENCES authored_notebooks(id) ON DELETE CASCADE,
 page_index INTEGER NOT NULL,
 strokes_json TEXT NOT NULL,
 revision INTEGER NOT NULL,
 created_at TEXT NOT NULL,
 updated_at TEXT NOT NULL,
 PRIMARY KEY(notebook_id, page_index)
);
`

const schemaV7 = `
CREATE TABLE IF NOT EXISTS activity_sessions (
 id TEXT PRIMARY KEY,
 item_id TEXT NOT NULL,
 item_title TEXT NOT NULL,
 item_cover_url TEXT NOT NULL,
 kind TEXT NOT NULL,
 started_at TEXT NOT NULL,
 ended_at TEXT NOT NULL,
 timezone_offset_minutes INTEGER NOT NULL,
 active_seconds INTEGER NOT NULL,
 source TEXT NOT NULL,
 device_id TEXT NOT NULL,
 note TEXT NOT NULL,
 created_at TEXT NOT NULL,
 updated_at TEXT NOT NULL,
 deleted_at TEXT,
 revision INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_activity_sessions_started ON activity_sessions(started_at DESC, id);
CREATE INDEX IF NOT EXISTS idx_activity_sessions_item ON activity_sessions(item_id, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_activity_sessions_updated ON activity_sessions(updated_at, id);
`

// schemaV8 stores book annotations anchored to shared-tokenizer word ordinals. Like activity
// sessions they keep no foreign key to the catalog, so removing an edition keeps its notes.
const schemaV8 = `
CREATE TABLE IF NOT EXISTS book_annotations (
 id TEXT PRIMARY KEY,
 item_id TEXT NOT NULL,
 content_sha256 TEXT NOT NULL,
 chapter_href TEXT NOT NULL,
 start_token INTEGER NOT NULL,
 end_token INTEGER NOT NULL,
 quote TEXT NOT NULL,
 color TEXT NOT NULL,
 note TEXT NOT NULL,
 device_id TEXT NOT NULL,
 created_at TEXT NOT NULL,
 updated_at TEXT NOT NULL,
 deleted_at TEXT,
 revision INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_book_annotations_item ON book_annotations(item_id, chapter_href, start_token);
`

const schemaV6 = `
CREATE TABLE IF NOT EXISTS video_watch_state (
 item_id TEXT PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
 file_sha256 TEXT NOT NULL, position_seconds REAL NOT NULL, duration_seconds REAL NOT NULL,
 completed INTEGER NOT NULL, revision INTEGER NOT NULL, updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_video_watch_state_updated ON video_watch_state(updated_at DESC, item_id);
CREATE TABLE IF NOT EXISTS video_watch_history (
 item_id TEXT PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
 watched_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_video_watch_history_recent ON video_watch_history(watched_at DESC, item_id);
CREATE TABLE IF NOT EXISTS video_series_favorites (
 series_id TEXT PRIMARY KEY, created_at TEXT NOT NULL
);
`

const schemaV5 = `
CREATE TABLE IF NOT EXISTS music_favorites (
 item_id TEXT PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
 created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS music_playlists (
 id TEXT PRIMARY KEY,
 name TEXT NOT NULL,
 created_at TEXT NOT NULL,
 updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS music_playlist_tracks (
 playlist_id TEXT NOT NULL REFERENCES music_playlists(id) ON DELETE CASCADE,
 item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
 position INTEGER NOT NULL,
 PRIMARY KEY(playlist_id, item_id),
 UNIQUE(playlist_id, position)
);
CREATE INDEX IF NOT EXISTS idx_music_playlist_tracks_order ON music_playlist_tracks(playlist_id, position);
CREATE TABLE IF NOT EXISTS music_play_history (
 id INTEGER PRIMARY KEY AUTOINCREMENT,
 item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
 played_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_music_play_history_recent ON music_play_history(played_at DESC, id DESC);
`

func openDatabase(path string) (*sql.DB, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	// SQLite PRAGMAs are connection-local; one connection keeps foreign-key
	// enforcement and busy timeout consistent for this small personal catalog.
	db.SetMaxOpenConns(1)
	if _, err = db.Exec("PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000; PRAGMA foreign_keys=ON;"); err != nil {
		db.Close()
		return nil, fmt.Errorf("configure database: %w", err)
	}
	if err = migrateDatabase(db); err != nil {
		db.Close()
		return nil, fmt.Errorf("initialize database: %w", err)
	}
	return db, nil
}

func migrateDatabase(db *sql.DB) error {
	var version int
	if err := db.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version > databaseSchemaVersion {
		return fmt.Errorf("database schema %d is newer than supported schema %d", version, databaseSchemaVersion)
	}

	var legacy, itemsExist, hasMetadata, hasAddedAt bool
	rows, err := db.Query("PRAGMA table_info(items)")
	if err != nil {
		return err
	}
	for rows.Next() {
		itemsExist = true
		var cid, notNull, pk int
		var name, kind string
		var defaultValue any
		if err := rows.Scan(&cid, &name, &kind, &notNull, &defaultValue, &pk); err != nil {
			rows.Close()
			return err
		}
		if name == "relative_path" {
			legacy = true
		}
		if name == "metadata_json" {
			hasMetadata = true
		}
		if name == "added_at" {
			hasAddedAt = true
		}
	}
	rows.Close()

	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if legacy {
		if _, err = tx.Exec("DROP INDEX IF EXISTS idx_items_library; ALTER TABLE items RENAME TO items_legacy;"); err != nil {
			return err
		}
	}
	if _, err = tx.Exec(schemaV3); err != nil {
		return err
	}
	if legacy {
		if _, err = tx.Exec(`
INSERT INTO items(id,library_id,type,title,sort_title,summary,description,series,number,platform,assets_json,metadata_json,scan_id)
 SELECT id,library_id,type,title,sort_title,summary,description,series,number,platform,assets_json,'{}',scan_id FROM items_legacy;
INSERT INTO item_files(id,item_id,role,ordinal,relative_path,path,media_type,size,mtime,sha256)
 SELECT id,id,'primary',0,relative_path,path,media_type,size,mtime,sha256 FROM items_legacy;
DROP TABLE items_legacy;`); err != nil {
			return err
		}
	}
	if itemsExist && !legacy && !hasMetadata {
		if _, err = tx.Exec("ALTER TABLE items ADD COLUMN metadata_json TEXT NOT NULL DEFAULT '{}'"); err != nil {
			return err
		}
	}
	if legacy || !hasAddedAt {
		// Schema 9 records when each item entered the catalog. Existing items predate the
		// column, so their primary file's modification time is the best available estimate.
		if _, err = tx.Exec(`ALTER TABLE items ADD COLUMN added_at INTEGER NOT NULL DEFAULT 0;
UPDATE items SET added_at=COALESCE((SELECT MIN(f.mtime) FROM item_files f WHERE f.item_id=items.id AND f.role='primary'),
 (SELECT MIN(f.mtime) FROM item_files f WHERE f.item_id=items.id), 0) WHERE added_at=0;
UPDATE items SET added_at=CAST(strftime('%s','now') AS INTEGER) WHERE added_at>CAST(strftime('%s','now') AS INTEGER);`); err != nil {
			return err
		}
	}
	if _, err = tx.Exec(schemaV4); err != nil {
		return err
	}
	if _, err = tx.Exec(schemaV5); err != nil {
		return err
	}
	if _, err = tx.Exec(schemaV6); err != nil {
		return err
	}
	if _, err = tx.Exec(schemaV7); err != nil {
		return err
	}
	if _, err = tx.Exec(schemaV8); err != nil {
		return err
	}
	if _, err = tx.Exec(schemaFileFingerprints); err != nil {
		return err
	}
	if _, err = tx.Exec(schemaFileMetadata); err != nil {
		return err
	}
	if _, err = tx.Exec(fmt.Sprintf("PRAGMA user_version=%d", databaseSchemaVersion)); err != nil {
		return err
	}
	return tx.Commit()
}
