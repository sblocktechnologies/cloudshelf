package server

import (
	"bytes"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"io/fs"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
)

const (
	adminCookieName = "cloudshelf_admin"
	adminSessionTTL = 12 * time.Hour
	maxAdminJSON    = 64 << 10
	maxCoverBytes   = 5 << 20
)

type adminSession struct {
	csrf    string
	expires time.Time
}

type loginAttempt struct {
	windowStart time.Time
	failures    int
}

type adminState struct {
	mu           sync.Mutex
	configured   bool
	passwordHash [32]byte
	sessions     map[[32]byte]adminSession
	attempts     map[string]loginAttempt
}

func (a *App) initializeAdmin() error {
	a.admin.sessions = make(map[[32]byte]adminSession)
	a.admin.attempts = make(map[string]loginAttempt)
	path := a.cfg.AdminPasswordFile
	if path == "" {
		return nil
	}
	info, err := os.Stat(path)
	if err != nil {
		return fmt.Errorf("read admin password file: %w", err)
	}
	if !info.Mode().IsRegular() || (runtime.GOOS != "windows" && info.Mode().Perm()&0o077 != 0) {
		return errors.New("admin password file must be a regular file readable only by its owner")
	}
	secret, err := os.ReadFile(path)
	if err != nil {
		return fmt.Errorf("read admin password file: %w", err)
	}
	secret = []byte(strings.TrimSpace(string(secret)))
	if len(secret) < 12 || len(secret) > 1024 {
		return errors.New("admin password must contain 12 to 1024 non-whitespace characters")
	}
	a.admin.passwordHash = sha256.Sum256(secret)
	for i := range secret {
		secret[i] = 0
	}
	a.admin.configured = true
	return nil
}

func (a *App) adminHandler(web fs.FS) http.Handler {
	static, _ := fs.Sub(web, "admin")
	files := http.StripPrefix("/admin/", http.FileServer(http.FS(static)))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Security-Policy", "default-src 'self'; img-src 'self' data:; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		if strings.HasPrefix(r.URL.Path, "/admin/api/") {
			w.Header().Set("Cache-Control", "no-store")
			a.adminAPI(w, r)
			return
		}
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			methodNotAllowed(w, "GET, HEAD")
			return
		}
		files.ServeHTTP(w, r)
	})
}

func methodNotAllowed(w http.ResponseWriter, allow string) {
	w.Header().Set("Allow", allow)
	writeJSON(w, http.StatusMethodNotAllowed, envelope{"cloudshelf/v1", map[string]string{"error": "method not allowed"}})
}

func (a *App) adminAPI(w http.ResponseWriter, r *http.Request) {
	path := strings.Trim(strings.TrimPrefix(r.URL.Path, "/admin/api/"), "/")
	if path == "login" {
		if r.Method != http.MethodPost {
			methodNotAllowed(w, "POST")
			return
		}
		a.adminLogin(w, r)
		return
	}
	if path == "session" {
		if r.Method != http.MethodGet {
			methodNotAllowed(w, "GET")
			return
		}
		_, session, ok := a.adminSessionFor(r)
		cfg := a.configSnapshot()
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]any{"authenticated": ok, "configured": a.admin.configured, "video": map[string]any{"ffprobeConfigured": cfg.FFprobePath != "", "ffmpegConfigured": cfg.FFmpegPath != "", "hlsEnabled": a.hls != nil, "cacheMaxBytes": cfg.TranscodeCacheMaxBytes, "cacheMaxAgeHours": cfg.TranscodeCacheMaxAgeHours, "maxConcurrent": cfg.TranscodeMaxConcurrent}, "csrfToken": func() string {
			if ok {
				return session.csrf
			}
			return ""
		}()}})
		return
	}
	_, session, ok := a.adminSessionFor(r)
	if !ok {
		writeJSON(w, http.StatusUnauthorized, envelope{"cloudshelf/v1", map[string]string{"error": "admin login required"}})
		return
	}
	if r.Method != http.MethodGet {
		if !sameOrigin(r) || subtle.ConstantTimeCompare([]byte(r.Header.Get("X-CSRF-Token")), []byte(session.csrf)) != 1 {
			writeJSON(w, http.StatusForbidden, envelope{"cloudshelf/v1", map[string]string{"error": "origin or CSRF validation failed"}})
			return
		}
	}
	if path == "logout" {
		if r.Method != http.MethodPost {
			methodNotAllowed(w, "POST")
			return
		}
		a.adminLogout(w, r)
		return
	}
	parts := strings.Split(path, "/")
	switch parts[0] {
	case "libraries":
		a.adminLibraries(w, r, parts)
	case "notebooks":
		a.adminNotebooks(w, r, parts)
	default:
		http.NotFound(w, r)
	}
}

