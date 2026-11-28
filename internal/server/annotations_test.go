package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func testAnnotation() bookAnnotationDTO {
	return bookAnnotationDTO{
		ID: "note_1234567890abcd", ItemID: "book-1", ContentSHA256: strings.Repeat("a", 64), ChapterHref: "OEBPS/ch1.xhtml",
		StartToken: 10, EndToken: 14, Quote: "It was a bright cold day", Color: "yellow", DeviceID: "mac-1",
	}
}

func decodeAnnotation(t *testing.T, body []byte) bookAnnotationDTO {
	t.Helper()
	var out struct {
		Data bookAnnotationDTO `json:"data"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		t.Fatal(err)
	}
	return out.Data
}

func TestBookAnnotationsCreateUpdateConflictRetryAndTombstone(t *testing.T) {
	app := activityTestApp(t)
	value := testAnnotation()
	path := "/api/v1/books/book-1/annotations/" + value.ID
	created := activityRequest(t, app, http.MethodPut, path, value)
	if created.Code != http.StatusOK {
		t.Fatalf("create=%d %s", created.Code, created.Body.String())
	}
	first := decodeAnnotation(t, created.Body.Bytes())
	if first.Revision != 1 || first.CreatedAt == "" || first.UpdatedAt == "" {
		t.Fatalf("created=%#v", first)
	}
	// An identical retry of the create is idempotent.
	if retry := activityRequest(t, app, http.MethodPut, path, value); retry.Code != http.StatusOK || decodeAnnotation(t, retry.Body.Bytes()).Revision != 1 {
		t.Fatalf("retry=%d %s", retry.Code, retry.Body.String())
	}

	edited := first
	edited.Note, edited.Color = "Orwell's opening", "green"
	saved := activityRequest(t, app, http.MethodPut, path, edited)
	second := decodeAnnotation(t, saved.Body.Bytes())
	if saved.Code != http.StatusOK || second.Revision != 2 || second.CreatedAt != first.CreatedAt || second.Note != "Orwell's opening" {
		t.Fatalf("update=%d %s", saved.Code, saved.Body.String())
	}

	stale := first
	stale.Note = "lost edit"
	if conflict := activityRequest(t, app, http.MethodPut, path, stale); conflict.Code != http.StatusConflict {
		t.Fatalf("stale=%d %s", conflict.Code, conflict.Body.String())
	}

	deleted := second
	when := "2026-10-23T06:00:00Z"
	deleted.DeletedAt = &when
	gone := activityRequest(t, app, http.MethodPut, path, deleted)
	if gone.Code != http.StatusOK || decodeAnnotation(t, gone.Body.Bytes()).DeletedAt == nil {
		t.Fatalf("delete=%d %s", gone.Code, gone.Body.String())
	}

	list := activityRequest(t, app, http.MethodGet, "/api/v1/books/book-1/annotations", nil)
	var listed struct {
		Data []bookAnnotationDTO `json:"data"`
	}
	if err := json.Unmarshal(list.Body.Bytes(), &listed); err != nil || len(listed.Data) != 1 || listed.Data[0].DeletedAt == nil || listed.Data[0].Revision != 3 {
		t.Fatalf("list=%d %s", list.Code, list.Body.String())
	}
	other := activityRequest(t, app, http.MethodGet, "/api/v1/books/book-2/annotations", nil)
	if !strings.Contains(other.Body.String(), `"data":[]`) {
		t.Fatalf("other book=%s", other.Body.String())
	}
}

func TestBookAnnotationValidationAndAuthentication(t *testing.T) {
	app := activityTestApp(t)
	cases := map[string]func(*bookAnnotationDTO){
		"bad color":        func(v *bookAnnotationDTO) { v.Color = "red" },
		"reversed range":   func(v *bookAnnotationDTO) { v.StartToken, v.EndToken = 9, 3 },
		"negative token":   func(v *bookAnnotationDTO) { v.StartToken = -1 },
		"blank quote":      func(v *bookAnnotationDTO) { v.Quote = "  " },
		"bad sha":          func(v *bookAnnotationDTO) { v.ContentSHA256 = "ABC" },
		"absolute href":    func(v *bookAnnotationDTO) { v.ChapterHref = "/etc/passwd" },
		"traversal href":   func(v *bookAnnotationDTO) { v.ChapterHref = "OEBPS/../x.xhtml" },
		"no device":        func(v *bookAnnotationDTO) { v.DeviceID = "" },
		"long note":        func(v *bookAnnotationDTO) { v.Note = strings.Repeat("n", 10001) },
		"bad deletion":     func(v *bookAnnotationDTO) { s := "yesterday"; v.DeletedAt = &s },
		"wrong item":       func(v *bookAnnotationDTO) { v.ItemID = "book-2" },
		"negative version": func(v *bookAnnotationDTO) { v.Revision = -1 },
	}
	for name, mutate := range cases {
		value := testAnnotation()
		mutate(&value)
		if response := activityRequest(t, app, http.MethodPut, "/api/v1/books/book-1/annotations/"+testAnnotation().ID, value); response.Code != http.StatusBadRequest {
			t.Errorf("%s: status=%d %s", name, response.Code, response.Body.String())
		}
	}
	unknown := activityRequest(t, app, http.MethodPut, "/api/v1/books/book-1/annotations/"+testAnnotation().ID, map[string]any{"id": testAnnotation().ID, "extra": 1})
	if unknown.Code != http.StatusBadRequest {
		t.Fatalf("unknown field=%d", unknown.Code)
	}
	if short := activityRequest(t, app, http.MethodPut, "/api/v1/books/book-1/annotations/short", testAnnotation()); short.Code != http.StatusNotFound {
		t.Fatalf("short id=%d", short.Code)
	}
	req := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-1/annotations", nil)
	response := httptest.NewRecorder()
	app.Handler().ServeHTTP(response, req)
	if response.Code != http.StatusUnauthorized {
		t.Fatalf("unauthorized=%d", response.Code)
	}
	caps := activityRequest(t, app, http.MethodGet, "/api/v1/capabilities", nil)
	if !strings.Contains(caps.Body.String(), "book-annotations") {
		t.Fatal("capability missing")
	}
}
