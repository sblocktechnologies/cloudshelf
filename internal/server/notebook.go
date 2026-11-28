package server

import (
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const maxInkBodyBytes = 4 << 20

var (
	hexColorPattern   = regexp.MustCompile(`^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$`)
	notebookIDPattern = regexp.MustCompile(`^[0-9a-f]{24}$`)
)

type notebookRecord struct {
	ID, LibraryID, Title, Description, CoverColor, CoverStyle, CoverImagePath, BindingStyle string
	PageWidthMM, PageHeightMM, LineSpacingMM                                                float64
	PaperStyle, CreatedAt, UpdatedAt                                                        string
	PageCount, Revision                                                                     int
}

type notebookInput struct {
	LibraryID        string  `json:"libraryId"`
	Title            string  `json:"title"`
	Description      string  `json:"description"`
	CoverColor       string  `json:"coverColor"`
	CoverStyle       string  `json:"coverStyle"`
	BindingStyle     string  `json:"bindingStyle"`
	PageWidthMM      float64 `json:"pageWidthMm"`
	PageHeightMM     float64 `json:"pageHeightMm"`
	PaperStyle       string  `json:"paperStyle"`
	LineSpacingMM    float64 `json:"lineSpacingMm"`
	InitialPageCount int     `json:"initialPageCount"`
	PageCount        *int    `json:"pageCount,omitempty"`
}

type inkPoint struct {
	X        float64  `json:"x"`
	Y        float64  `json:"y"`
	Pressure *float64 `json:"pressure,omitempty"`
}

type inkStroke struct {
	ID     string     `json:"id"`
	Tool   string     `json:"tool"`
	Color  string     `json:"color"`
	Width  float64    `json:"width"`
	Points []inkPoint `json:"points"`
}

type inkDocument struct {
	Strokes []inkStroke `json:"strokes"`
}

func randomID(bytes int) (string, error) {
	value := make([]byte, bytes)
	if _, err := rand.Read(value); err != nil {
		return "", err
	}
	return hex.EncodeToString(value), nil
}

func oneOf(value string, choices ...string) bool {
	for _, choice := range choices {
		if value == choice {
			return true
		}
	}
	return false
}

func validateNotebookInput(in notebookInput, creating bool, libraries []LibraryConfig) error {
	if !configIDPattern.MatchString(in.LibraryID) {
		return errors.New("a valid notebook library is required")
	}
	lib, ok := findLibrary(libraries, in.LibraryID)
	if !ok || lib.Type != "notebook" {
		return errors.New("notebook library does not exist")
	}
	if strings.TrimSpace(in.Title) == "" || len(in.Title) > 200 || len(in.Description) > 4000 {
		return errors.New("title is required and must be at most 200 characters; description is limited to 4000")
	}
	if !hexColorPattern.MatchString(in.CoverColor) {
		return errors.New("coverColor must be a hex color")
	}
	if !oneOf(in.CoverStyle, "plain", "linen", "leather", "marbled") || !oneOf(in.BindingStyle, "stapled", "spiral", "casebound", "perfect") || !oneOf(in.PaperStyle, "blank", "ruled", "grid") {
		return errors.New("invalid cover, binding, or paper style")
	}
	if !finiteBetween(in.PageWidthMM, 50, 500) || !finiteBetween(in.PageHeightMM, 50, 500) || !finiteBetween(in.LineSpacingMM, 2, 50) {
		return errors.New("page dimensions or line spacing are outside supported limits")
	}
	count := in.InitialPageCount
	if !creating && in.PageCount != nil {
		count = *in.PageCount
	}
	if count < 1 || count > 2000 {
		return errors.New("page count must be between 1 and 2000")
	}
	return nil
}

func finiteBetween(value, low, high float64) bool {
	return !math.IsNaN(value) && !math.IsInf(value, 0) && value >= low && value <= high
}

const notebookColumns = `id,library_id,title,description,cover_color,cover_style,cover_image_path,binding_style,page_width_mm,page_height_mm,paper_style,line_spacing_mm,page_count,revision,created_at,updated_at`

func scanNotebook(row interface{ Scan(...any) error }) (notebookRecord, error) {
	var n notebookRecord
	err := row.Scan(&n.ID, &n.LibraryID, &n.Title, &n.Description, &n.CoverColor, &n.CoverStyle, &n.CoverImagePath, &n.BindingStyle, &n.PageWidthMM, &n.PageHeightMM, &n.PaperStyle, &n.LineSpacingMM, &n.PageCount, &n.Revision, &n.CreatedAt, &n.UpdatedAt)
	return n, err
}

func (a *App) notebookByID(id string) (notebookRecord, error) {
	return scanNotebook(a.db.QueryRow("SELECT "+notebookColumns+" FROM authored_notebooks WHERE id=?", id))
}

func notebookItem(n notebookRecord) Item {
	assets := map[string][]string{}
	if n.CoverImagePath != "" {
		assets["cover"] = []string{versionedArtworkURL("/api/v1/notebooks/"+n.ID+"/cover", artworkFileRevision(n.CoverImagePath))}
	}
	addedAt := ""
	if created, err := time.Parse(time.RFC3339Nano, n.CreatedAt); err == nil {
		addedAt = formatAddedAt(created.Unix())
	}
	return Item{ID: n.ID, LibraryID: n.LibraryID, Type: "notebook", Title: n.Title, SortTitle: n.Title, AddedAt: addedAt,
		Description: n.Description, Assets: assets, Files: []ItemFile{}, Media: MediaMetadata{Notebook: &NotebookMetadata{
			Description: n.Description, CoverColor: n.CoverColor, CoverStyle: n.CoverStyle, BindingStyle: n.BindingStyle,
			PageWidthMM: n.PageWidthMM, PageHeightMM: n.PageHeightMM, PaperStyle: n.PaperStyle,
			LineSpacingMM: n.LineSpacingMM, PageCount: n.PageCount, Revision: n.Revision, UpdatedAt: n.UpdatedAt,
		}}}
}

func (a *App) notebookItems(libraryID string) ([]Item, error) {
	rows, err := a.db.Query("SELECT "+notebookColumns+" FROM authored_notebooks WHERE library_id=?", libraryID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []Item{}
	for rows.Next() {
		n, err := scanNotebook(rows)
		if err != nil {
			return nil, err
		}
		items = append(items, notebookItem(n))
	}
	return items, rows.Err()
}

func (a *App) createNotebook(in notebookInput) (notebookRecord, error) {
	// Serialize validation and insertion with library deletion. The lifecycle
	// mutex is always acquired before cfgMu, matching scans and admin deletion.
	a.scanMu.Lock()
	defer a.scanMu.Unlock()
	if err := validateNotebookInput(in, true, a.configSnapshot().Libraries); err != nil {
		return notebookRecord{}, err
	}
	id, err := randomID(12)
	if err != nil {
		return notebookRecord{}, err
	}
	now := time.Now().UTC().Format(time.RFC3339Nano)
	tx, err := a.db.Begin()
	if err != nil {
		return notebookRecord{}, err
	}
	defer tx.Rollback()
	_, err = tx.Exec(`INSERT INTO authored_notebooks(`+notebookColumns+`) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`, id, in.LibraryID, strings.TrimSpace(in.Title), in.Description, in.CoverColor, in.CoverStyle, "", in.BindingStyle, in.PageWidthMM, in.PageHeightMM, in.PaperStyle, in.LineSpacingMM, in.InitialPageCount, 1, now, now)
	if err != nil {
		return notebookRecord{}, err
	}
	for i := 0; i < in.InitialPageCount; i++ {
		if _, err = tx.Exec(`INSERT INTO notebook_pages(notebook_id,page_index,strokes_json,revision,created_at,updated_at) VALUES(?,?,?,1,?,?)`, id, i, `{"strokes":[]}`, now, now); err != nil {
			return notebookRecord{}, err
		}
	}
	if err = tx.Commit(); err != nil {
		return notebookRecord{}, err
	}
	return a.notebookByID(id)
}

func (a *App) updateNotebook(id string, in notebookInput) (notebookRecord, error) {
	a.notebookMu.Lock()
	defer a.notebookMu.Unlock()
	tx, err := a.db.Begin()
	if err != nil {
		return notebookRecord{}, err
	}
	defer tx.Rollback()
	current, err := scanNotebook(tx.QueryRow("SELECT "+notebookColumns+" FROM authored_notebooks WHERE id=?", id))
	if err != nil {
		return notebookRecord{}, err
	}
	if in.PageCount == nil {
		in.PageCount = &current.PageCount
	}
	if err := validateNotebookInput(in, false, a.configSnapshot().Libraries); err != nil {
		return notebookRecord{}, err
	}
	if in.PageWidthMM < current.PageWidthMM || in.PageHeightMM < current.PageHeightMM {
		rows, queryErr := tx.Query(`SELECT strokes_json FROM notebook_pages WHERE notebook_id=?`, id)
		if queryErr != nil {
			return notebookRecord{}, queryErr
		}
		for rows.Next() {
			var raw string
			if err = rows.Scan(&raw); err != nil {
				rows.Close()
				return notebookRecord{}, err
			}
			var document inkDocument
			if err = json.Unmarshal([]byte(raw), &document); err != nil || validateInk(document, in.PageWidthMM, in.PageHeightMM) != nil {
				rows.Close()
				return notebookRecord{}, errors.New("page dimensions cannot exclude existing ink")
			}
		}
		if err = rows.Close(); err != nil {
			return notebookRecord{}, err
		}
	}
	count := *in.PageCount
	now := time.Now().UTC().Format(time.RFC3339Nano)
	if count > current.PageCount {
		for i := current.PageCount; i < count; i++ {
			if _, err = tx.Exec(`INSERT INTO notebook_pages(notebook_id,page_index,strokes_json,revision,created_at,updated_at) VALUES(?,?,?,1,?,?)`, id, i, `{"strokes":[]}`, now, now); err != nil {
				return notebookRecord{}, err
			}
		}
	} else if count < current.PageCount {
		if _, err = tx.Exec(`DELETE FROM notebook_pages WHERE notebook_id=? AND page_index>=?`, id, count); err != nil {
			return notebookRecord{}, err
		}
	}
	_, err = tx.Exec(`UPDATE authored_notebooks SET library_id=?,title=?,description=?,cover_color=?,cover_style=?,binding_style=?,page_width_mm=?,page_height_mm=?,paper_style=?,line_spacing_mm=?,page_count=?,revision=revision+1,updated_at=? WHERE id=?`, in.LibraryID, strings.TrimSpace(in.Title), in.Description, in.CoverColor, in.CoverStyle, in.BindingStyle, in.PageWidthMM, in.PageHeightMM, in.PaperStyle, in.LineSpacingMM, count, now, id)
	if err != nil {
		return notebookRecord{}, err
	}
	if err = tx.Commit(); err != nil {
		return notebookRecord{}, err
	}
	return a.notebookByID(id)
}

func (a *App) addNotebookPage(id string) (int, error) {
	a.notebookMu.Lock()
	defer a.notebookMu.Unlock()
	tx, err := a.db.Begin()
	if err != nil {
		return 0, err
	}
	defer tx.Rollback()
	var count int
	if err = tx.QueryRow(`SELECT page_count FROM authored_notebooks WHERE id=?`, id).Scan(&count); err != nil {
		return 0, err
	}
	if count >= 2000 {
		return 0, errors.New("page limit reached")
	}
	now := time.Now().UTC().Format(time.RFC3339Nano)
	if _, err = tx.Exec(`INSERT INTO notebook_pages(notebook_id,page_index,strokes_json,revision,created_at,updated_at) VALUES(?,?,?,1,?,?)`, id, count, `{"strokes":[]}`, now, now); err != nil {
		return 0, err
	}
	if _, err = tx.Exec(`UPDATE authored_notebooks SET page_count=page_count+1,revision=revision+1,updated_at=? WHERE id=?`, now, id); err != nil {
		return 0, err
	}
	return count, tx.Commit()
}

func pageETag(id string, index, revision int) string {
	return fmt.Sprintf(`"notebook-page-%s-%d-r%d"`, id, index, revision)
}

func (a *App) notebookRoutes(w http.ResponseWriter, r *http.Request) {
	rest := strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/v1/notebooks/"), "/")
	parts := strings.Split(rest, "/")
	if len(parts) == 0 || !notebookIDPattern.MatchString(parts[0]) {
		http.NotFound(w, r)
		return
	}
	if len(parts) == 2 && parts[1] == "cover" {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			methodNotAllowed(w, "GET, HEAD")
			return
		}
		a.serveNotebookCover(w, r, parts[0])
		return
	}
	if len(parts) == 2 && parts[1] == "pages" {
		if r.Method != http.MethodPost {
			methodNotAllowed(w, "POST")
			return
		}
		index, err := a.addNotebookPage(parts[0])
		if err != nil {
			writeNotebookError(w, err)
			return
		}
		writeJSON(w, http.StatusCreated, envelope{"cloudshelf/v1", map[string]any{"notebookId": parts[0], "pageIndex": index, "revision": 1}})
		return
	}
	if len(parts) != 3 || parts[1] != "pages" {
		http.NotFound(w, r)
		return
	}
	index, err := strconv.Atoi(parts[2])
	if err != nil || index < 0 || index >= 2000 {
		http.NotFound(w, r)
		return
	}
	switch r.Method {
	case http.MethodGet:
		a.getNotebookPage(w, r, parts[0], index)
	case http.MethodPut:
		a.putNotebookPage(w, r, parts[0], index)
	default:
		w.Header().Set("Allow", "GET, PUT")
		writeJSON(w, http.StatusMethodNotAllowed, envelope{"cloudshelf/v1", map[string]string{"error": "method not allowed"}})
	}
}

func (a *App) getNotebookPage(w http.ResponseWriter, r *http.Request, id string, index int) {
	var raw, updated string
	var revision int
	err := a.db.QueryRow(`SELECT strokes_json,revision,updated_at FROM notebook_pages WHERE notebook_id=? AND page_index=?`, id, index).Scan(&raw, &revision, &updated)
	if err != nil {
		writeNotebookError(w, err)
		return
	}
	etag := pageETag(id, index, revision)
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	var ink any
	_ = json.Unmarshal([]byte(raw), &ink)
	w.Header().Set("ETag", etag)
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]any{"notebookId": id, "pageIndex": index, "revision": revision, "updatedAt": updated, "ink": ink}})
}

