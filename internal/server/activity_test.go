package server

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"
)

func activityTestApp(t *testing.T) *App {
	t.Helper()
	app, err := New(Config{Database: filepath.Join(t.TempDir(), "catalog.db"), Token: "secret"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = app.Close() })
	return app
}

func activityRequest(t *testing.T, app *App, method, path string, body any) *httptest.ResponseRecorder {
	t.Helper()
	var encoded []byte
	if body != nil {
		var err error
		encoded, err = json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
	}
	req := httptest.NewRequest(method, path, bytes.NewReader(encoded))
	req.Header.Set("Authorization", "Bearer secret")
	req.Header.Set("Content-Type", "application/json")
	response := httptest.NewRecorder()
	app.Handler().ServeHTTP(response, req)
	return response
}

func TestActivitySessionsCreateUpdateConflictAndTombstone(t *testing.T) {
	app := activityTestApp(t)
	start := time.Date(2026, 9, 19, 18, 0, 0, 0, time.UTC)
	value := activitySessionDTO{
		ID: "session_1234567890", ItemID: "item-1", ItemTitle: "A Book", Kind: "read",
		StartedAt: start.Format(time.RFC3339Nano), EndedAt: start.Add(45 * time.Minute).Format(time.RFC3339Nano),
		TimezoneOffsetMinutes: -240, ActiveSeconds: 2700, Source: "manual", DeviceID: "device-1", Note: "Chapter 3",
	}
	created := activityRequest(t, app, http.MethodPut, "/api/v1/activity/sessions/"+value.ID, value)
	if created.Code != http.StatusOK {
		t.Fatalf("create status=%d body=%s", created.Code, created.Body.String())
	}
	var createdBody struct {
		Data activitySessionDTO `json:"data"`
	}
	if err := json.Unmarshal(created.Body.Bytes(), &createdBody); err != nil {
		t.Fatal(err)
	}
	if createdBody.Data.Revision != 1 || createdBody.Data.CreatedAt == "" {
		t.Fatalf("unexpected created session: %#v", createdBody.Data)
	}

	updated := createdBody.Data
	updated.Note = "Chapter 3 and 4"
	saved := activityRequest(t, app, http.MethodPut, "/api/v1/activity/sessions/"+value.ID, updated)
	if saved.Code != http.StatusOK {
		t.Fatalf("update status=%d body=%s", saved.Code, saved.Body.String())
	}
	var savedBody struct {
		Data activitySessionDTO `json:"data"`
	}
	if err := json.Unmarshal(saved.Body.Bytes(), &savedBody); err != nil {
		t.Fatal(err)
	}
	if savedBody.Data.Revision != 2 || savedBody.Data.Note != updated.Note {
		t.Fatalf("unexpected update: %#v", savedBody.Data)
	}

	stale := updated
	stale.Note = "stale"
	if response := activityRequest(t, app, http.MethodPut, "/api/v1/activity/sessions/"+value.ID, stale); response.Code != http.StatusConflict {
		t.Fatalf("stale status=%d body=%s", response.Code, response.Body.String())
	}

	deletedAt := start.Add(time.Hour).Format(time.RFC3339Nano)
	tombstone := savedBody.Data
	tombstone.DeletedAt = &deletedAt
	deleted := activityRequest(t, app, http.MethodPut, "/api/v1/activity/sessions/"+value.ID, tombstone)
	if deleted.Code != http.StatusOK {
		t.Fatalf("delete status=%d body=%s", deleted.Code, deleted.Body.String())
	}

	list := activityRequest(t, app, http.MethodGet, "/api/v1/activity/sessions", nil)
	var listBody struct {
		Data []activitySessionDTO `json:"data"`
	}
	if err := json.Unmarshal(list.Body.Bytes(), &listBody); err != nil {
		t.Fatal(err)
	}
	if list.Code != http.StatusOK || len(listBody.Data) != 1 || listBody.Data[0].DeletedAt == nil || listBody.Data[0].Revision != 3 {
		t.Fatalf("unexpected list: status=%d data=%#v", list.Code, listBody.Data)
	}
}

func TestActivitySessionValidationAndAuthentication(t *testing.T) {
	app := activityTestApp(t)
	start := time.Now().UTC()
	value := activitySessionDTO{ID: "session_1234567890", ItemID: "item", ItemTitle: "Title", Kind: "play", StartedAt: start.Format(time.RFC3339Nano), EndedAt: start.Add(time.Minute).Format(time.RFC3339Nano), ActiveSeconds: 60, Source: "timer", DeviceID: "device"}
	value.ActiveSeconds = 121
	invalid := activityRequest(t, app, http.MethodPut, "/api/v1/activity/sessions/"+value.ID, value)
	if invalid.Code != http.StatusBadRequest {
		t.Fatalf("invalid status=%d body=%s", invalid.Code, invalid.Body.String())
	}

	req := httptest.NewRequest(http.MethodGet, "/api/v1/activity/sessions", nil)
	response := httptest.NewRecorder()
	app.Handler().ServeHTTP(response, req)
	if response.Code != http.StatusUnauthorized {
		t.Fatalf("unauthorized status=%d", response.Code)
	}
}
