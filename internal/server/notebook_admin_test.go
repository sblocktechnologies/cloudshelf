package server

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type adminTestClient struct {
	app    *App
	cookie *http.Cookie
	csrf   string
}

func newAdminTestApp(t *testing.T, configured bool) (*App, string) {
	t.Helper()
	root := t.TempDir()
	passwordPath := ""
	if configured {
		passwordPath = filepath.Join(root, "admin-password")
		if err := os.WriteFile(passwordPath, []byte("correct horse battery staple\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	configPath := filepath.Join(root, "config.json")
	config := map[string]any{"database": filepath.Join(root, "catalog.db"), "adminPasswordFile": passwordPath, "libraries": []map[string]any{{"id": "notes", "name": "Notes", "type": "notebook"}}}
	data, _ := json.Marshal(config)
	if err := os.WriteFile(configPath, data, 0o600); err != nil {
		t.Fatal(err)
	}
	cfg, err := LoadConfig(configPath)
	if err != nil {
		t.Fatal(err)
	}
	app, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	return app, configPath
}

func (c *adminTestClient) do(t *testing.T, method, path string, body []byte, csrf bool) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, "http://example.test"+path, bytes.NewReader(body))
	req.Header.Set("Origin", "http://example.test")
	if c.cookie != nil {
		req.AddCookie(c.cookie)
	}
	if csrf {
		req.Header.Set("X-CSRF-Token", c.csrf)
	}
	response := httptest.NewRecorder()
	c.app.Handler().ServeHTTP(response, req)
	return response
}

func loginAdmin(t *testing.T, app *App) *adminTestClient {
	t.Helper()
	client := &adminTestClient{app: app}
	response := client.do(t, http.MethodPost, "/admin/api/login", []byte(`{"password":"correct horse battery staple"}`), false)
	if response.Code != http.StatusOK {
		t.Fatalf("login status=%d body=%s", response.Code, response.Body.String())
	}
	cookies := response.Result().Cookies()
	if len(cookies) != 1 || !cookies[0].HttpOnly || cookies[0].SameSite != http.SameSiteStrictMode {
		t.Fatalf("session cookie=%+v", cookies)
	}
	if strings.Contains(response.Body.String(), cookies[0].Value) {
		t.Fatal("session credential exposed in JSON")
	}
	client.cookie = cookies[0]
	var payload struct {
		Data struct {
			CSRF string `json:"csrfToken"`
		} `json:"data"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	client.csrf = payload.Data.CSRF
	if client.csrf == "" {
		t.Fatal("missing CSRF token")
	}
	return client
}

func TestAdminFailsClosedAndEnforcesMethodSessionAndCSRF(t *testing.T) {
	unconfigured, _ := newAdminTestApp(t, false)
	spa := request(t, unconfigured, http.MethodGet, "/admin/", nil)
	if spa.Code != http.StatusOK || spa.Header().Get("Content-Security-Policy") == "" || !strings.Contains(spa.Body.String(), "Library studio") {
		t.Fatalf("admin SPA status=%d csp=%q", spa.Code, spa.Header().Get("Content-Security-Policy"))
	}
	client := &adminTestClient{app: unconfigured}
	response := client.do(t, http.MethodPost, "/admin/api/login", []byte(`{"password":"anything long enough"}`), false)
	if response.Code != http.StatusServiceUnavailable || !strings.Contains(response.Body.String(), "adminPasswordFile") {
		t.Fatalf("unconfigured status=%d body=%s", response.Code, response.Body.String())
	}

	app, _ := newAdminTestApp(t, true)
	client = loginAdmin(t, app)
	if got := client.do(t, http.MethodGet, "/admin/api/libraries", nil, false).Code; got != http.StatusOK {
		t.Fatalf("authenticated GET status=%d", got)
	}
	if got := client.do(t, http.MethodPost, "/admin/api/libraries", []byte(`{}`), false).Code; got != http.StatusForbidden {
		t.Fatalf("missing CSRF status=%d", got)
	}
	if got := client.do(t, http.MethodPatch, "/admin/api/libraries", nil, true); got.Code != http.StatusMethodNotAllowed || got.Header().Get("Allow") == "" {
		t.Fatalf("method status=%d allow=%q", got.Code, got.Header().Get("Allow"))
	}
	if got := client.do(t, http.MethodPost, "/admin/api/logout", nil, true); got.Code != http.StatusOK {
		t.Fatalf("logout status=%d", got.Code)
	}
	if got := client.do(t, http.MethodGet, "/admin/api/libraries", nil, false); got.Code != http.StatusUnauthorized {
		t.Fatalf("logged-out status=%d", got.Code)
	}
}

func TestAdminLoginThrottle(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := &adminTestClient{app: app}
	for i := 0; i < 5; i++ {
		response := client.do(t, http.MethodPost, "/admin/api/login", []byte(`{"password":"wrong password"}`), false)
		if response.Code != http.StatusUnauthorized {
			t.Fatalf("attempt %d status=%d", i, response.Code)
		}
	}
	response := client.do(t, http.MethodPost, "/admin/api/login", []byte(`{"password":"wrong password"}`), false)
	if response.Code != http.StatusTooManyRequests || response.Header().Get("Retry-After") == "" {
		t.Fatalf("throttled status=%d headers=%v", response.Code, response.Header())
	}
}

func TestAdminLoginThrottleReservesConcurrentAttempts(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := &adminTestClient{app: app}
	const requests = 16
	statuses := make(chan int, requests)
	var wg sync.WaitGroup
	for i := 0; i < requests; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			statuses <- client.do(t, http.MethodPost, "/admin/api/login", []byte(`{"password":"wrong password"}`), false).Code
		}()
	}
	wg.Wait()
	close(statuses)
	unauthorized, throttled := 0, 0
	for status := range statuses {
		switch status {
		case http.StatusUnauthorized:
			unauthorized++
		case http.StatusTooManyRequests:
			throttled++
		default:
			t.Fatalf("unexpected login status %d", status)
		}
	}
	if unauthorized != 5 || throttled != requests-5 {
		t.Fatalf("unauthorized=%d throttled=%d", unauthorized, throttled)
	}
}

func TestAdminLibraryLifecyclePersistsWithoutDeletingSource(t *testing.T) {
	app, configPath := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	source := filepath.Join(filepath.Dir(configPath), "books")
	if err := os.Mkdir(source, 0o755); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(source, "keep.txt")
	_ = os.WriteFile(marker, []byte("keep"), 0o644)
	body, _ := json.Marshal(LibraryConfig{ID: "books", Name: "Books", Type: "book", Path: source})
	if got := client.do(t, http.MethodPost, "/admin/api/libraries", body, true); got.Code != http.StatusCreated {
		t.Fatalf("create status=%d body=%s", got.Code, got.Body.String())
	}
	if got := client.do(t, http.MethodPost, "/admin/api/libraries/books/scan", nil, true); got.Code != http.StatusOK {
		t.Fatalf("scan status=%d body=%s", got.Code, got.Body.String())
	}
	if got := client.do(t, http.MethodDelete, "/admin/api/libraries/books", nil, true); got.Code != http.StatusNoContent {
		t.Fatalf("delete status=%d body=%s", got.Code, got.Body.String())
	}
	if _, err := os.Stat(marker); err != nil {
		t.Fatalf("source marker was deleted: %v", err)
	}
	persisted, err := LoadConfig(configPath)
	if err != nil {
		t.Fatal(err)
	}
	if _, exists := findLibrary(persisted.Libraries, "books"); exists {
		t.Fatal("deleted library remained in persisted config")
	}
}

func TestAdminRejectsLibraryTypeChangeAndRestoresFailedDelete(t *testing.T) {
	app, configPath := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	changed, _ := json.Marshal(LibraryConfig{ID: "notes", Name: "Notes", Type: "book", Path: t.TempDir()})
	if response := client.do(t, http.MethodPut, "/admin/api/libraries/notes", changed, true); response.Code != http.StatusBadRequest {
		t.Fatalf("type change status=%d body=%s", response.Code, response.Body.String())
	}
	if err := app.db.Close(); err != nil {
		t.Fatal(err)
	}
	if response := client.do(t, http.MethodDelete, "/admin/api/libraries/notes", nil, true); response.Code != http.StatusInternalServerError {
		t.Fatalf("failed cleanup status=%d body=%s", response.Code, response.Body.String())
	}
	persisted, err := LoadConfig(configPath)
	if err != nil {
		t.Fatal(err)
	}
	if restored, ok := findLibrary(persisted.Libraries, "notes"); !ok || restored.Type != "notebook" {
		t.Fatalf("deleted library was not restored: %+v", persisted.Libraries)
	}
}

func TestAdminLibraryDeleteTreatsCoverCleanupAsBestEffortAfterCommit(t *testing.T) {
	app, configPath := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	notebook, err := app.createNotebook(notebookInput{LibraryID: "notes", Title: "Cleanup Test", CoverColor: "#123456", CoverStyle: "plain", BindingStyle: "spiral", PageWidthMM: 148, PageHeightMM: 210, PaperStyle: "blank", LineSpacingMM: 7, InitialPageCount: 1})
	if err != nil {
		t.Fatal(err)
	}
	// A path outside the managed cover directory deterministically makes
	// removeManagedCover fail after the authoritative database deletion.
	if _, err = app.db.Exec(`UPDATE authored_notebooks SET cover_image_path=? WHERE id=?`, filepath.Join(t.TempDir(), "cover.png"), notebook.ID); err != nil {
		t.Fatal(err)
	}

	response := client.do(t, http.MethodDelete, "/admin/api/libraries/notes", nil, true)
	if response.Code != http.StatusNoContent {
		t.Fatalf("delete status=%d body=%s", response.Code, response.Body.String())
	}
	persisted, err := LoadConfig(configPath)
	if err != nil {
		t.Fatal(err)
	}
	if _, exists := findLibrary(persisted.Libraries, "notes"); exists {
		t.Fatal("successfully deleted library remained configured")
	}
	var notebooks, pages int
	if err = app.db.QueryRow(`SELECT COUNT(*) FROM authored_notebooks WHERE library_id='notes'`).Scan(&notebooks); err != nil {
		t.Fatal(err)
	}
	if err = app.db.QueryRow(`SELECT COUNT(*) FROM notebook_pages WHERE notebook_id=?`, notebook.ID).Scan(&pages); err != nil {
		t.Fatal(err)
	}
	if notebooks != 0 || pages != 0 {
		t.Fatalf("committed deletion left notebooks=%d pages=%d", notebooks, pages)
	}
}

func TestConcurrentLibraryCreateThenDeleteLeavesNoCatalogContent(t *testing.T) {
	app, configPath := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	source := filepath.Join(filepath.Dir(configPath), "racing-books")
	if err := os.Mkdir(source, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(source, "race.epub"), []byte("catalog payload"), 0o644); err != nil {
		t.Fatal(err)
	}
	body, _ := json.Marshal(LibraryConfig{ID: "racing-books", Name: "Racing Books", Type: "book", Path: source})

	// Occupy the sole DB connection. Creation can save configuration and then
	// pauses in its initial scan while still holding the lifecycle mutex.
	tx, err := app.db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	created := make(chan *httptest.ResponseRecorder, 1)
	go func() { created <- client.do(t, http.MethodPost, "/admin/api/libraries", body, true) }()
	deadline := time.Now().Add(2 * time.Second)
	for {
		if !app.scanMu.TryLock() {
			break
		}
		app.scanMu.Unlock()
		if time.Now().After(deadline) {
			_ = tx.Rollback()
			t.Fatal("library creation did not enter lifecycle boundary")
		}
		time.Sleep(time.Millisecond)
	}
	deleted := make(chan *httptest.ResponseRecorder, 1)
	go func() { deleted <- client.do(t, http.MethodDelete, "/admin/api/libraries/racing-books", nil, true) }()
	select {
	case response := <-deleted:
		_ = tx.Rollback()
		t.Fatalf("delete escaped lifecycle serialization: status=%d", response.Code)
	case <-time.After(25 * time.Millisecond):
	}
	if err := tx.Rollback(); err != nil {
		t.Fatal(err)
	}
	createResponse := <-created
	deleteResponse := <-deleted
	if createResponse.Code != http.StatusCreated || deleteResponse.Code != http.StatusNoContent {
		t.Fatalf("create=%d (%s) delete=%d (%s)", createResponse.Code, createResponse.Body.String(), deleteResponse.Code, deleteResponse.Body.String())
	}
	if _, exists := findLibrary(app.configSnapshot().Libraries, "racing-books"); exists {
		t.Fatal("successful deletion left library configured")
	}
	var count int
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM items WHERE library_id='racing-books'`).Scan(&count); err != nil || count != 0 {
		t.Fatalf("successful deletion left %d catalog items: %v", count, err)
	}
}

func TestConcurrentNotebookCreateThenLibraryDeleteLeavesNoNotebook(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	input := notebookInput{LibraryID: "notes", Title: "Racing Note", CoverColor: "#123456", CoverStyle: "plain", BindingStyle: "spiral", PageWidthMM: 148, PageHeightMM: 210, PaperStyle: "blank", LineSpacingMM: 7, InitialPageCount: 1}
	body, _ := json.Marshal(input)

	tx, err := app.db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	created := make(chan *httptest.ResponseRecorder, 1)
	go func() { created <- client.do(t, http.MethodPost, "/admin/api/notebooks", body, true) }()
	deadline := time.Now().Add(2 * time.Second)
	for {
		if !app.scanMu.TryLock() {
			break
		}
		app.scanMu.Unlock()
		if time.Now().After(deadline) {
			_ = tx.Rollback()
			t.Fatal("notebook creation did not enter lifecycle boundary")
		}
		time.Sleep(time.Millisecond)
	}
	deleted := make(chan *httptest.ResponseRecorder, 1)
	go func() { deleted <- client.do(t, http.MethodDelete, "/admin/api/libraries/notes", nil, true) }()
	if err := tx.Rollback(); err != nil {
		t.Fatal(err)
	}
	createResponse := <-created
	deleteResponse := <-deleted
	if createResponse.Code != http.StatusCreated || deleteResponse.Code != http.StatusNoContent {
		t.Fatalf("create=%d (%s) delete=%d (%s)", createResponse.Code, createResponse.Body.String(), deleteResponse.Code, deleteResponse.Body.String())
	}
	var notebooks, pages int
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM authored_notebooks WHERE library_id='notes'`).Scan(&notebooks); err != nil {
		t.Fatal(err)
	}
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM notebook_pages`).Scan(&pages); err != nil {
		t.Fatal(err)
	}
	if notebooks != 0 || pages != 0 {
		t.Fatalf("successful deletion left notebooks=%d pages=%d", notebooks, pages)
	}
}

