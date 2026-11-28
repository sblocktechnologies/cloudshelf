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
)

const maxActivityBodyBytes = 64 * 1024

var activityIDPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{16,64}$`)

type activitySessionDTO struct {
	ID                    string  `json:"id"`
	ItemID                string  `json:"itemId"`
	ItemTitle             string  `json:"itemTitle"`
	ItemCoverURL          string  `json:"itemCoverUrl,omitempty"`
	Kind                  string  `json:"kind"`
	StartedAt             string  `json:"startedAt"`
	EndedAt               string  `json:"endedAt"`
	TimezoneOffsetMinutes int     `json:"timezoneOffsetMinutes"`
	ActiveSeconds         int64   `json:"activeSeconds"`
	Source                string  `json:"source"`
	DeviceID              string  `json:"deviceId"`
	Note                  string  `json:"note,omitempty"`
	CreatedAt             string  `json:"createdAt"`
	UpdatedAt             string  `json:"updatedAt"`
	DeletedAt             *string `json:"deletedAt,omitempty"`
	Revision              int64   `json:"revision"`
}

func (a *App) activityRoutes(w http.ResponseWriter, r *http.Request) {
	path := strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/v1/activity"), "/")
	if path == "sessions" && r.Method == http.MethodGet {
		a.listActivitySessions(w, r)
		return
	}
	if strings.HasPrefix(path, "sessions/") && r.Method == http.MethodPut {
		a.putActivitySession(w, r, strings.TrimPrefix(path, "sessions/"))
		return
	}
	http.NotFound(w, r)
}

func (a *App) listActivitySessions(w http.ResponseWriter, _ *http.Request) {
	rows, err := a.db.Query(`SELECT id,item_id,item_title,item_cover_url,kind,started_at,ended_at,timezone_offset_minutes,active_seconds,source,device_id,note,created_at,updated_at,deleted_at,revision FROM activity_sessions ORDER BY started_at DESC,id`)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer rows.Close()
	values := []activitySessionDTO{}
	for rows.Next() {
		value, scanErr := scanActivitySession(rows)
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

func (a *App) putActivitySession(w http.ResponseWriter, r *http.Request, id string) {
	if !activityIDPattern.MatchString(id) || strings.Contains(id, "/") {
		http.NotFound(w, r)
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxActivityBodyBytes))
	if err != nil {
		http.Error(w, "activity payload is too large", http.StatusRequestEntityTooLarge)
		return
	}
	var incoming activitySessionDTO
	decoder := json.NewDecoder(strings.NewReader(string(body)))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&incoming); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "invalid activity session"}})
		return
	}
	if incoming.ID != id {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "activity session ID does not match the route"}})
		return
	}
	if err := validateActivitySession(incoming); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}

	tx, err := a.db.Begin()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer tx.Rollback()
	current, err := activitySessionByID(tx, id)
	now := time.Now().UTC().Format(time.RFC3339Nano)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		if incoming.Revision != 0 {
			writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "activity session revision is stale"}})
			return
		}
		incoming.CreatedAt = now
		incoming.UpdatedAt = now
		incoming.Revision = 1
		_, err = tx.Exec(`INSERT INTO activity_sessions(id,item_id,item_title,item_cover_url,kind,started_at,ended_at,timezone_offset_minutes,active_seconds,source,device_id,note,created_at,updated_at,deleted_at,revision) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`, activityArguments(incoming)...)
	case err != nil:
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	case activityPayloadEqual(current, incoming):
		incoming = current
	case incoming.Revision != current.Revision:
		writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "activity session revision is stale"}})
		return
	default:
		incoming.CreatedAt = current.CreatedAt
		incoming.UpdatedAt = now
		incoming.Revision = current.Revision + 1
		_, err = tx.Exec(`UPDATE activity_sessions SET item_id=?,item_title=?,item_cover_url=?,kind=?,started_at=?,ended_at=?,timezone_offset_minutes=?,active_seconds=?,source=?,device_id=?,note=?,created_at=?,updated_at=?,deleted_at=?,revision=? WHERE id=?`,
			incoming.ItemID, incoming.ItemTitle, incoming.ItemCoverURL, incoming.Kind, incoming.StartedAt, incoming.EndedAt, incoming.TimezoneOffsetMinutes, incoming.ActiveSeconds, incoming.Source, incoming.DeviceID, incoming.Note, incoming.CreatedAt, incoming.UpdatedAt, incoming.DeletedAt, incoming.Revision, incoming.ID)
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

func validateActivitySession(value activitySessionDTO) error {
	if !activityIDPattern.MatchString(value.ID) || value.ItemID == "" || len(value.ItemID) > 128 || value.DeviceID == "" || len(value.DeviceID) > 128 {
		return errors.New("activity identity is invalid")
	}
	if strings.TrimSpace(value.ItemTitle) == "" || len(value.ItemTitle) > 500 || len(value.ItemCoverURL) > 2048 || len(value.Note) > 1000 {
		return errors.New("activity text is invalid")
	}
	if value.Kind != "read" && value.Kind != "play" && value.Kind != "watch" && value.Kind != "listen" && value.Kind != "create" {
		return errors.New("activity kind is invalid")
	}
	if value.Source != "automatic" && value.Source != "manual" && value.Source != "timer" {
		return errors.New("activity source is invalid")
	}
	start, err := time.Parse(time.RFC3339Nano, value.StartedAt)
	if err != nil {
		return errors.New("activity start time is invalid")
	}
	end, err := time.Parse(time.RFC3339Nano, value.EndedAt)
	if err != nil || end.Before(start) || end.Sub(start) > 7*24*time.Hour {
		return errors.New("activity end time is invalid")
	}
	if value.ActiveSeconds < 60 || value.ActiveSeconds > 24*60*60 || value.ActiveSeconds > int64(end.Sub(start)/time.Second)+60 {
		return errors.New("activity duration is invalid")
	}
	if value.TimezoneOffsetMinutes < -14*60 || value.TimezoneOffsetMinutes > 14*60 || value.Revision < 0 {
		return errors.New("activity metadata is invalid")
	}
	if value.DeletedAt != nil {
		if _, err := time.Parse(time.RFC3339Nano, *value.DeletedAt); err != nil {
			return errors.New("activity deletion time is invalid")
		}
	}
	return nil
}

func activityArguments(value activitySessionDTO) []any {
	return []any{value.ID, value.ItemID, value.ItemTitle, value.ItemCoverURL, value.Kind, value.StartedAt, value.EndedAt, value.TimezoneOffsetMinutes, value.ActiveSeconds, value.Source, value.DeviceID, value.Note, value.CreatedAt, value.UpdatedAt, value.DeletedAt, value.Revision}
}

func activitySessionByID(tx *sql.Tx, id string) (activitySessionDTO, error) {
	return scanActivitySession(tx.QueryRow(`SELECT id,item_id,item_title,item_cover_url,kind,started_at,ended_at,timezone_offset_minutes,active_seconds,source,device_id,note,created_at,updated_at,deleted_at,revision FROM activity_sessions WHERE id=?`, id))
}

type activityScanner interface{ Scan(...any) error }

func scanActivitySession(row activityScanner) (activitySessionDTO, error) {
	var value activitySessionDTO
	var deleted sql.NullString
	err := row.Scan(&value.ID, &value.ItemID, &value.ItemTitle, &value.ItemCoverURL, &value.Kind, &value.StartedAt, &value.EndedAt, &value.TimezoneOffsetMinutes, &value.ActiveSeconds, &value.Source, &value.DeviceID, &value.Note, &value.CreatedAt, &value.UpdatedAt, &deleted, &value.Revision)
	if deleted.Valid {
		value.DeletedAt = &deleted.String
	}
	return value, err
}

func activityPayloadEqual(left, right activitySessionDTO) bool {
	deleted := func(value *string) string {
		if value == nil {
			return ""
		}
		return *value
	}
	return left.ID == right.ID && left.ItemID == right.ItemID && left.ItemTitle == right.ItemTitle && left.ItemCoverURL == right.ItemCoverURL && left.Kind == right.Kind && left.StartedAt == right.StartedAt && left.EndedAt == right.EndedAt && left.TimezoneOffsetMinutes == right.TimezoneOffsetMinutes && left.ActiveSeconds == right.ActiveSeconds && left.Source == right.Source && left.DeviceID == right.DeviceID && left.Note == right.Note && deleted(left.DeletedAt) == deleted(right.DeletedAt)
}