func sameOrigin(r *http.Request) bool {
	origin := r.Header.Get("Origin")
	if origin == "" {
		return false
	}
	scheme := "http"
	if r.TLS != nil {
		scheme = "https"
	}
	return origin == scheme+"://"+r.Host
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err == nil {
		return host
	}
	return r.RemoteAddr
}

func (a *App) adminLogin(w http.ResponseWriter, r *http.Request) {
	if !sameOrigin(r) {
		writeJSON(w, http.StatusForbidden, envelope{"cloudshelf/v1", map[string]string{"error": "same-origin login required"}})
		return
	}
	if !a.admin.configured {
		writeJSON(w, http.StatusServiceUnavailable, envelope{"cloudshelf/v1", map[string]string{"error": "admin login is not configured; set adminPasswordFile to an owner-only password file"}})
		return
	}
	ip := clientIP(r)
	now := time.Now()
	a.admin.mu.Lock()
	attempt := a.admin.attempts[ip]
	if attempt.windowStart.IsZero() || now.Sub(attempt.windowStart) >= time.Minute {
		attempt = loginAttempt{windowStart: now}
	}
	if attempt.failures >= 5 {
		a.admin.mu.Unlock()
		w.Header().Set("Retry-After", "60")
		writeJSON(w, http.StatusTooManyRequests, envelope{"cloudshelf/v1", map[string]string{"error": "too many login attempts; try again later"}})
		return
	}
	// Reserve the attempt before doing any request parsing or password work so a
	// concurrent batch cannot all pass admission while the counter is unchanged.
	attempt.failures++
	a.admin.attempts[ip] = attempt
	a.admin.mu.Unlock()
	var input struct {
		Password string `json:"password"`
	}
	if err := decodeAdminJSON(w, r, &input); err != nil {
		writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": "invalid login request"}})
		return
	}
	candidate := sha256.Sum256([]byte(input.Password))
	if subtle.ConstantTimeCompare(candidate[:], a.admin.passwordHash[:]) != 1 {
		writeJSON(w, http.StatusUnauthorized, envelope{"cloudshelf/v1", map[string]string{"error": "invalid password"}})
		return
	}
	token, err := randomID(32)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, envelope{"cloudshelf/v1", map[string]string{"error": "could not create session"}})
		return
	}
	csrf, err := randomID(24)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, envelope{"cloudshelf/v1", map[string]string{"error": "could not create session"}})
		return
	}
	hash := sha256.Sum256([]byte(token))
	session := adminSession{csrf: csrf, expires: now.Add(adminSessionTTL)}
	a.admin.mu.Lock()
	delete(a.admin.attempts, ip)
	for key, value := range a.admin.sessions {
		if now.After(value.expires) {
			delete(a.admin.sessions, key)
		}
	}
	a.admin.sessions[hash] = session
	a.admin.mu.Unlock()
	http.SetCookie(w, &http.Cookie{Name: adminCookieName, Value: token, Path: "/admin", HttpOnly: true, Secure: r.TLS != nil, SameSite: http.SameSiteStrictMode, MaxAge: int(adminSessionTTL.Seconds())})
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]any{"authenticated": true, "csrfToken": csrf}})
}

func (a *App) adminSessionFor(r *http.Request) ([32]byte, adminSession, bool) {
	var empty [32]byte
	cookie, err := r.Cookie(adminCookieName)
	if err != nil || len(cookie.Value) != 64 {
		return empty, adminSession{}, false
	}
	hash := sha256.Sum256([]byte(cookie.Value))
	a.admin.mu.Lock()
	defer a.admin.mu.Unlock()
	session, ok := a.admin.sessions[hash]
	if !ok || time.Now().After(session.expires) {
		delete(a.admin.sessions, hash)
		return empty, adminSession{}, false
	}
	return hash, session, true
}

func (a *App) adminLogout(w http.ResponseWriter, r *http.Request) {
	hash, _, ok := a.adminSessionFor(r)
	if ok {
		a.admin.mu.Lock()
		delete(a.admin.sessions, hash)
		a.admin.mu.Unlock()
	}
	http.SetCookie(w, &http.Cookie{Name: adminCookieName, Path: "/admin", HttpOnly: true, Secure: r.TLS != nil, SameSite: http.SameSiteStrictMode, MaxAge: -1})
	writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]bool{"authenticated": false}})
}

