package server

import (
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

const (
	maxMusicPlaylists      = 100
	maxMusicPlaylistTracks = 1000
	maxMusicHistory        = 500
	maxMusicStateBody      = 256 << 10
)

type musicPlaylistDTO struct {
	ID        string   `json:"id"`
	Name      string   `json:"name"`
	TrackIDs  []string `json:"trackIds"`
	CreatedAt string   `json:"createdAt"`
	UpdatedAt string   `json:"updatedAt"`
}

type musicHistoryDTO struct {
	ID       int64  `json:"id"`
	TrackID  string `json:"trackId"`
	PlayedAt string `json:"playedAt"`
}

type musicStateDTO struct {
	Favorites []string           `json:"favorites"`
	Playlists []musicPlaylistDTO `json:"playlists"`
	History   []musicHistoryDTO  `json:"history"`
}

func (a *App) musicStateRoutes(w http.ResponseWriter, r *http.Request) {
	rest := strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/v1/music/"), "/")
	parts := strings.Split(rest, "/")
	if rest == "state" && r.Method == http.MethodGet {
		a.writeMusicState(w)
		return
	}
	if len(parts) == 2 && parts[0] == "favorites" {
		a.musicFavorite(w, r, parts[1])
		return
	}
	if rest == "playlists" && r.Method == http.MethodPost {
		a.createMusicPlaylist(w, r)
		return
	}
	if len(parts) >= 2 && parts[0] == "playlists" {
		if len(parts) == 2 {
			a.musicPlaylist(w, r, parts[1])
			return
		}
		if len(parts) == 3 && parts[2] == "tracks" && r.Method == http.MethodPut {
			a.replaceMusicPlaylistTracks(w, r, parts[1])
			return
		}
	}
	if rest == "history" && r.Method == http.MethodPost {
		a.recordMusicHistory(w, r)
		return
	}
	if rest == "history" && r.Method == http.MethodDelete {
		if _, err := a.db.Exec("DELETE FROM music_play_history"); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusNoContent)
		return
	}
	http.NotFound(w, r)
}

func (a *App) writeMusicState(w http.ResponseWriter) {
	state, err := a.musicState()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", state})
}

func (a *App) musicState() (musicStateDTO, error) {
	state := musicStateDTO{Favorites: []string{}, Playlists: []musicPlaylistDTO{}, History: []musicHistoryDTO{}}
	rows, err := a.db.Query("SELECT item_id FROM music_favorites ORDER BY created_at DESC, item_id")
	if err != nil {
		return state, err
	}
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return state, err
		}
		state.Favorites = append(state.Favorites, id)
	}
	if err := rows.Close(); err != nil {
		return state, err
	}
	rows, err = a.db.Query("SELECT id,name,created_at,updated_at FROM music_playlists ORDER BY created_at, id")
	if err != nil {
		return state, err
	}
	for rows.Next() {
		var playlist musicPlaylistDTO
		if err := rows.Scan(&playlist.ID, &playlist.Name, &playlist.CreatedAt, &playlist.UpdatedAt); err != nil {
			rows.Close()
			return state, err
		}
		playlist.TrackIDs = []string{}
		state.Playlists = append(state.Playlists, playlist)
	}
	if err := rows.Close(); err != nil {
		return state, err
	}
	for index := range state.Playlists {
		trackRows, queryErr := a.db.Query("SELECT item_id FROM music_playlist_tracks WHERE playlist_id=? ORDER BY position, item_id", state.Playlists[index].ID)
		if queryErr != nil {
			return state, queryErr
		}
		for trackRows.Next() {
			var id string
			if scanErr := trackRows.Scan(&id); scanErr != nil {
				trackRows.Close()
				return state, scanErr
			}
			state.Playlists[index].TrackIDs = append(state.Playlists[index].TrackIDs, id)
		}
		if closeErr := trackRows.Close(); closeErr != nil {
			return state, closeErr
		}
	}
	rows, err = a.db.Query("SELECT id,item_id,played_at FROM music_play_history ORDER BY played_at DESC, id DESC LIMIT ?", maxMusicHistory)
	if err != nil {
		return state, err
	}
	defer rows.Close()
	for rows.Next() {
		var entry musicHistoryDTO
		if err := rows.Scan(&entry.ID, &entry.TrackID, &entry.PlayedAt); err != nil {
			return state, err
		}
		state.History = append(state.History, entry)
	}
	return state, rows.Err()
}

func (a *App) musicFavorite(w http.ResponseWriter, r *http.Request, trackID string) {
	if trackID == "" {
		http.NotFound(w, r)
		return
	}
	switch r.Method {
	case http.MethodPut:
		if err := a.requireMusicTrack(trackID); err != nil {
			writeMusicReferenceError(w, err)
			return
		}
		_, err := a.db.Exec("INSERT INTO music_favorites(item_id,created_at) VALUES(?,?) ON CONFLICT(item_id) DO NOTHING", trackID, time.Now().UTC().Format(time.RFC3339Nano))
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	case http.MethodDelete:
		if _, err := a.db.Exec("DELETE FROM music_favorites WHERE item_id=?", trackID); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		w.Header().Set("Allow", "PUT, DELETE")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (a *App) createMusicPlaylist(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name string `json:"name"`
	}
	if err := decodeMusicStateBody(r, &body); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}
	name, err := validPlaylistName(body.Name)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}
	var count int
	if err := a.db.QueryRow("SELECT count(*) FROM music_playlists").Scan(&count); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if count >= maxMusicPlaylists {
		writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "playlist limit reached"}})
		return
	}
	id, err := randomMusicStateID()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	now := time.Now().UTC().Format(time.RFC3339Nano)
	if _, err := a.db.Exec("INSERT INTO music_playlists(id,name,created_at,updated_at) VALUES(?,?,?,?)", id, name, now, now); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, http.StatusCreated, envelope{"cloudshelf/v1", musicPlaylistDTO{ID: id, Name: name, TrackIDs: []string{}, CreatedAt: now, UpdatedAt: now}})
}