func (a *App) putNotebookPage(w http.ResponseWriter, r *http.Request, id string, index int) {
	ifMatch := r.Header.Get("If-Match")
	if ifMatch == "" {
		writeJSON(w, http.StatusPreconditionRequired, envelope{"cloudshelf/v1", map[string]string{"error": "If-Match is required"}})
		return
	}
	reader := http.MaxBytesReader(w, r.Body, maxInkBodyBytes)
	decoder := json.NewDecoder(reader)
	decoder.DisallowUnknownFields()
	var doc inkDocument
	if err := decoder.Decode(&doc); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "invalid ink document"}})
		return
	}
	var extra any
	if err := decoder.Decode(&extra); err != io.EOF {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "invalid ink document"}})
		return
	}
	a.notebookMu.Lock()
	defer a.notebookMu.Unlock()
	var revision int
	var pageWidth, pageHeight float64
	if err := a.db.QueryRow(`SELECT p.revision,n.page_width_mm,n.page_height_mm FROM notebook_pages p JOIN authored_notebooks n ON n.id=p.notebook_id WHERE p.notebook_id=? AND p.page_index=?`, id, index).Scan(&revision, &pageWidth, &pageHeight); err != nil {
		writeNotebookError(w, err)
		return
	}
	if err := validateInk(doc, pageWidth, pageHeight); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}
	if ifMatch != pageETag(id, index, revision) {
		w.Header().Set("ETag", pageETag(id, index, revision))
		writeJSON(w, http.StatusPreconditionFailed, envelope{"cloudshelf/v1", map[string]string{"error": "page revision conflict"}})
		return
	}
	raw, _ := json.Marshal(doc)
	now := time.Now().UTC().Format(time.RFC3339Nano)
	result, err := a.db.Exec(`UPDATE notebook_pages SET strokes_json=?,revision=revision+1,updated_at=? WHERE notebook_id=? AND page_index=? AND revision=?`, string(raw), now, id, index, revision)
	if err != nil {
		writeNotebookError(w, err)
		return
	}
	changed, _ := result.RowsAffected()
	if changed != 1 {
		writeJSON(w, http.StatusPreconditionFailed, envelope{"cloudshelf/v1", map[string]string{"error": "page revision conflict"}})
		return
	}
	etag := pageETag(id, index, revision+1)
	w.Header().Set("ETag", etag)
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]any{"notebookId": id, "pageIndex": index, "revision": revision + 1, "updatedAt": now, "ink": doc}})
}

