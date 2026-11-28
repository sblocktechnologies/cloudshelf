package server

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"hash/crc32"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func testApp(t *testing.T) (*App, Item, Item) {
	t.Helper()
	root := t.TempDir()
	games := filepath.Join(root, "games")
	comics := filepath.Join(root, "comics")
	if err := os.MkdirAll(filepath.Join(games, "gba"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(comics, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(games, "gba", "Game.gba"), []byte("rom-data"), 0644); err != nil {
		t.Fatal(err)
	}
	file, err := os.Create(filepath.Join(comics, "Book.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	writer := zip.NewWriter(file)
	for _, name := range []string{"010.png", "002.png", "001.png"} {
		// Stored, not deflated: tests edit page bytes in place, and how
		// deflate encodes a short page differs between Go releases.
		page, createErr := writer.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Store})
		if createErr != nil {
			t.Fatal(createErr)
		}
		if _, writeErr := page.Write([]byte(name)); writeErr != nil {
			t.Fatal(writeErr)
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Token: "secret", Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: games}, {ID: "comics", Name: "Comics", Type: "comic", Path: comics}}}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	game, err := app.itemByID(stableID("games", "gba/Game.gba"))
	if err != nil {
		t.Fatal(err)
	}
	comic, err := app.itemByID(stableID("comics", "Book.cbz"))
	if err != nil {
		t.Fatal(err)
	}
	return app, game, comic
}

func TestMediaEditionQueriesAndConditionalAudioRequestsRejectAChangedCatalogFile(t *testing.T) {
	app, game, _ := testApp(t)
	url := "/api/v1/items/" + game.ID + "/file"
	response := request(t, app, http.MethodGet, url+"?fileSha256="+game.SHA256, map[string]string{"Authorization": "Bearer secret", "Range": "bytes=0-2", "If-Match": game.ETag})
	if response.Code != http.StatusPartialContent || response.Body.String() != "rom" {
		t.Fatalf("pinned range failed: %d", response.Code)
	}
	if err := os.WriteFile(game.Path, []byte("a changed disposable edition"), 0600); err != nil {
		t.Fatal(err)
	}
	app.scanAll()
	response = request(t, app, http.MethodGet, url+"?fileSha256="+game.SHA256, map[string]string{"Authorization": "Bearer secret"})
	if response.Code != http.StatusConflict {
		t.Fatalf("stale media query accepted: %d", response.Code)
	}
	response = request(t, app, http.MethodGet, url, map[string]string{"Authorization": "Bearer secret", "If-Match": game.ETag})
	if response.Code != http.StatusPreconditionFailed {
		t.Fatalf("stale audio condition accepted: %d", response.Code)
	}
}

func request(t *testing.T, app *App, method, path string, headers map[string]string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, path, nil)
	for key, value := range headers {
		req.Header.Set(key, value)
	}
	response := httptest.NewRecorder()
	app.Handler().ServeHTTP(response, req)
	return response
}

func TestPegasusLaunchIsPlatformAware(t *testing.T) {
	playLaunch, supported := pegasusLaunch("ps2")
	if !supported || !strings.Contains(playLaunch, "com.virtualapplications.play.MainActivity") || !strings.Contains(playLaunch, "android.intent.action.VIEW") || strings.Contains(playLaunch, "LIBRETRO") {
		t.Fatalf("PS2 Pegasus launch=%q supported=%v", playLaunch, supported)
	}
	retroLaunch, supported := pegasusLaunch("gba")
	if !supported || !strings.Contains(retroLaunch, "com.retroarch") || !strings.Contains(retroLaunch, "mgba_libretro_android.so") {
		t.Fatalf("GBA Pegasus launch=%q supported=%v", retroLaunch, supported)
	}
	if launch, supported := pegasusLaunch("unknown"); supported || launch != "" {
		t.Fatalf("unknown Pegasus launch=%q supported=%v", launch, supported)
	}
}