func TestAdminInitialScanUsesNormalizedLibraryPath(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	home := t.TempDir()
	t.Setenv("HOME", home)
	if err := os.Mkdir(filepath.Join(home, "Books"), 0o755); err != nil {
		t.Fatal(err)
	}
	body, _ := json.Marshal(LibraryConfig{ID: "home-books", Name: "Home Books", Type: "book", Path: "~/Books"})
	response := client.do(t, http.MethodPost, "/admin/api/libraries", body, true)
	if response.Code != http.StatusCreated {
		t.Fatalf("create status=%d body=%s", response.Code, response.Body.String())
	}
	stored, ok := findLibrary(app.configSnapshot().Libraries, "home-books")
	if !ok || stored.Path != filepath.Join(home, "Books") {
		t.Fatalf("normalized path=%q", stored.Path)
	}
}

func TestNotebookCatalogAndOptimisticPageRevisions(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	create := notebookInput{LibraryID: "notes", Title: "Field Notes", Description: "Ideas", CoverColor: "#31546f", CoverStyle: "linen", BindingStyle: "casebound", PageWidthMM: 148, PageHeightMM: 210, PaperStyle: "grid", LineSpacingMM: 7, InitialPageCount: 2}
	body, _ := json.Marshal(create)
	response := client.do(t, http.MethodPost, "/admin/api/notebooks", body, true)
	if response.Code != http.StatusCreated {
		t.Fatalf("create status=%d body=%s", response.Code, response.Body.String())
	}
	var created struct {
		Data struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	_ = json.Unmarshal(response.Body.Bytes(), &created)
	id := created.Data.ID
	app.cfgMu.Lock()
	app.cfg.Token = "api-secret"
	app.cfgMu.Unlock()
	if unauthorized := request(t, app, http.MethodGet, "/api/v1/notebooks/"+id+"/pages/0", nil); unauthorized.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated notebook page status=%d", unauthorized.Code)
	}
	apiHeaders := map[string]string{"Authorization": "Bearer api-secret"}
	catalog := request(t, app, http.MethodGet, "/api/v1/libraries/notes/items", apiHeaders)
	if catalog.Code != http.StatusOK || !strings.Contains(catalog.Body.String(), `"notebook"`) || !strings.Contains(catalog.Body.String(), `"files":[]`) {
		t.Fatalf("catalog status=%d body=%s", catalog.Code, catalog.Body.String())
	}
	page := request(t, app, http.MethodGet, "/api/v1/notebooks/"+id+"/pages/0", apiHeaders)
	if page.Code != http.StatusOK || page.Header().Get("ETag") == "" {
		t.Fatalf("page status=%d body=%s", page.Code, page.Body.String())
	}
	ink := []byte(`{"strokes":[{"id":"s1","tool":"pen","color":"#112233","width":1.5,"points":[{"x":10,"y":20,"pressure":0.5}]}]}`)
	putReq := httptest.NewRequest(http.MethodPut, "/api/v1/notebooks/"+id+"/pages/0", bytes.NewReader(ink))
	putReq.Header.Set("If-Match", page.Header().Get("ETag"))
	putReq.Header.Set("Authorization", "Bearer api-secret")
	put := httptest.NewRecorder()
	app.Handler().ServeHTTP(put, putReq)
	if put.Code != http.StatusOK || put.Header().Get("ETag") == page.Header().Get("ETag") {
		t.Fatalf("save status=%d body=%s", put.Code, put.Body.String())
	}
	conflictReq := httptest.NewRequest(http.MethodPut, "/api/v1/notebooks/"+id+"/pages/0", bytes.NewReader(ink))
	conflictReq.Header.Set("If-Match", page.Header().Get("ETag"))
	conflictReq.Header.Set("Authorization", "Bearer api-secret")
	conflict := httptest.NewRecorder()
	app.Handler().ServeHTTP(conflict, conflictReq)
	if conflict.Code != http.StatusPreconditionFailed {
		t.Fatalf("conflict status=%d body=%s", conflict.Code, conflict.Body.String())
	}
	added := request(t, app, http.MethodPost, "/api/v1/notebooks/"+id+"/pages", apiHeaders)
	if added.Code != http.StatusCreated || !strings.Contains(added.Body.String(), `"pageIndex":2`) {
		t.Fatalf("add page status=%d body=%s", added.Code, added.Body.String())
	}
	malformed := []byte(`{"strokes":[{"id":"bad","tool":"pen","color":"red","width":1,"points":[]}]}`)
	badReq := httptest.NewRequest(http.MethodPut, "/api/v1/notebooks/"+id+"/pages/0", bytes.NewReader(malformed))
	badReq.Header.Set("If-Match", put.Header().Get("ETag"))
	badReq.Header.Set("Authorization", "Bearer api-secret")
	bad := httptest.NewRecorder()
	app.Handler().ServeHTTP(bad, badReq)
	if bad.Code != http.StatusBadRequest {
		t.Fatalf("malformed status=%d body=%s", bad.Code, bad.Body.String())
	}
}