func validateInk(doc inkDocument, pageWidth, pageHeight float64) error {
	if len(doc.Strokes) > 5000 {
		return errors.New("too many strokes")
	}
	total := 0
	for _, stroke := range doc.Strokes {
		if len(stroke.ID) > 128 || !oneOf(stroke.Tool, "pen", "highlighter", "eraser") || !hexColorPattern.MatchString(stroke.Color) || !finiteBetween(stroke.Width, 0.05, 100) || len(stroke.Points) < 1 || len(stroke.Points) > 10000 {
			return errors.New("invalid stroke")
		}
		total += len(stroke.Points)
		if total > 200000 {
			return errors.New("too many stroke points")
		}
		for _, point := range stroke.Points {
			if !finiteBetween(point.X, 0, pageWidth) || !finiteBetween(point.Y, 0, pageHeight) || point.Pressure != nil && !finiteBetween(*point.Pressure, 0, 1) {
				return errors.New("invalid stroke point")
			}
		}
	}
	return nil
}

func writeNotebookError(w http.ResponseWriter, err error) {
	if errors.Is(err, sql.ErrNoRows) {
		writeJSON(w, http.StatusNotFound, envelope{"cloudshelf/v1", map[string]string{"error": "notebook or page not found"}})
		return
	}
	if strings.Contains(err.Error(), "limit") {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}
	writeJSON(w, http.StatusInternalServerError, envelope{"cloudshelf/v1", map[string]string{"error": "notebook operation failed"}})
}