func decodeAdminJSON(w http.ResponseWriter, r *http.Request, target any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxAdminJSON)
	decoder := json.NewDecoder(r.Body)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(target); err != nil {
		return err
	}
	var extra any
	if err := decoder.Decode(&extra); err != io.EOF {
		return errors.New("multiple JSON values")
	}
	return nil
}

func (a *App) replaceConfig(mutator func(*Config) error) error {
	a.scanMu.Lock()
	defer a.scanMu.Unlock()
	return a.replaceConfigLocked(mutator)
}

// replaceConfigLocked requires scanMu. It lets lifecycle operations keep scans
// excluded until their configuration and catalog changes have both completed.
func (a *App) replaceConfigLocked(mutator func(*Config) error) error {
	a.cfgMu.Lock()
	defer a.cfgMu.Unlock()
	next := cloneConfig(a.cfg)
	if err := mutator(&next); err != nil {
		return err
	}
	if err := normalizeAndValidateConfig(&next); err != nil {
		return err
	}
	if err := saveConfig(next); err != nil {
		return err
	}
	a.cfg = next
	return nil
}

func (a *App) adminLibraries(w http.ResponseWriter, r *http.Request, parts []string) {
	if len(parts) == 1 {
		switch r.Method {
		case http.MethodGet:
			writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", a.configSnapshot().Libraries})
		case http.MethodPost:
			var lib LibraryConfig
			if decodeAdminJSON(w, r, &lib) != nil {
				writeAdminBadRequest(w, "invalid library request")
				return
			}
			// Keep configuration creation and the initial catalog population in
			// one lifecycle boundary so deletion cannot interleave between them.
			a.scanMu.Lock()
			err := a.replaceConfigLocked(func(cfg *Config) error { cfg.Libraries = append(cfg.Libraries, lib); return nil })
			if err != nil {
				a.scanMu.Unlock()
				writeAdminMutationError(w, err)
				return
			}
			stored, _ := findLibrary(a.configSnapshot().Libraries, lib.ID)
			if stored.Type != "notebook" {
				if scanErr := a.scanLibrary(stored); scanErr != nil {
					a.scanMu.Unlock()
					log.Printf("initial scan %s failed: %v", stored.ID, scanErr)
					writeJSON(w, http.StatusInternalServerError, envelope{"cloudshelf/v1", map[string]string{"error": "library was saved, but its initial scan failed; check the server log"}})
					return
				}
			}
			a.scanMu.Unlock()
			writeJSON(w, http.StatusCreated, envelope{"cloudshelf/v1", stored})
		default:
			methodNotAllowed(w, "GET, POST")
		}
		return
	}
	id := parts[1]
	if !configIDPattern.MatchString(id) {
		http.NotFound(w, r)
		return
	}
	if len(parts) == 3 && parts[2] == "scan" {
		if r.Method != http.MethodPost {
			methodNotAllowed(w, "POST")
			return
		}
		err := a.scanConfiguredLibrary(id)
		if errors.Is(err, os.ErrNotExist) {
			http.NotFound(w, r)
			return
		}
		if err != nil && strings.Contains(err.Error(), "notebook libraries") {
			writeAdminBadRequest(w, err.Error())
			return
		}
		if err != nil {
			log.Printf("manual scan %s failed: %v", id, err)
			writeJSON(w, http.StatusInternalServerError, envelope{"cloudshelf/v1", map[string]string{"error": "scan failed; check the server log"}})
			return
		}
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]string{"status": "scan complete"}})
		return
	}
	if len(parts) != 2 {
		http.NotFound(w, r)
		return
	}
	switch r.Method {
	case http.MethodPut:
		var lib LibraryConfig
		if decodeAdminJSON(w, r, &lib) != nil || lib.ID != id {
			writeAdminBadRequest(w, "library id cannot be changed")
			return
		}
		err := a.replaceConfig(func(cfg *Config) error {
			for i := range cfg.Libraries {
				if cfg.Libraries[i].ID == id {
					if cfg.Libraries[i].Type != lib.Type {
						return errors.New("library type must not be changed")
					}
					cfg.Libraries[i] = lib
					return nil
				}
			}
			return sql.ErrNoRows
		})
		if err != nil {
			writeAdminMutationError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", lib})
	case http.MethodDelete:
		a.scanMu.Lock()
		defer a.scanMu.Unlock()
		var removed LibraryConfig
		removedIndex := -1
		err := a.replaceConfigLocked(func(cfg *Config) error {
			for i, lib := range cfg.Libraries {
				if lib.ID == id {
					removed, removedIndex = lib, i
					cfg.Libraries = append(cfg.Libraries[:i], cfg.Libraries[i+1:]...)
					return nil
				}
			}
			return sql.ErrNoRows
		})
		if err != nil {
			writeAdminMutationError(w, err)
			return
		}
		if removed.Type == "notebook" {
			err = a.deleteNotebooksForLibrary(id)
		} else {
			_, err = a.db.Exec(`DELETE FROM items WHERE library_id=?`, id)
		}
		if err != nil {
			cleanupErr := err
			rollbackErr := a.replaceConfigLocked(func(cfg *Config) error {
				if _, exists := findLibrary(cfg.Libraries, id); exists {
					return nil
				}
				index := removedIndex
				if index < 0 || index > len(cfg.Libraries) {
					index = len(cfg.Libraries)
				}
				cfg.Libraries = append(cfg.Libraries, LibraryConfig{})
				copy(cfg.Libraries[index+1:], cfg.Libraries[index:])
				cfg.Libraries[index] = removed
				return nil
			})
			if rollbackErr != nil {
				cleanupErr = fmt.Errorf("catalog cleanup failed: %v; configuration restore failed: %w", cleanupErr, rollbackErr)
			}
			writeAdminMutationError(w, cleanupErr)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		methodNotAllowed(w, "PUT, DELETE")
	}
}

func (a *App) scanConfiguredLibrary(id string) error {
	a.scanMu.Lock()
	defer a.scanMu.Unlock()
	lib, ok := findLibrary(a.configSnapshot().Libraries, id)
	if !ok {
		return os.ErrNotExist
	}
	if lib.Type == "notebook" {
		return errors.New("notebook libraries are not scanned")
	}
	return a.scanLibrary(lib)
}

func (a *App) adminNotebooks(w http.ResponseWriter, r *http.Request, parts []string) {
	if len(parts) == 1 {
		switch r.Method {
		case http.MethodGet:
			rows, err := a.db.Query("SELECT " + notebookColumns + " FROM authored_notebooks ORDER BY title")
			if err != nil {
				writeAdminMutationError(w, err)
				return
			}
			defer rows.Close()
			values := []map[string]any{}
			for rows.Next() {
				n, err := scanNotebook(rows)
				if err != nil {
					writeAdminMutationError(w, err)
					return
				}
				values = append(values, notebookResponse(n))
			}
			writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", values})
		case http.MethodPost:
			var input notebookInput
			if decodeAdminJSON(w, r, &input) != nil {
				writeAdminBadRequest(w, "invalid notebook request")
				return
			}
			n, err := a.createNotebook(input)
			if err != nil {
				writeAdminMutationError(w, err)
				return
			}
			writeJSON(w, http.StatusCreated, envelope{"cloudshelf/v1", notebookResponse(n)})
		default:
			methodNotAllowed(w, "GET, POST")
		}
		return
	}
	id := parts[1]
	if !notebookIDPattern.MatchString(id) {
		http.NotFound(w, r)
		return
	}
	if len(parts) == 3 && parts[2] == "cover" {
		a.adminNotebookCover(w, r, id)
		return
	}
	if len(parts) != 2 {
		http.NotFound(w, r)
		return
	}
	switch r.Method {
	case http.MethodPut:
		var input notebookInput
		if decodeAdminJSON(w, r, &input) != nil {
			writeAdminBadRequest(w, "invalid notebook request")
			return
		}
		n, err := a.updateNotebook(id, input)
		if err != nil {
			writeAdminMutationError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", notebookResponse(n)})
	case http.MethodDelete:
		// Match library deletion's lock ordering so notebook/page mutations and
		// lifecycle deletion cannot interleave with this authoritative delete.
		a.scanMu.Lock()
		a.notebookMu.Lock()
		n, err := a.notebookByID(id)
		if err == nil {
			var result sql.Result
			result, err = a.db.Exec(`DELETE FROM authored_notebooks WHERE id=?`, id)
			if err == nil {
				var affected int64
				affected, err = result.RowsAffected()
				if err == nil && affected == 0 {
					err = sql.ErrNoRows
				}
			}
		}
		a.notebookMu.Unlock()
		a.scanMu.Unlock()
		if err != nil {
			writeAdminMutationError(w, err)
			return
		}
		if cleanupErr := a.removeManagedCover(n.CoverImagePath); cleanupErr != nil {
			log.Printf("remove notebook cover %q after deleting notebook %s: %v", n.CoverImagePath, id, cleanupErr)
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		methodNotAllowed(w, "PUT, DELETE")
	}
}

func notebookResponse(n notebookRecord) map[string]any {
	return map[string]any{"id": n.ID, "libraryId": n.LibraryID, "title": n.Title, "description": n.Description, "coverColor": n.CoverColor, "coverStyle": n.CoverStyle, "hasCoverImage": n.CoverImagePath != "", "bindingStyle": n.BindingStyle, "pageWidthMm": n.PageWidthMM, "pageHeightMm": n.PageHeightMM, "paperStyle": n.PaperStyle, "lineSpacingMm": n.LineSpacingMM, "pageCount": n.PageCount, "revision": n.Revision, "createdAt": n.CreatedAt, "updatedAt": n.UpdatedAt}
}

func (a *App) coverDirectory() string {
	return filepath.Join(filepath.Dir(a.configSnapshot().Database), "assets", "notebook-covers")
}

func (a *App) adminNotebookCover(w http.ResponseWriter, r *http.Request, id string) {
	// Reject an already-missing notebook before doing request-body work. Uploads
	// repeat this check inside the lifecycle boundary after the bounded body read.
	if _, err := a.notebookByID(id); err != nil {
		writeAdminMutationError(w, err)
		return
	}
	switch r.Method {
	case http.MethodPost:
		r.Body = http.MaxBytesReader(w, r.Body, maxCoverBytes+(1<<20))
		if err := r.ParseMultipartForm(maxCoverBytes + (1 << 20)); err != nil {
			writeAdminBadRequest(w, "cover upload is too large or invalid")
			return
		}
		file, _, err := r.FormFile("cover")
		if err != nil {
			writeAdminBadRequest(w, "cover file is required")
			return
		}
		defer file.Close()
		data, err := io.ReadAll(io.LimitReader(file, maxCoverBytes+1))
		if err != nil || len(data) == 0 || len(data) > maxCoverBytes {
			writeAdminBadRequest(w, "cover must be at most 5 MiB")
			return
		}
		kind := http.DetectContentType(data)
		ext := map[string]string{"image/jpeg": ".jpg", "image/png": ".png"}[kind]
		if ext == "" {
			writeAdminBadRequest(w, "cover must be JPEG or PNG")
			return
		}
		configuration, _, err := image.DecodeConfig(bytes.NewReader(data))
		if err != nil || configuration.Width < 1 || configuration.Height < 1 || configuration.Width > 12000 || configuration.Height > 12000 {
			writeAdminBadRequest(w, "cover image is malformed or has unsupported dimensions")
			return
		}
		name, err := randomID(16)
		if err != nil {
			writeAdminMutationError(w, err)
			return
		}

		// Library lifecycle operations acquire scanMu before notebookMu. Keep the
		// final existence check, managed-file staging, and database update inside
		// that same ordered boundary, but never the request-body read above.
		a.scanMu.Lock()
		a.notebookMu.Lock()
		n, err := a.notebookByID(id)
		path := ""
		if err == nil {
			if err = os.MkdirAll(a.coverDirectory(), 0o700); err == nil {
				path = filepath.Join(a.coverDirectory(), name+ext)
				err = os.WriteFile(path, data, 0o600)
			}
		}
		if err == nil {
			var result sql.Result
			result, err = a.db.Exec(`UPDATE authored_notebooks SET cover_image_path=?,revision=revision+1,updated_at=? WHERE id=?`, path, time.Now().UTC().Format(time.RFC3339Nano), id)
			if err == nil {
				var affected int64
				affected, err = result.RowsAffected()
				if err == nil && affected == 0 {
					err = sql.ErrNoRows
				}
			}
		}
		if err != nil && path != "" {
			if cleanupErr := a.removeManagedCover(path); cleanupErr != nil {
				log.Printf("remove staged notebook cover %q after failed upload for %s: %v", path, id, cleanupErr)
			}
		}
		a.notebookMu.Unlock()
		a.scanMu.Unlock()
		if err != nil {
			writeAdminMutationError(w, err)
			return
		}
		if cleanupErr := a.removeManagedCover(n.CoverImagePath); cleanupErr != nil {
			log.Printf("remove old notebook cover %q after replacing cover for %s: %v", n.CoverImagePath, id, cleanupErr)
		}
		writeJSON(w, http.StatusOK, envelope{"cloudshelf/v1", map[string]bool{"hasCoverImage": true}})
	case http.MethodDelete:
		a.scanMu.Lock()
		a.notebookMu.Lock()
		n, err := a.notebookByID(id)
		if err == nil {
			var result sql.Result
			result, err = a.db.Exec(`UPDATE authored_notebooks SET cover_image_path='',revision=revision+1,updated_at=? WHERE id=?`, time.Now().UTC().Format(time.RFC3339Nano), id)
			if err == nil {
				var affected int64
				affected, err = result.RowsAffected()
				if err == nil && affected == 0 {
					err = sql.ErrNoRows
				}
			}
		}
		a.notebookMu.Unlock()
		a.scanMu.Unlock()
		if err != nil {
			writeAdminMutationError(w, err)
			return
		}
		if cleanupErr := a.removeManagedCover(n.CoverImagePath); cleanupErr != nil {
			log.Printf("remove notebook cover %q after clearing cover for %s: %v", n.CoverImagePath, id, cleanupErr)
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		methodNotAllowed(w, "POST, DELETE")
	}
}

func (a *App) removeManagedCover(path string) error {
	if path == "" {
		return nil
	}
	dir, err := filepath.Abs(a.coverDirectory())
	if err != nil {
		return err
	}
	target, err := filepath.Abs(path)
	if err != nil {
		return err
	}
	if filepath.Dir(target) != dir {
		return errors.New("managed cover path is invalid")
	}
	if err := os.Remove(target); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

func (a *App) deleteNotebooksForLibrary(id string) error {
	// The caller holds scanMu; acquire notebookMu second to match all notebook
	// lifecycle mutations and exclude page/cover writes during deletion.
	a.notebookMu.Lock()
	defer a.notebookMu.Unlock()
	rows, err := a.db.Query(`SELECT cover_image_path FROM authored_notebooks WHERE library_id=?`, id)
	if err != nil {
		return err
	}
	var covers []string
	for rows.Next() {
		var path string
		if err := rows.Scan(&path); err != nil {
			rows.Close()
			return err
		}
		covers = append(covers, path)
	}
	if err := rows.Close(); err != nil {
		return err
	}
	if _, err = a.db.Exec(`DELETE FROM authored_notebooks WHERE library_id=?`, id); err != nil {
		return err
	}
	// Database/configuration state is authoritative. A managed asset that
	// cannot be removed must not turn a committed deletion into a failed
	// request whose configuration is then restored without its notebooks.
	for _, cover := range covers {
		if err := a.removeManagedCover(cover); err != nil {
			log.Printf("remove notebook cover %q after deleting library %s: %v", cover, id, err)
		}
	}
	return nil
}

func (a *App) serveNotebookCover(w http.ResponseWriter, r *http.Request, id string) {
	n, err := a.notebookByID(id)
	if err != nil || n.CoverImagePath == "" {
		http.NotFound(w, r)
		return
	}
	dir, _ := filepath.Abs(a.coverDirectory())
	target, _ := filepath.Abs(n.CoverImagePath)
	if filepath.Dir(target) != dir {
		http.NotFound(w, r)
		return
	}
	serveArtworkFile(w, r, target)
}

func writeAdminBadRequest(w http.ResponseWriter, message string) {
	writeJSON(w, http.StatusBadRequest, envelope{"cloudshelf/v1", map[string]string{"error": message}})
}
func writeAdminMutationError(w http.ResponseWriter, err error) {
	if strings.Contains(err.Error(), "not found") || errors.Is(err, os.ErrNotExist) || errors.Is(err, sql.ErrNoRows) {
		writeJSON(w, http.StatusNotFound, envelope{"cloudshelf/v1", map[string]string{"error": "record not found"}})
		return
	}
	if strings.Contains(err.Error(), "invalid") || strings.Contains(err.Error(), "required") || strings.Contains(err.Error(), "must") || strings.Contains(err.Error(), "outside") || strings.Contains(err.Error(), "exists") || strings.Contains(err.Error(), "duplicate") {
		writeAdminBadRequest(w, err.Error())
		return
	}
	if strings.Contains(err.Error(), "not loaded from a file") {
		writeJSON(w, http.StatusConflict, envelope{"cloudshelf/v1", map[string]string{"error": "server configuration is not writable; start with a config file"}})
		return
	}
	log.Printf("admin operation failed: %v", err)
	writeJSON(w, http.StatusInternalServerError, envelope{"cloudshelf/v1", map[string]string{"error": "operation failed; check the server log"}})
}