func TestNotebookUpdateRejectsDimensionsThatExcludeInk(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	notebook, err := app.createNotebook(notebookInput{LibraryID: "notes", Title: "Dimension Test", CoverColor: "#123456", CoverStyle: "plain", BindingStyle: "spiral", PageWidthMM: 148, PageHeightMM: 210, PaperStyle: "blank", LineSpacingMM: 7, InitialPageCount: 1})
	if err != nil {
		t.Fatal(err)
	}
	ink := `{"strokes":[{"id":"edge","tool":"pen","color":"#112233","width":1,"points":[{"x":140,"y":20}]}]}`
	if _, err = app.db.Exec(`UPDATE notebook_pages SET strokes_json=? WHERE notebook_id=? AND page_index=0`, ink, notebook.ID); err != nil {
		t.Fatal(err)
	}
	count := 1
	_, err = app.updateNotebook(notebook.ID, notebookInput{LibraryID: "notes", Title: notebook.Title, CoverColor: notebook.CoverColor, CoverStyle: notebook.CoverStyle, BindingStyle: notebook.BindingStyle, PageWidthMM: 100, PageHeightMM: 210, PaperStyle: notebook.PaperStyle, LineSpacingMM: notebook.LineSpacingMM, PageCount: &count})
	if err == nil || !strings.Contains(err.Error(), "existing ink") {
		t.Fatalf("dimension update error=%v", err)
	}
	page, err := app.notebookByID(notebook.ID)
	if err != nil || page.PageWidthMM != 148 {
		t.Fatalf("page width=%v err=%v", page.PageWidthMM, err)
	}
}