func (a *App) musicPlaylist(w http.ResponseWriter, r *http.Request, playlistID string) {
	switch r.Method {
	case http.MethodPut:
		var body struct {
			Name string `json:"name"`
		}
		if err := decodeMusicStateBody(r, &body); err != nil {
			writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
			return
		}
		name, err := validPlaylistName(body.Name)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
			return
		}
		result, err := a.db.Exec("UPDATE music_playlists SET name=?,updated_at=? WHERE id=?", name, time.Now().UTC().Format(time.RFC3339Nano), playlistID)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		if changed, _ := result.RowsAffected(); changed == 0 {
			http.NotFound(w, r)
			return
		}
		a.writeMusicState(w)
	case http.MethodDelete:
		if _, err := a.db.Exec("DELETE FROM music_playlists WHERE id=?", playlistID); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		w.Header().Set("Allow", "PUT, DELETE")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (a *App) replaceMusicPlaylistTracks(w http.ResponseWriter, r *http.Request, playlistID string) {
	var body struct {
		TrackIDs []string `json:"trackIds"`
	}
	if err := decodeMusicStateBody(r, &body); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}
	if len(body.TrackIDs) > maxMusicPlaylistTracks {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "a playlist may contain at most 1000 tracks"}})
		return
	}
	seen := make(map[string]bool, len(body.TrackIDs))
	for _, id := range body.TrackIDs {
		if id == "" || seen[id] {
			writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "trackIds must be non-empty and unique"}})
			return
		}
		seen[id] = true
		if err := a.requireMusicTrack(id); err != nil {
			writeMusicReferenceError(w, err)
			return
		}
	}
	tx, err := a.db.Begin()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer tx.Rollback()
	var exists int
	if err := tx.QueryRow("SELECT count(*) FROM music_playlists WHERE id=?", playlistID).Scan(&exists); err != nil || exists == 0 {
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
		} else {
			http.NotFound(w, r)
		}
		return
	}
	if _, err := tx.Exec("DELETE FROM music_playlist_tracks WHERE playlist_id=?", playlistID); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	for position, id := range body.TrackIDs {
		if _, err := tx.Exec("INSERT INTO music_playlist_tracks(playlist_id,item_id,position) VALUES(?,?,?)", playlistID, id, position); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
	}
	if _, err := tx.Exec("UPDATE music_playlists SET updated_at=? WHERE id=?", time.Now().UTC().Format(time.RFC3339Nano), playlistID); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if err := tx.Commit(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	a.writeMusicState(w)
}

func (a *App) recordMusicHistory(w http.ResponseWriter, r *http.Request) {
	var body struct {
		TrackID string `json:"trackId"`
	}
	if err := decodeMusicStateBody(r, &body); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
		return
	}
	if err := a.requireMusicTrack(body.TrackID); err != nil {
		writeMusicReferenceError(w, err)
		return
	}
	tx, err := a.db.Begin()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer tx.Rollback()
	result, err := tx.Exec("INSERT INTO music_play_history(item_id,played_at) VALUES(?,?)", body.TrackID, time.Now().UTC().Format(time.RFC3339Nano))
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if _, err = tx.Exec("DELETE FROM music_play_history WHERE id NOT IN (SELECT id FROM music_play_history ORDER BY played_at DESC,id DESC LIMIT ?)", maxMusicHistory); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if err := tx.Commit(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	id, _ := result.LastInsertId()
	writeJSON(w, http.StatusCreated, envelope{"cloudshelf/v1", musicHistoryDTO{ID: id, TrackID: body.TrackID, PlayedAt: time.Now().UTC().Format(time.RFC3339Nano)}})
}

func (a *App) requireMusicTrack(id string) error {
	var kind string
	if err := a.db.QueryRow("SELECT type FROM items WHERE id=?", id).Scan(&kind); err != nil {
		return err
	}
	if kind != "music" {
		return fmt.Errorf("item %q is not a music track", id)
	}
	return nil
}

func writeMusicReferenceError(w http.ResponseWriter, err error) {
	status := http.StatusBadRequest
	if errors.Is(err, sql.ErrNoRows) {
		status = http.StatusNotFound
	}
	writeJSON(w, status, envelope{"cloudshelf/v1", map[string]string{"error": err.Error()}})
}

func decodeMusicStateBody(r *http.Request, target any) error {
	decoder := json.NewDecoder(io.LimitReader(r.Body, maxMusicStateBody+1))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(target); err != nil {
		return fmt.Errorf("invalid JSON: %w", err)
	}
	if decoder.Decode(&struct{}{}) == nil {
		return errors.New("invalid JSON: multiple values")
	}
	return nil
}

func validPlaylistName(value string) (string, error) {
	value = strings.TrimSpace(value)
	if value == "" || len([]rune(value)) > 100 {
		return "", errors.New("playlist name must contain 1 to 100 characters")
	}
	return value, nil
}

func randomMusicStateID() (string, error) {
	data := make([]byte, 16)
	if _, err := rand.Read(data); err != nil {
		return "", err
	}
	return "playlist_" + hex.EncodeToString(data), nil
}