func TestCatalogRevisionIncludesLaunchMetadataAndAssets(t *testing.T) {
	item := Item{
		ID: "game", Type: "game", Title: "Game", SortTitle: "Game",
		Assets: map[string][]string{"cover": {"https://example.test/cover.png"}},
		Files:  []ItemFile{{ID: "file", Role: "primary", SHA256: "abc", MTime: 1}},
		Media:  MediaMetadata{Game: &GameMetadata{PlatformID: "ps2", PlatformName: "PlayStation 2", Launch: LaunchMetadata{Type: "play", ContentFileID: "file"}}},
	}
	library := libraryDTO{ID: "games", Name: "Games", Type: "game"}
	first, err := catalogRevision(library, []Item{item})
	if err != nil {
		t.Fatal(err)
	}
	item.Media.Game.Launch.Type = "retroarch"
	second, err := catalogRevision(library, []Item{item})
	if err != nil {
		t.Fatal(err)
	}
	item.Assets["cover"] = []string{"https://example.test/changed.png"}
	third, err := catalogRevision(library, []Item{item})
	if err != nil {
		t.Fatal(err)
	}
	if first == second || second == third {
		t.Fatalf("catalog revisions did not cover representation: %q %q %q", first, second, third)
	}
}

func TestCatalogETagChangesWithGeneratedLaunchContract(t *testing.T) {
	app, _, _ := testApp(t)
	headers := map[string]string{"Authorization": "Bearer secret"}
	first := request(t, app, http.MethodGet, "/api/v1/libraries/games/items", headers)
	if first.Code != http.StatusOK || first.Header().Get("ETag") == "" {
		t.Fatalf("initial catalog status=%d etag=%q", first.Code, first.Header().Get("ETag"))
	}
	original := platformNames["gba"]
	platformNames["gba"] = "Changed Platform Name"
	defer func() { platformNames["gba"] = original }()
	conditional := request(t, app, http.MethodGet, "/api/v1/libraries/games/items", map[string]string{
		"Authorization": "Bearer secret",
		"If-None-Match": first.Header().Get("ETag"),
	})
	if conditional.Code != http.StatusOK || conditional.Header().Get("ETag") == first.Header().Get("ETag") {
		t.Fatalf("changed launch contract status=%d old=%q new=%q", conditional.Code, first.Header().Get("ETag"), conditional.Header().Get("ETag"))
	}
}

func TestAuthenticationAndHealth(t *testing.T) {
	app, _, _ := testApp(t)
	if got := request(t, app, http.MethodGet, "/api/v1/libraries", nil).Code; got != http.StatusUnauthorized {
		t.Fatalf("unauthorized status=%d", got)
	}
	if got := request(t, app, http.MethodGet, "/api/v1/libraries", map[string]string{"Authorization": "Bearer secret"}).Code; got != http.StatusOK {
		t.Fatalf("authorized status=%d", got)
	}
	if got := request(t, app, http.MethodGet, "/healthz", nil).Code; got != http.StatusOK {
		t.Fatalf("health status=%d", got)
	}
}

func TestRangeAndConditionalFileRequests(t *testing.T) {
	app, game, _ := testApp(t)
	headers := map[string]string{"Authorization": "Bearer secret", "Range": "bytes=1-3"}
	response := request(t, app, http.MethodGet, "/api/v1/items/"+game.ID+"/file", headers)
	if response.Code != http.StatusPartialContent || response.Body.String() != "om-" {
		t.Fatalf("range status=%d body=%q", response.Code, response.Body.String())
	}
	response = request(t, app, http.MethodGet, "/api/v1/items/"+game.ID+"/file", map[string]string{"Authorization": "Bearer secret", "If-None-Match": game.ETag})
	if response.Code != http.StatusNotModified {
		t.Fatalf("conditional status=%d", response.Code)
	}
}

