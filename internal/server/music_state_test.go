package server

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func musicStateTestApp(t *testing.T) (*App, string, string) {
	t.Helper()
	root := t.TempDir()
	library := filepath.Join(root, "music")
	if err := os.MkdirAll(library, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"one.mp3", "two.mp3"} {
		if err := os.WriteFile(filepath.Join(library, name), taggedMP3(), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	app, err := New(Config{Database: filepath.Join(root, "catalog.db"), Token: "secret", Libraries: []LibraryConfig{{ID: "music", Name: "Music", Type: "music", Path: library}}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { app.Close() })
	return app, stableID("music", "one.mp3"), stableID("music", "two.mp3")
}

func musicStateRequest(t *testing.T, app *App, method, path string, body any) *httptest.ResponseRecorder {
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

func TestMusicStateCRUDOrderingAndValidation(t *testing.T) {
	app, first, second := musicStateTestApp(t)
	if got := musicStateRequest(t, app, http.MethodPut, "/api/v1/music/favorites/"+first, nil); got.Code != http.StatusNoContent {
		t.Fatalf("favorite status=%d body=%s", got.Code, got.Body.String())
	}
	created := musicStateRequest(t, app, http.MethodPost, "/api/v1/music/playlists", map[string]any{"name": "Road trip"})
	if created.Code != http.StatusCreated {
		t.Fatalf("create status=%d body=%s", created.Code, created.Body.String())
	}
	var createBody struct {
		Data musicPlaylistDTO `json:"data"`
	}
	if err := json.Unmarshal(created.Body.Bytes(), &createBody); err != nil {
		t.Fatal(err)
	}
	playlistID := createBody.Data.ID
	if playlistID == "" {
		t.Fatal("playlist ID missing")
	}
	replaced := musicStateRequest(t, app, http.MethodPut, "/api/v1/music/playlists/"+playlistID+"/tracks", map[string]any{"trackIds": []string{second, first}})
	if replaced.Code != http.StatusOK {
		t.Fatalf("replace status=%d body=%s", replaced.Code, replaced.Body.String())
	}
	for _, id := range []string{first, second, first} {
		if response := musicStateRequest(t, app, http.MethodPost, "/api/v1/music/history", map[string]any{"trackId": id}); response.Code != http.StatusCreated {
			t.Fatalf("history status=%d body=%s", response.Code, response.Body.String())
		}
	}
	stateResponse := musicStateRequest(t, app, http.MethodGet, "/api/v1/music/state", nil)
	var stateBody struct {
		Data musicStateDTO `json:"data"`
	}
	if err := json.Unmarshal(stateResponse.Body.Bytes(), &stateBody); err != nil {
		t.Fatal(err)
	}
	state := stateBody.Data
	if stateResponse.Code != http.StatusOK || len(state.Favorites) != 1 || state.Favorites[0] != first || len(state.Playlists) != 1 || state.Playlists[0].ID != playlistID || len(state.Playlists[0].TrackIDs) != 2 || state.Playlists[0].TrackIDs[0] != second || state.Playlists[0].TrackIDs[1] != first || len(state.History) != 3 || state.History[0].TrackID != first {
		t.Fatalf("unexpected state: %#v", state)
	}
	invalid := musicStateRequest(t, app, http.MethodPut, "/api/v1/music/playlists/"+playlistID+"/tracks", map[string]any{"trackIds": []string{first, first}})
	if invalid.Code != http.StatusBadRequest {
		t.Fatalf("duplicate status=%d body=%s", invalid.Code, invalid.Body.String())
	}
	nonMusic := musicStateRequest(t, app, http.MethodPut, "/api/v1/music/favorites/not-current", nil)
	if nonMusic.Code != http.StatusNotFound {
		t.Fatalf("missing favorite status=%d body=%s", nonMusic.Code, nonMusic.Body.String())
	}
	renamed := musicStateRequest(t, app, http.MethodPut, "/api/v1/music/playlists/"+playlistID, map[string]any{"name": "Renamed"})
	if renamed.Code != http.StatusOK || !bytes.Contains(renamed.Body.Bytes(), []byte(`"id":"`+playlistID+`"`)) || !bytes.Contains(renamed.Body.Bytes(), []byte(`"name":"Renamed"`)) {
		t.Fatalf("rename did not preserve ID: status=%d body=%s", renamed.Code, renamed.Body.String())
	}
	if deleted := musicStateRequest(t, app, http.MethodDelete, "/api/v1/music/playlists/"+playlistID, nil); deleted.Code != http.StatusNoContent {
		t.Fatalf("delete status=%d body=%s", deleted.Code, deleted.Body.String())
	}
	afterDelete, stateErr := app.musicState()
	if stateErr != nil || len(afterDelete.Playlists) != 0 {
		t.Fatalf("playlist remained after delete: state=%#v err=%v", afterDelete, stateErr)
	}
}

func TestMusicStateCascadesWhenCatalogTrackDisappears(t *testing.T) {
	app, first, _ := musicStateTestApp(t)
	created := musicStateRequest(t, app, http.MethodPost, "/api/v1/music/playlists", map[string]any{"name": "Saved"})
	var body struct {
		Data musicPlaylistDTO `json:"data"`
	}
	if err := json.Unmarshal(created.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	musicStateRequest(t, app, http.MethodPut, "/api/v1/music/favorites/"+first, nil)
	musicStateRequest(t, app, http.MethodPut, "/api/v1/music/playlists/"+body.Data.ID+"/tracks", map[string]any{"trackIds": []string{first}})
	musicStateRequest(t, app, http.MethodPost, "/api/v1/music/history", map[string]any{"trackId": first})
	if _, err := app.db.Exec("DELETE FROM items WHERE id=?", first); err != nil {
		t.Fatal(err)
	}
	state, err := app.musicState()
	if err != nil {
		t.Fatal(err)
	}
	if len(state.Favorites) != 0 || len(state.History) != 0 || len(state.Playlists) != 1 || len(state.Playlists[0].TrackIDs) != 0 {
		t.Fatalf("stale references remained: %#v", state)
	}
}
