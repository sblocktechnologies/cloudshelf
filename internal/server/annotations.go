package server

import (
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"
)

// Book annotations are highlights and notes anchored to word ordinals from the shared reader
// tokenizer (clients/reader/cloudshelf-reader.js), the same ordinals narration timings use, so
// every client paints the same words. The server keeps one private history with tombstones and
// revision-checked writes, like activity sessions.

const maxAnnotationBodyBytes = 64 * 1024

var (
	annotationIDPattern  = regexp.MustCompile(`^[A-Za-z0-9_-]{16,64}$`)
	annotationSHAPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)
	annotationColors     = map[string]bool{"yellow": true, "green": true, "blue": true, "pink": true, "underline": true}
)

type bookAnnotationDTO struct {
	ID            string  `json:"id"`
	ItemID        string  `json:"itemId"`
	ContentSHA256 string  `json:"contentSha256"`
	ChapterHref   string  `json:"chapterHref"`
	StartToken    int64   `json:"startToken"`
	EndToken      int64   `json:"endToken"`
	Quote         string  `json:"quote"`
	Color         string  `json:"color"`
	Note          string  `json:"note,omitempty"`
	DeviceID      string  `json:"deviceId"`
	CreatedAt     string  `json:"createdAt,omitempty"`
	UpdatedAt     string  `json:"updatedAt,omitempty"`
	DeletedAt     *string `json:"deletedAt,omitempty"`
	Revision      int64   `json:"revision"`
}

// bookAnnotationRoutes serves /api/v1/books/{itemID}/annotations[/{annotationID}].
func (a *App) bookAnnotationRoutes(w http.ResponseWriter, r *http.Request) {
	parts := strings.Split(strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/v1/books/"), "/"), "/")
	if len(parts) < 2 || parts[1] != "annotations" || parts[0] == "" || len(parts[0]) > 128 {
		http.NotFound(w, r)
		return
	}
	switch {
	case len(parts) == 2 && r.Method == http.MethodGet:
		a.listBookAnnotations(w, parts[0])
	case len(parts) == 3 && r.Method == http.MethodPut:
		a.putBookAnnotation(w, r, parts[0], parts[2])
	default:
		http.NotFound(w, r)
	}
}

func (a *App) listBookAnnotations(w http.ResponseWriter, itemID string) {
	rows, err := a.db.Query(`SELECT `+annotationColumns+` FROM book_annotations WHERE item_id=? ORDER BY chapter_href,start_token,id`, itemID)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer rows.Close()
	values := []bookAnnotationDTO{}
	for rows.Next() {
		value, scanErr := scanBookAnnotation(rows)
		if scanErr != nil {
			http.Error(w, scanErr.Error(), http.StatusInternalServerError)
			return
		}
		values = append(values, value)
	}
	if err := rows.Err(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", values})
}

func (a *App) putBookAnnotation(w http.ResponseWriter, r *http.Request, itemID, id string) {
	if !annotationIDPattern.MatchString(id) {
		http.NotFound(w, r)
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxAnnotationBodyBytes))
	if err != nil {
		http.Error(w, "annotation payload is too large", http.StatusRequestEntityTooLarge)
		return
	}
	var incoming bookAnnotationDTO
	decoder := json.NewDecoder(strings.NewReader(string(body)))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&incoming); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "invalid annotation"}})
		return
	}
	if incoming.ID != id || incoming.ItemID != itemID {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "annotation identity does not match the route"}})
		return
	}
	if err := validateBookAnnotation(incoming); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}

	tx, err := a.db.Begin()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer tx.Rollback()
	current, err := scanBookAnnotation(tx.QueryRow(`SELECT `+annotationColumns+` FROM book_annotations WHERE id=?`, id))
	now := time.Now().UTC().Format(time.RFC3339Nano)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		if incoming.Revision != 0 {
			writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "annotation revision is stale"}})
			return
		}
		incoming.CreatedAt, incoming.UpdatedAt, incoming.Revision = now, now, 1
		_, err = tx.Exec(`INSERT INTO book_annotations(`+annotationColumns+`) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)`, annotationArguments(incoming)...)
	case err != nil:
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	case current.ItemID != incoming.ItemID:
		writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "annotation belongs to another book"}})
		return
	case bookAnnotationPayloadEqual(current, incoming):
		// An identical retry, including one with a stale revision, returns the stored row.
		incoming = current
	case incoming.Revision != current.Revision:
		writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "annotation revision is stale"}})
		return
	default:
		incoming.CreatedAt, incoming.UpdatedAt, incoming.Revision = current.CreatedAt, now, current.Revision+1
		args := append(annotationArguments(incoming)[1:], incoming.ID)
		_, err = tx.Exec(`UPDATE book_annotations SET item_id=?,content_sha256=?,chapter_href=?,start_token=?,end_token=?,quote=?,color=?,note=?,device_id=?,created_at=?,updated_at=?,deleted_at=?,revision=? WHERE id=?`, args...)
	}
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if err := tx.Commit(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", incoming})
}