func TestNotebookConcurrentResizeAndAppendPreservePageCount(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	notebook, err := app.createNotebook(notebookInput{LibraryID: "notes", Title: "Race Test", CoverColor: "#123456", CoverStyle: "plain", BindingStyle: "spiral", PageWidthMM: 148, PageHeightMM: 210, PaperStyle: "blank", LineSpacingMM: 7, InitialPageCount: 1})
	if err != nil {
		t.Fatal(err)
	}
	count := 2
	input := notebookInput{LibraryID: "notes", Title: notebook.Title, CoverColor: notebook.CoverColor, CoverStyle: notebook.CoverStyle, BindingStyle: notebook.BindingStyle, PageWidthMM: notebook.PageWidthMM, PageHeightMM: notebook.PageHeightMM, PaperStyle: notebook.PaperStyle, LineSpacingMM: notebook.LineSpacingMM, PageCount: &count}
	var wg sync.WaitGroup
	errors := make(chan error, 2)
	wg.Add(2)
	go func() { defer wg.Done(); _, updateErr := app.updateNotebook(notebook.ID, input); errors <- updateErr }()
	go func() { defer wg.Done(); _, addErr := app.addNotebookPage(notebook.ID); errors <- addErr }()
	wg.Wait()
	close(errors)
	for operationErr := range errors {
		if operationErr != nil {
			t.Fatalf("concurrent notebook operation failed: %v", operationErr)
		}
	}
	current, err := app.notebookByID(notebook.ID)
	if err != nil {
		t.Fatal(err)
	}
	var pages int
	if err = app.db.QueryRow(`SELECT COUNT(*) FROM notebook_pages WHERE notebook_id=?`, notebook.ID).Scan(&pages); err != nil {
		t.Fatal(err)
	}
	if pages != current.PageCount {
		t.Fatalf("page_count=%d actual pages=%d", current.PageCount, pages)
	}
}

