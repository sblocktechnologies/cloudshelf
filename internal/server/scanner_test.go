package server

import (
	"archive/zip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPackageSidecarIsMediaAgnosticAndBindsToCatalogIdentity(t *testing.T) {
	root := t.TempDir()
	media := filepath.Join(root, "Album", "track.flac")
	if err := os.MkdirAll(filepath.Dir(media), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(media, []byte("audio"), 0644); err != nil {
		t.Fatal(err)
	}
	packageJSON := `{"format":"CD_JEWEL_CASE","widthMm":142,"heightMm":125,"depthMm":10.4,"material":"CLEAR_PLASTIC"}`
	if err := os.WriteFile(filepath.Join(root, "Album", "package.json"), []byte(packageJSON), 0644); err != nil {
		t.Fatal(err)
	}
	item := Item{ID: "track", LibraryID: "music", Type: "music", Path: media,
		Media: MediaMetadata{Music: &MusicMetadata{AlbumID: "album-id"}}}
	record := discoverPackageRecord(item)
	if record == nil {
		t.Fatal("package sidecar not found")
	}
	if record.EditionIdentity != "music:album-id" || record.Format != "CD_JEWEL_CASE" || record.Material != "CLEAR_PLASTIC" {
		t.Fatalf("unexpected package record: %+v", record)
	}
	if record.Front.Right != 1 || record.Spine.Bottom != 1 || record.Version != 1 {
		t.Fatalf("package defaults not populated: %+v", record)
	}
}

func TestCueReferencesRemainRelativeAndOrdered(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "psx", "Disc", "Disc.cue")
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("FILE \"Track 01.bin\" BINARY\n  TRACK 01 MODE2/2352\nFILE \"Track 02.bin\" BINARY\n"), 0644); err != nil {
		t.Fatal(err)
	}
	item := Item{Path: path, RelativePath: "psx/Disc/Disc.cue"}
	paths, err := cueReferencedPaths(item)
	if err != nil {
		t.Fatal(err)
	}
	if len(paths) != 2 || paths[0] != "psx/Disc/Track 01.bin" || paths[1] != "psx/Disc/Track 02.bin" {
		t.Fatalf("paths=%q", paths)
	}
}