func validateBookAnnotation(value bookAnnotationDTO) error {
	if !annotationIDPattern.MatchString(value.ID) || value.ItemID == "" || len(value.ItemID) > 128 || value.DeviceID == "" || len(value.DeviceID) > 128 {
		return errors.New("annotation identity is invalid")
	}
	if !annotationSHAPattern.MatchString(value.ContentSHA256) {
		return errors.New("annotation content SHA-256 is invalid")
	}
	href := value.ChapterHref
	if href == "" || len(href) > 1024 || strings.HasPrefix(href, "/") || strings.Contains(href, "..") || strings.Contains(href, "\\") || strings.ContainsAny(href, "\x00\r\n") {
		return errors.New("annotation chapter is invalid")
	}
	if value.StartToken < 0 || value.EndToken < value.StartToken || value.EndToken-value.StartToken > 20000 || value.EndToken > 10_000_000 {
		return errors.New("annotation range is invalid")
	}
	if strings.TrimSpace(value.Quote) == "" || utf8.RuneCountInString(value.Quote) > 4000 || utf8.RuneCountInString(value.Note) > 10000 || !utf8.ValidString(value.Quote) || !utf8.ValidString(value.Note) {
		return errors.New("annotation text is invalid")
	}
	if !annotationColors[value.Color] {
		return errors.New("annotation color is invalid")
	}
	if value.Revision < 0 {
		return errors.New("annotation revision is invalid")
	}
	if value.DeletedAt != nil {
		if _, err := time.Parse(time.RFC3339Nano, *value.DeletedAt); err != nil {
			return errors.New("annotation deletion time is invalid")
		}
	}
	return nil
}

const annotationColumns = `id,item_id,content_sha256,chapter_href,start_token,end_token,quote,color,note,device_id,created_at,updated_at,deleted_at,revision`

func annotationArguments(v bookAnnotationDTO) []any {
	return []any{v.ID, v.ItemID, v.ContentSHA256, v.ChapterHref, v.StartToken, v.EndToken, v.Quote, v.Color, v.Note, v.DeviceID, v.CreatedAt, v.UpdatedAt, v.DeletedAt, v.Revision}
}

func scanBookAnnotation(row activityScanner) (bookAnnotationDTO, error) {
	var v bookAnnotationDTO
	var deleted sql.NullString
	err := row.Scan(&v.ID, &v.ItemID, &v.ContentSHA256, &v.ChapterHref, &v.StartToken, &v.EndToken, &v.Quote, &v.Color, &v.Note, &v.DeviceID, &v.CreatedAt, &v.UpdatedAt, &deleted, &v.Revision)
	if deleted.Valid {
		v.DeletedAt = &deleted.String
	}
	return v, err
}

func bookAnnotationPayloadEqual(left, right bookAnnotationDTO) bool {
	deleted := func(value *string) string {
		if value == nil {
			return ""
		}
		return *value
	}
	return left.ID == right.ID && left.ItemID == right.ItemID && left.ContentSHA256 == right.ContentSHA256 && left.ChapterHref == right.ChapterHref &&
		left.StartToken == right.StartToken && left.EndToken == right.EndToken && left.Quote == right.Quote && left.Color == right.Color &&
		left.Note == right.Note && left.DeviceID == right.DeviceID && deleted(left.DeletedAt) == deleted(right.DeletedAt)
}