func TestAdminNotebookUIConfirmsPageLossAndResetsCoverSelection(t *testing.T) {
	html, err := webFiles.ReadFile("web/admin/index.html")
	if err != nil {
		t.Fatal(err)
	}
	script, err := webFiles.ReadFile("web/admin/admin.js")
	if err != nil {
		t.Fatal(err)
	}
	for _, expected := range []string{"role=\"alert\"", "aria-live=\"assertive\""} {
		if !strings.Contains(string(html), expected) {
			t.Fatalf("admin HTML missing %q", expected)
		}
	}
	for _, expected := range []string{"f.reset(); notebookError(); Object.keys(n)", "Pages ${count + 1}–${originalCount}", "f.reset(); await refresh()"} {
		if !strings.Contains(string(script), expected) {
			t.Fatalf("admin script missing regression guard %q", expected)
		}
	}
}

func TestAdminNotebookDeleteTreatsCoverCleanupAsBestEffortAfterCommit(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	notebook := createAdminTestNotebook(t, app, "Delete Cleanup Test")
	invalidCover := filepath.Join(t.TempDir(), "outside-managed-cover.png")
	if _, err := app.db.Exec(`UPDATE authored_notebooks SET cover_image_path=? WHERE id=?`, invalidCover, notebook.ID); err != nil {
		t.Fatal(err)
	}

	response := client.do(t, http.MethodDelete, "/admin/api/notebooks/"+notebook.ID, nil, true)
	if response.Code != http.StatusNoContent {
		t.Fatalf("delete status=%d body=%s", response.Code, response.Body.String())
	}
	if _, err := app.notebookByID(notebook.ID); err == nil {
		t.Fatal("successful response left deleted notebook in database")
	}
}