func TestCBZPageOrder(t *testing.T) {
	app, _, comic := testApp(t)
	response := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages", map[string]string{"Authorization": "Bearer secret"})
	if response.Code != http.StatusOK {
		t.Fatalf("status=%d", response.Code)
	}
	var body struct {
		Data struct {
			DocumentSHA256  string `json:"documentSha256"`
			ManifestVersion int    `json:"manifestVersion"`
			Pages           []struct {
				Number    int    `json:"number"`
				Name      string `json:"name"`
				Size      uint64 `json:"size"`
				CRC32     uint32 `json:"crc32"`
				MediaType string `json:"mediaType"`
				URL       string `json:"url"`
			} `json:"pages"`
		} `json:"data"`
	}
	manifestETag := response.Header().Get("ETag")
	if manifestETag == "" {
		t.Fatal("manifest ETag missing")
	}
	manifestConditional := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages", map[string]string{"Authorization": "Bearer secret", "If-None-Match": manifestETag})
	if manifestConditional.Code != http.StatusNotModified {
		t.Fatalf("conditional manifest status=%d", manifestConditional.Code)
	}
	data, _ := io.ReadAll(response.Body)
	if err := json.Unmarshal(data, &body); err != nil {
		t.Fatal(err)
	}
	want := []string{"001.png", "002.png", "010.png"}
	if body.Data.DocumentSHA256 != comic.SHA256 || body.Data.ManifestVersion != 1 {
		t.Fatalf("revision metadata=%+v", body.Data)
	}
	for index, expected := range want {
		page := body.Data.Pages[index]
		if page.Name != expected || page.Number != index || page.Size != uint64(len(expected)) || page.CRC32 != crc32.ChecksumIEEE([]byte(expected)) || page.MediaType != "image/png" || !strings.Contains(page.URL, "documentSha256="+comic.SHA256) {
			t.Fatalf("page[%d]=%+v", index, page)
		}
	}

	page := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages/1?documentSha256="+comic.SHA256, map[string]string{"Authorization": "Bearer secret"})
	if page.Code != http.StatusOK || page.Body.String() != "002.png" || page.Header().Get("ETag") == "" {
		t.Fatalf("page status=%d headers=%v body=%q", page.Code, page.Header(), page.Body.String())
	}
	conditional := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages/1?documentSha256="+comic.SHA256, map[string]string{"Authorization": "Bearer secret", "If-None-Match": page.Header().Get("ETag")})
	if conditional.Code != http.StatusNotModified {
		t.Fatalf("conditional page status=%d", conditional.Code)
	}
	changed := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages/1?documentSha256=changed", map[string]string{"Authorization": "Bearer secret"})
	if changed.Code != http.StatusConflict || !strings.Contains(changed.Body.String(), "revision changed") {
		t.Fatalf("revision status=%d body=%s", changed.Code, changed.Body.String())
	}
	if app.comicCovers.hashes != 1 {
		t.Fatalf("manifest and page requests repeated whole-archive validation: %d hashes", app.comicCovers.hashes)
	}
}

func TestCBZRevisionIsBoundToTheOpenedArchive(t *testing.T) {
	app, _, comic := testApp(t)
	headers := map[string]string{"Authorization": "Bearer secret"}
	if got := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages", headers).Code; got != http.StatusOK {
		t.Fatalf("initial manifest status=%d", got)
	}
	file, err := os.Create(comic.Path)
	if err != nil {
		t.Fatal(err)
	}
	writer := zip.NewWriter(file)
	entry, _ := writer.Create("replacement.png")
	_, _ = entry.Write([]byte("replacement"))
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}

	response := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/pages/0?documentSha256="+comic.SHA256, headers)
	if response.Code != http.StatusConflict || !strings.Contains(response.Body.String(), "revision changed") {
		t.Fatalf("replacement status=%d body=%s", response.Code, response.Body.String())
	}
}

func TestCorruptCBZPageFailsBeforeResponseCommit(t *testing.T) {
	app, _, comic := testApp(t)
	raw, err := os.ReadFile(comic.Path)
	if err != nil {
		t.Fatal(err)
	}
	oldCRC := crc32.ChecksumIEEE([]byte("001.png"))
	oldBytes := make([]byte, 4)
	newBytes := make([]byte, 4)
	binary.LittleEndian.PutUint32(oldBytes, oldCRC)
	binary.LittleEndian.PutUint32(newBytes, oldCRC^0xffffffff)
	if bytes.Count(raw, oldBytes) < 2 {
		t.Fatal("expected CRC in local and central ZIP headers")
	}
	raw = bytes.ReplaceAll(raw, oldBytes, newBytes)
	if err := os.WriteFile(comic.Path, raw, 0644); err != nil {
		t.Fatal(err)
	}
	// Index the new document revision before testing entry CRC validation.
	app.scanAll()
	comic, err = app.itemByID(comic.ID)
	if err != nil {
		t.Fatal(err)
	}
	response := httptest.NewRecorder()
	app.servePage(response, httptest.NewRequest(http.MethodGet, "/pages/0?documentSha256="+comic.SHA256, nil), comic, 0)
	if response.Code != http.StatusInternalServerError || strings.Contains(response.Body.String(), "001.png") {
		t.Fatalf("corrupt page status=%d body=%q", response.Code, response.Body.String())
	}
}