func TestCueRejectsTraversal(t *testing.T) {
	path := filepath.Join(t.TempDir(), "bad.cue")
	if err := os.WriteFile(path, []byte("FILE \"../outside.bin\" BINARY\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := cueReferencedPaths(Item{Path: path, RelativePath: "psx/bad.cue"}); err == nil {
		t.Fatal("expected unsafe reference error")
	}
}

func TestIncompleteCueSetIsNotCataloged(t *testing.T) {
	root := t.TempDir()
	games := filepath.Join(root, "games")
	disc := filepath.Join(games, "psx", "Disc")
	if err := os.MkdirAll(disc, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(disc, "Disc.cue"), []byte("FILE \"Present.bin\" BINARY\nFILE \"Missing.bin\" BINARY\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(disc, "Present.bin"), []byte("data"), 0644); err != nil {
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
	var count int
	if err := db.QueryRow("SELECT count(*) FROM items").Scan(&count); err != nil || count != 0 {
		t.Fatalf("incomplete CUE produced %d items, err=%v", count, err)
	}
}

func TestScanPS2ISOUsesPlayLaunchMetadata(t *testing.T) {
	root := t.TempDir()
	games := filepath.Join(root, "games")
	if err := os.MkdirAll(filepath.Join(games, "ps2"), 0755); err != nil {
		t.Fatal(err)
	}
	iso := filepath.Join(games, "ps2", "Game.iso")
	if err := os.WriteFile(iso, []byte("iso-data"), 0644); err != nil {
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

	item, err := app.itemByID(stableID("games", "ps2/Game.iso"))
	if err != nil {
		t.Fatal(err)
	}
	if item.Platform != "ps2" || item.Media.Game == nil || item.Media.Game.PlatformName != "PlayStation 2" {
		t.Fatalf("PS2 metadata=%+v platform=%q", item.Media.Game, item.Platform)
	}
	launch := item.Media.Game.Launch
	if launch.Type != "play" || launch.ContentFileID != item.Files[0].ID || launch.SuggestedCore != "" {
		t.Fatalf("PS2 launch=%+v", launch)
	}
	if item.MediaType == "" || item.Size != int64(len("iso-data")) {
		t.Fatalf("PS2 file mediaType=%q size=%d", item.MediaType, item.Size)
	}
}

func TestRescanRehashesReplacedISOWithSameSizeAndMTime(t *testing.T) {
	root := t.TempDir()
	games := filepath.Join(root, "games")
	if err := os.MkdirAll(filepath.Join(games, "ps2"), 0755); err != nil {
		t.Fatal(err)
	}
	iso := filepath.Join(games, "ps2", "Game.iso")
	mtime := time.Unix(1_700_000_000, 0)
	if err := os.WriteFile(iso, []byte("first-iso"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(iso, mtime, mtime); err != nil {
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
	first, err := app.itemByID(stableID("games", "ps2/Game.iso"))
	if err != nil {
		t.Fatal(err)
	}

	if err := os.WriteFile(iso, []byte("other-iso"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(iso, mtime, mtime); err != nil {
		t.Fatal(err)
	}
	app.scanAll()
	second, err := app.itemByID(first.ID)
	if err != nil {
		t.Fatal(err)
	}
	if first.Size != second.Size || first.MTime != second.MTime || first.SHA256 == second.SHA256 {
		t.Fatalf("ISO revision first=%+v second=%+v", first.Files[0], second.Files[0])
	}
}

func TestUnchangedISOReusesDigestAfterInitialScan(t *testing.T) {
	root := t.TempDir()
	games := filepath.Join(root, "games")
	if err := os.MkdirAll(filepath.Join(games, "ps2"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(games, "ps2", "Game.iso"), []byte("iso-data"), 0644); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: games}}}
	db, err := openDatabase(cfg.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	original := hashFileForScan
	defer func() { hashFileForScan = original }()
	hashCount := 0
	hashFileForScan = func(path string) (string, error) {
		hashCount++
		return hashFile(path)
	}

	app := &App{cfg: cfg, db: db}
	app.scanAll()
	app.scanAll()
	if hashCount != 1 {
		t.Fatalf("unchanged ISO hashed %d times", hashCount)
	}
	// A restart starts with empty in-memory caches; the stored fingerprint still applies.
	restarted := &App{cfg: cfg, db: db}
	restarted.scanAll()
	if hashCount != 1 {
		t.Fatalf("unchanged ISO rehashed after a restart: %d hashes", hashCount)
	}
	if err := os.WriteFile(filepath.Join(games, "ps2", "Game.iso"), []byte("iso-DATA"), 0644); err != nil {
		t.Fatal(err)
	}
	restarted.scanAll()
	if hashCount != 2 {
		t.Fatalf("rewritten ISO was not rehashed: %d hashes", hashCount)
	}
}

func TestExistingGameLaunchMetadataRemainsRetroArch(t *testing.T) {
	metadata := gameMetadata("gba", "rom")
	if metadata.PlatformName != "Game Boy Advance" || metadata.Launch.Type != "retroarch" || metadata.Launch.ContentFileID != "rom" || metadata.Launch.SuggestedCore != "mgba_libretro_android.so" {
		t.Fatalf("GBA metadata=%+v", metadata)
	}
}

func TestRegionalAndDSGameLaunchMetadata(t *testing.T) {
	sfc := gameMetadata("sfc", "sfc-rom")
	if sfc.PlatformName != "スーパーファミコン" || sfc.Launch.SuggestedCore != "snes9x_libretro_android.so" {
		t.Fatalf("SFC metadata=%+v", sfc)
	}
	nds := gameMetadata("nds", "nds-rom")
	if nds.PlatformName != "Nintendo DS" || nds.Launch.SuggestedCore != "melonds_libretro_android.so" {
		t.Fatalf("NDS metadata=%+v", nds)
	}
	if got := localizedPlatformName("nds", "ja"); got != "ニンテンドーDS" {
		t.Fatalf("Japanese NDS platform name=%q", got)
	}
	if got := localizedPlatformName("nds", "en"); got != "Nintendo DS" {
		t.Fatalf("English NDS platform name=%q", got)
	}
}

func TestScanGamesAndComics(t *testing.T) {
	root := t.TempDir()
	games := filepath.Join(root, "games")
	comics := filepath.Join(root, "comics")
	if err := os.MkdirAll(filepath.Join(games, "gba"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(comics, 0755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(games, "gba", "Game.gba"), []byte("rom"), 0644)
	if err := os.MkdirAll(filepath.Join(games, "gba", "media", "boxFront"), 0755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(games, "gba", "media", "boxFront", "Game.png"), []byte("cover"), 0644)
	if err := os.MkdirAll(filepath.Join(games, "gba", "media", "boxSpine"), 0755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(games, "gba", "media", "boxSpine", "Game.png"), []byte("spine"), 0644)
	psx := filepath.Join(games, "psx", "Disc")
	if err := os.MkdirAll(psx, 0755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(psx, "Disc.cue"), []byte("FILE \"Disc.bin\" BINARY\n"), 0644)
	os.WriteFile(filepath.Join(psx, "Disc.bin"), []byte("disc-data"), 0644)
	cbzPath := filepath.Join(comics, "Series 01.cbz")
	file, err := os.Create(cbzPath)
	if err != nil {
		t.Fatal(err)
	}
	zw := zip.NewWriter(file)
	page, _ := zw.Create("001.png")
	page.Write([]byte("image"))
	zw.Close()
	file.Close()
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: games}, {ID: "comics", Name: "Comics", Type: "comic", Path: comics}}}
	db, err := openDatabase(cfg.Database)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app := &App{cfg: cfg, db: db}
	app.scanAll()
	var count int
	if err := db.QueryRow("SELECT count(*) FROM items").Scan(&count); err != nil || count != 3 {
		t.Fatalf("count=%d err=%v", count, err)
	}
	var platform, hash string
	if err := db.QueryRow("SELECT i.platform,f.sha256 FROM items i JOIN item_files f ON f.item_id=i.id WHERE i.type='game' AND i.platform='gba'").Scan(&platform, &hash); err != nil {
		t.Fatal(err)
	}
	if platform != "gba" || len(hash) != 64 {
		t.Fatalf("platform=%q hash=%q", platform, hash)
	}
	var gameID string
	if err := db.QueryRow("SELECT id FROM items WHERE platform='gba'").Scan(&gameID); err != nil {
		t.Fatal(err)
	}
	gameItem, err := app.itemByID(gameID)
	if err != nil {
		t.Fatal(err)
	}
	if covers := gameItem.Assets["cover"]; len(covers) != 1 || !strings.HasPrefix(covers[0], "/api/v1/items/"+gameID+"/assets/cover/0?artworkRevision=") {
		t.Fatalf("canonical game covers=%q", covers)
	}
	if spines := gameItem.Assets["spine"]; len(spines) != 1 || !strings.HasPrefix(spines[0], "/api/v1/items/"+gameID+"/assets/spine/0?artworkRevision=") {
		t.Fatalf("canonical game spines=%q", spines)
	}
	var groupedFiles int
	if err := db.QueryRow("SELECT count(*) FROM item_files f JOIN items i ON i.id=f.item_id WHERE i.platform='psx'").Scan(&groupedFiles); err != nil || groupedFiles != 2 {
		t.Fatalf("PSX files=%d err=%v", groupedFiles, err)
	}
	var comicID string
	if err := db.QueryRow("SELECT id FROM items WHERE type='comic'").Scan(&comicID); err != nil {
		t.Fatal(err)
	}
	item, err := app.itemByID(comicID)
	if err != nil {
		t.Fatal(err)
	}
	if item.Media.Comic == nil || item.Media.Comic.PageCount != 1 {
		t.Fatalf("comic metadata=%#v", item.Media.Comic)
	}
	if covers := item.Assets["cover"]; len(covers) != 1 || covers[0] != versionedArtworkURL("/api/v1/items/"+comicID+"/pages/0", comicArtworkRevision(item)) {
		t.Fatalf("comic covers=%q", covers)
	}
	zr, pages, err := comicPages(item)
	if err != nil {
		t.Fatal(err)
	}
	defer zr.Close()
	if len(pages) != 1 {
		t.Fatalf("pages=%d", len(pages))
	}
}