func TestAdminCoverDeleteTreatsCleanupAsBestEffortAfterCommit(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	notebook := createAdminTestNotebook(t, app, "Cover Delete Cleanup Test")
	invalidCover := filepath.Join(t.TempDir(), "outside-managed-cover.png")
	if _, err := app.db.Exec(`UPDATE authored_notebooks SET cover_image_path=? WHERE id=?`, invalidCover, notebook.ID); err != nil {
		t.Fatal(err)
	}

	response := client.do(t, http.MethodDelete, "/admin/api/notebooks/"+notebook.ID+"/cover", nil, true)
	if response.Code != http.StatusNoContent {
		t.Fatalf("cover delete status=%d body=%s", response.Code, response.Body.String())
	}
	stored, err := app.notebookByID(notebook.ID)
	if err != nil {
		t.Fatal(err)
	}
	if stored.CoverImagePath != "" {
		t.Fatalf("successful cover deletion left database path %q", stored.CoverImagePath)
	}
}

func TestAdminCoverReplacementTreatsOldCleanupAsBestEffortAfterCommit(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	notebook := createAdminTestNotebook(t, app, "Cover Replacement Cleanup Test")
	invalidCover := filepath.Join(t.TempDir(), "outside-managed-cover.png")
	if _, err := app.db.Exec(`UPDATE authored_notebooks SET cover_image_path=? WHERE id=?`, invalidCover, notebook.ID); err != nil {
		t.Fatal(err)
	}
	body, contentType := notebookCoverMultipart(t)

	response := uploadAdminNotebookCover(t, app, client, notebook.ID, bytes.NewReader(body), contentType)
	if response.Code != http.StatusOK {
		t.Fatalf("cover replacement status=%d body=%s", response.Code, response.Body.String())
	}
	stored, err := app.notebookByID(notebook.ID)
	if err != nil {
		t.Fatal(err)
	}
	if stored.CoverImagePath == invalidCover || filepath.Dir(stored.CoverImagePath) != app.coverDirectory() {
		t.Fatalf("successful replacement left incoherent cover path %q", stored.CoverImagePath)
	}
}