func TestOversizedCBZManifestIsRejectedAtProtocolLimit(t *testing.T) {
	path := filepath.Join(t.TempDir(), "large-manifest.cbz")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	writer := zip.NewWriter(file)
	for index := 0; index < 800; index++ {
		name := fmt.Sprintf("%04d-%s.png", index, strings.Repeat("x", 2990))
		entry, createErr := writer.Create(name)
		if createErr != nil {
			t.Fatal(createErr)
		}
		_, _ = entry.Write([]byte{byte(index)})
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	hash, err := hashFile(path)
	if err != nil {
		t.Fatal(err)
	}
	response := httptest.NewRecorder()
	app := &App{}
	app.pageList(response, httptest.NewRequest(http.MethodGet, "/pages", nil), Item{ID: "comic", Path: path, SHA256: hash})
	if response.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("oversized manifest status=%d size=%d", response.Code, response.Body.Len())
	}
}

func TestCBZCaseTieOrderingAndDuplicateRejection(t *testing.T) {
	path := filepath.Join(t.TempDir(), "ties.cbz")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	writer := zip.NewWriter(file)
	for _, name := range []string{"page.png", "Page.png", "PAGE.png", "other.jpg"} {
		entry, createErr := writer.Create(name)
		if createErr != nil {
			t.Fatal(createErr)
		}
		_, _ = entry.Write([]byte(name))
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	zr, pages, err := comicPages(Item{Path: path})
	if err != nil {
		t.Fatal(err)
	}
	defer zr.Close()
	got := []string{pages[0].Name, pages[1].Name, pages[2].Name, pages[3].Name}
	want := []string{"other.jpg", "PAGE.png", "Page.png", "page.png"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("order=%v", got)
	}

	duplicate := filepath.Join(t.TempDir(), "duplicate.cbz")
	out, _ := os.Create(duplicate)
	zw := zip.NewWriter(out)
	for range 2 {
		entry, _ := zw.Create("same.png")
		_, _ = entry.Write([]byte("x"))
	}
	_ = zw.Close()
	_ = out.Close()
	if opened, _, duplicateErr := comicPages(Item{Path: duplicate}); duplicateErr == nil {
		opened.Close()
		t.Fatal("expected duplicate entry error")
	}
}

func TestCBZEmptyAndTruncatedArchivesAreRejected(t *testing.T) {
	empty := filepath.Join(t.TempDir(), "empty.cbz")
	file, _ := os.Create(empty)
	writer := zip.NewWriter(file)
	entry, _ := writer.Create("notes.txt")
	_, _ = entry.Write([]byte("not a page"))
	_ = writer.Close()
	_ = file.Close()
	if opened, _, err := comicPages(Item{Path: empty}); err == nil {
		opened.Close()
		t.Fatal("expected empty CBZ rejection")
	}
	truncated := filepath.Join(t.TempDir(), "truncated.cbz")
	if err := os.WriteFile(truncated, []byte("PK\x03\x04truncated"), 0644); err != nil {
		t.Fatal(err)
	}
	if opened, _, err := comicPages(Item{Path: truncated}); err == nil {
		opened.Close()
		t.Fatal("expected truncated CBZ rejection")
	}
}

func TestPDFPagesAreExplicitlyUnsupported(t *testing.T) {
	app, _, _ := testApp(t)
	response := httptest.NewRecorder()
	app.pageList(response, httptest.NewRequest(http.MethodGet, "/api/v1/items/pdf/pages", nil), Item{Path: "book.pdf", MediaType: "application/pdf"})
	if response.Code != http.StatusUnsupportedMediaType || !strings.Contains(response.Body.String(), "PDF page streaming is not supported") {
		t.Fatalf("status=%d body=%s", response.Code, response.Body.String())
	}
}

func TestAbsoluteItemURLsIsIdempotent(t *testing.T) {
	item := Item{
		FileURL: "/api/v1/items/game/file",
		Files:   []ItemFile{{ContentURL: "/api/v1/items/game/files/file/content"}},
		Assets: map[string][]string{
			"cover": {"/api/v1/items/game/assets/cover/0"},
		},
	}
	absoluteItemURLs(&item, "http://100.64.0.1:8765")
	absoluteItemURLs(&item, "http://100.64.0.1:8765")
	if item.FileURL != "http://100.64.0.1:8765/api/v1/items/game/file" {
		t.Fatalf("file URL = %q", item.FileURL)
	}
	if got := item.Files[0].ContentURL; got != "http://100.64.0.1:8765/api/v1/items/game/files/file/content" {
		t.Fatalf("file content URL = %q", got)
	}
	want := "http://100.64.0.1:8765/api/v1/items/game/assets/cover/0"
	if got := item.Assets["cover"][0]; got != want {
		t.Fatalf("asset URL = %q, want %q", got, want)
	}
}

func TestEmbeddedMusicPlayerRoute(t *testing.T) {
	app, _, _ := testApp(t)
	response := request(t, app, http.MethodGet, "/music/", nil)
	if response.Code != http.StatusOK || !strings.Contains(response.Body.String(), "CloudShelf Music") {
		t.Fatalf("music player status=%d body=%s", response.Code, response.Body.String())
	}
	response = request(t, app, http.MethodGet, "/music/music.js", nil)
	if response.Code != http.StatusOK || !strings.Contains(response.Body.String(), "mediaSession") {
		t.Fatalf("music script status=%d body=%s", response.Code, response.Body.String())
	}
}

func TestCapabilitiesAndLibraryDTO(t *testing.T) {
	app, _, _ := testApp(t)
	headers := map[string]string{"Authorization": "Bearer secret"}
	response := request(t, app, http.MethodGet, "/api/v1/capabilities", headers)
	if response.Code != http.StatusOK || !strings.Contains(response.Body.String(), "multiple-files") || !strings.Contains(response.Body.String(), "authored-notebooks") || !strings.Contains(response.Body.String(), "music-streaming") || !strings.Contains(response.Body.String(), "timed-book-illustrations") {
		t.Fatalf("capabilities status=%d body=%s", response.Code, response.Body.String())
	}
	response = request(t, app, http.MethodGet, "/api/v1/libraries", headers)
	if response.Code != http.StatusOK || strings.Contains(response.Body.String(), t.TempDir()) || strings.Contains(response.Body.String(), "\"path\"") {
		t.Fatalf("libraries exposed server path: %s", response.Body.String())
	}
}

func TestCanonicalGroupedGameAPI(t *testing.T) {
	root := t.TempDir()
	games := filepath.Join(root, "games")
	disc := filepath.Join(games, "psx", "Disc")
	if err := os.MkdirAll(disc, 0755); err != nil {
		t.Fatal(err)
	}
	cue := []byte("FILE \"Track 01.bin\" BINARY\n")
	if err := os.WriteFile(filepath.Join(disc, "Disc.cue"), cue, 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(disc, "Track 01.bin"), []byte("disc data"), 0644); err != nil {
		t.Fatal(err)
	}
	app, err := New(Config{Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: games}}})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()

	response := request(t, app, http.MethodGet, "/api/v1/libraries/games/items", nil)
	if response.Code != http.StatusOK {
		t.Fatalf("catalog status=%d body=%s", response.Code, response.Body.String())
	}
	var body struct {
		Data struct {
			Items []Item `json:"items"`
		} `json:"data"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if len(body.Data.Items) != 1 {
		t.Fatalf("items=%d body=%s", len(body.Data.Items), response.Body.String())
	}
	game := body.Data.Items[0]
	if len(game.Files) != 2 || game.Files[0].Role != "primary" || game.Files[1].Role != "disc-data" {
		t.Fatalf("files=%+v", game.Files)
	}
	if game.Media.Game == nil || game.Media.Game.Launch.ContentFileID != game.Files[0].ID || game.Media.Game.Launch.SuggestedCore != "pcsx_rearmed_libretro_android.so" {
		t.Fatalf("game metadata=%+v", game.Media.Game)
	}
	response = request(t, app, http.MethodGet, "/api/v1/items/"+game.ID+"/files/"+game.Files[0].ID+"/content", map[string]string{"Range": "bytes=0-3"})
	if response.Code != http.StatusPartialContent || response.Body.String() != "FILE" {
		t.Fatalf("file range status=%d body=%q", response.Code, response.Body.String())
	}

	response = request(t, app, http.MethodGet, "/pegasus/v1/manifest.json", nil)
	var manifest struct {
		Collections []struct {
			Games []struct {
				Files []map[string]any `json:"files"`
			} `json:"games"`
		} `json:"collections"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &manifest); err != nil {
		t.Fatal(err)
	}
	if len(manifest.Collections) != 1 || len(manifest.Collections[0].Games) != 1 || len(manifest.Collections[0].Games[0].Files) != 2 {
		t.Fatalf("Pegasus adapter lost grouping: %s", response.Body.String())
	}
}