func TestAdminCoverUploadRacingNotebookDeleteCannotSucceedOrOrphanCover(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	notebook := createAdminTestNotebook(t, app, "Cover Upload Race Test")
	body, contentType := notebookCoverMultipart(t)
	reader := &releaseReader{data: body, started: make(chan struct{}), release: make(chan struct{})}

	uploaded := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		uploaded <- uploadAdminNotebookCover(t, app, client, notebook.ID, reader, contentType)
	}()
	select {
	case <-reader.started:
	case <-time.After(2 * time.Second):
		t.Fatal("cover upload did not begin its request-body read")
	}
	deleted := client.do(t, http.MethodDelete, "/admin/api/notebooks/"+notebook.ID, nil, true)
	if deleted.Code != http.StatusNoContent {
		close(reader.release)
		t.Fatalf("delete status=%d body=%s", deleted.Code, deleted.Body.String())
	}
	close(reader.release)
	response := <-uploaded
	if response.Code != http.StatusNotFound {
		t.Fatalf("upload after deletion status=%d body=%s", response.Code, response.Body.String())
	}
	entries, err := os.ReadDir(app.coverDirectory())
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	if len(entries) != 0 {
		t.Fatalf("failed racing upload left %d managed cover files", len(entries))
	}
}

func TestAdminCoverUploadUsesManagedRestrictedFileAndRemoval(t *testing.T) {
	app, _ := newAdminTestApp(t, true)
	client := loginAdmin(t, app)
	notebook := createAdminTestNotebook(t, app, "Cover Test")
	body, contentType := notebookCoverMultipart(t)
	response := uploadAdminNotebookCover(t, app, client, notebook.ID, bytes.NewReader(body), contentType)
	if response.Code != http.StatusOK {
		t.Fatalf("upload status=%d body=%s", response.Code, response.Body.String())
	}
	stored, err := app.notebookByID(notebook.ID)
	if err != nil {
		t.Fatal(err)
	}
	if filepath.Dir(stored.CoverImagePath) != app.coverDirectory() || filepath.Base(stored.CoverImagePath) == "unsafe-name.png" {
		t.Fatalf("cover path was not generated in managed directory: %q", stored.CoverImagePath)
	}
	if coverURL := notebookItem(stored).Assets["cover"][0]; !strings.Contains(coverURL, "?artworkRevision=") {
		t.Fatalf("cover URL is not revision-versioned: %q", coverURL)
	}
	info, err := os.Stat(stored.CoverImagePath)
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("cover mode=%v err=%v", info.Mode().Perm(), err)
	}
	removed := client.do(t, http.MethodDelete, "/admin/api/notebooks/"+notebook.ID+"/cover", nil, true)
	if removed.Code != http.StatusNoContent {
		t.Fatalf("remove status=%d body=%s", removed.Code, removed.Body.String())
	}
	if _, err := os.Stat(stored.CoverImagePath); !os.IsNotExist(err) {
		t.Fatalf("managed cover remained after removal: %v", err)
	}
}

func createAdminTestNotebook(t *testing.T, app *App, title string) notebookRecord {
	t.Helper()
	notebook, err := app.createNotebook(notebookInput{LibraryID: "notes", Title: title, CoverColor: "#123456", CoverStyle: "plain", BindingStyle: "spiral", PageWidthMM: 148, PageHeightMM: 210, PaperStyle: "blank", LineSpacingMM: 7, InitialPageCount: 1})
	if err != nil {
		t.Fatal(err)
	}
	return notebook
}

func notebookCoverMultipart(t *testing.T) ([]byte, string) {
	t.Helper()
	var imageData bytes.Buffer
	picture := image.NewRGBA(image.Rect(0, 0, 2, 2))
	picture.Set(0, 0, color.RGBA{R: 20, G: 80, B: 120, A: 255})
	if err := png.Encode(&imageData, picture); err != nil {
		t.Fatal(err)
	}
	var body bytes.Buffer
	writer := multipart.NewWriter(&body)
	part, err := writer.CreateFormFile("cover", "unsafe-name.png")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = part.Write(imageData.Bytes()); err != nil {
		t.Fatal(err)
	}
	if err = writer.Close(); err != nil {
		t.Fatal(err)
	}
	return body.Bytes(), writer.FormDataContentType()
}

func uploadAdminNotebookCover(t *testing.T, app *App, client *adminTestClient, id string, body io.Reader, contentType string) *httptest.ResponseRecorder {
	t.Helper()
	request := httptest.NewRequest(http.MethodPost, "http://example.test/admin/api/notebooks/"+id+"/cover", body)
	request.Header.Set("Origin", "http://example.test")
	request.Header.Set("X-CSRF-Token", client.csrf)
	request.Header.Set("Content-Type", contentType)
	request.AddCookie(client.cookie)
	response := httptest.NewRecorder()
	app.Handler().ServeHTTP(response, request)
	return response
}

type releaseReader struct {
	data    []byte
	started chan struct{}
	release chan struct{}
	once    sync.Once
}

func (r *releaseReader) Read(target []byte) (int, error) {
	r.once.Do(func() {
		close(r.started)
		<-r.release
	})
	if len(r.data) == 0 {
		return 0, io.EOF
	}
	n := copy(target, r.data)
	r.data = r.data[n:]
	return n, nil
}
