package server

// Save sync is deliberately independent of catalog lifetime. SQLite owns both
// opaque blobs and immutable records so a backup cannot split their commit.
import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	_ "modernc.org/sqlite"
)

type SyncConfig struct {
	Directory    string `json:"directory"`
	MaxBytes     int64  `json:"maxBytes,omitempty"`
	MaxBlobBytes int64  `json:"maxBlobBytes,omitempty"`
	MaxRecords   int64  `json:"maxRecords,omitempty"`
	// Only enable after verifying the listener is bound directly to Tailscale.
	VerifiedTailnet bool `json:"verifiedTailnet,omitempty"`
	// Windows service operators must apply and audit an owner/admin-only ACL.
	WindowsACLVerified bool `json:"windowsAclVerified,omitempty"`
}

type syncStore struct {
	db  *sql.DB
	mu  sync.Mutex
	cfg SyncConfig
}

var syncHash = regexp.MustCompile(`^[a-f0-9]{64}$`)
var syncID = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)

func validateSyncConfig(cfg *Config) error {
	if cfg.SaveSync == nil {
		return nil
	}
	c := cfg.SaveSync
	c.Directory = expandHome(c.Directory)
	if cfg.Token == "" || !filepath.IsAbs(c.Directory) {
		return errors.New("saveSync requires a bearer token and an absolute private directory")
	}
	if c.MaxBytes == 0 {
		c.MaxBytes = 4 << 30
	}
	if c.MaxBlobBytes == 0 {
		c.MaxBlobBytes = 64 << 20
	}
	if c.MaxRecords == 0 {
		c.MaxRecords = 100000
	}
	if c.MaxBlobBytes < 1 || c.MaxBlobBytes > 128<<20 || c.MaxBytes < c.MaxBlobBytes || c.MaxBytes > 1<<40 || c.MaxRecords < 1 || c.MaxRecords > 1000000 {
		return errors.New("invalid saveSync quotas")
	}
	root, err := canonicalConfigPath(c.Directory)
	if err != nil {
		return err
	}
	for _, lib := range cfg.Libraries {
		if lib.Path != "" {
			p, err := canonicalConfigPath(lib.Path)
			if err != nil {
				return err
			}
			if pathsOverlap(root, p) {
				return errors.New("saveSync directory must be outside all catalog roots")
			}
		}
	}
	for _, p := range []string{cfg.Database, cfg.TranscodeCache} {
		if p != "" {
			other, err := canonicalConfigPath(p)
			if err != nil {
				return err
			}
			if pathsOverlap(root, other) {
				return errors.New("saveSync directory must be separate from catalog and transcode storage")
			}
		}
	}
	if c.VerifiedTailnet {
		host, _, err := net.SplitHostPort(cfg.Bind)
		if err != nil || !tailnetIP(host) {
			return errors.New("verifiedTailnet requires a direct Tailscale IP bind")
		}
	}
	return nil
}
func tailnetIP(host string) bool {
	ip := net.ParseIP(host)
	if ip == nil {
		return false
	}
	_, v4, _ := net.ParseCIDR("100.64.0.0/10")
	_, v6, _ := net.ParseCIDR("fd7a:115c:a1e0::/48")
	return v4.Contains(ip) || v6.Contains(ip)
}
func openSyncStore(c SyncConfig) (*syncStore, error) {
	if runtime.GOOS == "windows" && !c.WindowsACLVerified {
		return nil, errors.New("apply and verify a private Windows ACL before enabling saveSync")
	}
	if err := os.MkdirAll(c.Directory, 0700); err != nil {
		return nil, err
	}
	info, err := os.Lstat(c.Directory)
	if err != nil {
		return nil, err
	}
	if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 || runtime.GOOS != "windows" && info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("saveSync directory must be private and not a symlink")
	}
	path := filepath.Join(c.Directory, "sync.db")
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0600)
	if err == nil {
		err = f.Close()
	} else if errors.Is(err, os.ErrExist) {
		info, err = os.Lstat(path)
		if err == nil && (!info.Mode().IsRegular() || runtime.GOOS != "windows" && info.Mode().Perm()&0077 != 0) {
			err = errors.New("sync database must be a private regular file")
		}
	}
	if err != nil {
		return nil, err
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	_, err = db.Exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=5000; PRAGMA foreign_keys=ON;
 CREATE TABLE IF NOT EXISTS blobs(hash TEXT PRIMARY KEY, data BLOB NOT NULL, size INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS records(revision INTEGER PRIMARY KEY AUTOINCREMENT, op TEXT NOT NULL UNIQUE, stream TEXT NOT NULL, body BLOB NOT NULL, body_hash TEXT NOT NULL, created TEXT NOT NULL);
 CREATE INDEX IF NOT EXISTS records_stream ON records(stream,revision);
 CREATE TABLE IF NOT EXISTS heads(stream TEXT NOT NULL,revision INTEGER NOT NULL REFERENCES records(revision),PRIMARY KEY(stream,revision));
 CREATE TABLE IF NOT EXISTS refs(revision INTEGER NOT NULL REFERENCES records(revision),hash TEXT NOT NULL REFERENCES blobs(hash),PRIMARY KEY(revision,hash));`)
	if err != nil {
		db.Close()
		return nil, err
	}
	return &syncStore{db: db, cfg: c}, nil
}

type SyncFile struct {
	Role    string `json:"role"`
	Mapping string `json:"mapping"`
	SHA256  string `json:"sha256"`
	Size    int64  `json:"size"`
	// Thumbnail association is a state hash, never a catalog artwork ID.
	StateSHA256 string `json:"stateSha256,omitempty"`
}
type SyncCompatibility struct {
	Platform       string `json:"platform"`
	Disc           string `json:"disc"`
	Package        string `json:"package"`
	PackageVersion string `json:"packageVersion"`
	Core           string `json:"core"`
	CoreVersion    string `json:"coreVersion"`
	CoreBuild      string `json:"coreBuild"`
	Architecture   string `json:"architecture"`
}
type SyncLocator struct {
	Page            int     `json:"page"`
	Fraction        float64 `json:"fraction"`
	Mode            string  `json:"mode,omitempty"`
	Direction       string  `json:"direction,omitempty"`
	Position        float64 `json:"position"`
	Duration        float64 `json:"duration"`
	Completed       bool    `json:"completed"`
	AudioPositionMS int64   `json:"audioPositionMs,omitempty"`
	// Offset is a book's place as text: how many characters of the chapter (whitespace not
	// counted) come before the first one on the page. Screens differ in pages, not in this.
	Offset int64 `json:"offset,omitempty"`
	// ReadAt is when the place was read, in milliseconds since 1970 by the device's clock.
	// Between competing places, clients pick the one read last, not the one that arrived last.
	ReadAt int64 `json:"readAt,omitempty"`
}
type SyncRecord struct {
	Version       int                `json:"version"`
	Operation     string             `json:"operation"`
	ItemID        string             `json:"itemId"`
	Content       string             `json:"content"`
	Kind          string             `json:"kind"`
	Slot          string             `json:"slot"`
	Device        string             `json:"device"`
	BaseRevision  int64              `json:"baseRevision"`
	Resolves      []int64            `json:"resolves,omitempty"`
	Compatibility *SyncCompatibility `json:"compatibility,omitempty"`
	Files         []SyncFile         `json:"files,omitempty"`
	Locator       *SyncLocator       `json:"locator,omitempty"`
}
type SyncAcknowledgement struct {
	Revision       int64   `json:"revision"`
	Heads          []int64 `json:"heads"`
	NeedsAttention bool    `json:"needsAttention"`
	Created        string  `json:"created"`
}
type SyncStoredRecord struct {
	SyncAcknowledgement
	Record         SyncRecord `json:"record"`
	Manifest       string     `json:"manifest"`
	ManifestSHA256 string     `json:"manifestSha256"`
}

// A mapping is logical, never a server path. Android must resolve it only under
// an explicitly selected SAF root. Reject ambiguous Windows and URI forms too.
func safeSyncMapping(p string) bool {
	if p == "" || len(p) > 512 || strings.ContainsAny(p, "\\:\x00") {
		return false
	}
	for _, part := range strings.Split(p, "/") {
		if part == "" || part == "." || part == ".." || strings.TrimSpace(part) != part || strings.HasSuffix(part, ".") {
			return false
		}
		for _, r := range part {
			if r < 32 || r == 127 || strings.ContainsRune(`<>"|?*`, r) {
				return false
			}
		}
		stem := strings.ToUpper(strings.SplitN(part, ".", 2)[0])
		if stem == "CON" || stem == "PRN" || stem == "AUX" || stem == "NUL" || regexp.MustCompile(`^(COM|LPT)[0-9]$`).MatchString(stem) {
			return false
		}
	}
	return true
}
func (r SyncRecord) stream() string {
	return strings.Join([]string{r.ItemID, r.Content, r.Kind, r.Slot}, "/")
}
func (r SyncRecord) validate(c SyncConfig) error {
	invalid := errors.New("invalid sync record")
	if r.Version != 1 || !syncID.MatchString(r.Operation) || !syncID.MatchString(r.ItemID) || !syncHash.MatchString(r.Content) || !syncID.MatchString(r.Device) || !syncID.MatchString(r.Slot) || r.BaseRevision < 0 || len(r.Resolves) > 128 {
		return invalid
	}
	if r.Kind == "game" {
		if r.Compatibility == nil || r.Locator != nil || len(r.Files) == 0 || len(r.Files) > 256 {
			return invalid
		}
		m := r.Compatibility
		for _, s := range []string{m.Platform, m.Disc, m.Package, m.PackageVersion, m.Core, m.CoreVersion, m.CoreBuild, m.Architecture} {
			if len(s) == 0 || len(s) > 256 || strings.ContainsAny(s, "\x00\r\n") {
				return invalid
			}
		}
		paths := map[string]bool{}
		states := map[string]bool{}
		for _, f := range r.Files {
			if f.Role == "state" {
				states[f.SHA256] = true
			}
		}
		for _, f := range r.Files {
			key := strings.ToLower(f.Mapping)
			if !safeSyncMapping(f.Mapping) || paths[key] || !syncHash.MatchString(f.SHA256) || f.Size < 0 || f.Size > c.MaxBlobBytes {
				return invalid
			}
			paths[key] = true
			switch f.Role {
			case "state", "battery", "memory-card", "rtc":
				if f.StateSHA256 != "" {
					return invalid
				}
			case "thumbnail":
				if !states[f.StateSHA256] || f.Size > 8<<20 {
					return invalid
				}
			default:
				return invalid
			}
		}
	} else {
		if r.Slot != "progress" || r.Compatibility != nil || len(r.Files) != 0 || r.Locator == nil {
			return invalid
		}
		l := r.Locator
		if !finite(l.Fraction) || !finite(l.Position) || !finite(l.Duration) || l.Page < 0 || l.Page > 1000000 || l.Fraction < 0 || l.Fraction > 1 || len(l.Mode) > 32 || len(l.Direction) > 16 || l.AudioPositionMS < 0 || l.AudioPositionMS > 7*24*3600*1000 || l.Offset < 0 || l.Offset > 100000000 || l.ReadAt < 0 || l.ReadAt > 100000000000000 {
			return invalid
		}
		switch r.Kind {
		case "book":
			if l.Position != 0 || l.Duration != 0 {
				return invalid
			}
		case "comic", "notebook":
			if l.Position != 0 || l.Duration != 0 || l.AudioPositionMS != 0 || l.Offset != 0 {
				return invalid
			}
		case "audio", "video":
			if l.AudioPositionMS != 0 || l.Offset != 0 || l.Duration <= 0 || l.Duration > 7*24*3600 || l.Position < 0 || l.Position > l.Duration {
				return invalid
			}
		default:
			return invalid
		}
	}
	return nil
}

var syncRequestSlots = make(chan struct{}, 2)

func (a *App) syncRoutes(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	cfg := a.configSnapshot()
	if a.saves == nil || cfg.Token == "" {
		http.Error(w, "save sync is not configured", 503)
		return
	}
	if r.Header.Get("Authorization") != "Bearer "+cfg.Token {
		http.Error(w, "unauthorized", 401)
		return
	}
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	if r.TLS == nil && !(cfg.SaveSync.VerifiedTailnet && tailnetIP(host)) {
		http.Error(w, "save sync requires TLS or the verified direct Tailnet listener", 403)
		return
	}
	select {
	case syncRequestSlots <- struct{}{}:
		defer func() { <-syncRequestSlots }()
	default:
		http.Error(w, "sync is busy; retry later", 503)
		return
	}
	_ = http.NewResponseController(w).SetReadDeadline(time.Now().Add(2 * time.Minute))
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(2 * time.Minute))
	// Do not trust X-Forwarded-Proto or accept bearer tokens in query strings.
	s := a.saves
	rest := strings.TrimPrefix(r.URL.Path, "/api/v1/sync/")
	if strings.HasPrefix(rest, "content/") && r.Method == "GET" {
		a.syncContent(w, r, strings.TrimPrefix(rest, "content/"))
		return
	}
	if strings.HasPrefix(rest, "blobs/") {
		s.blobRoute(w, r, strings.TrimPrefix(rest, "blobs/"))
		return
	}
	if rest == "records" && r.Method == "POST" {
		var record SyncRecord
		d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 256<<10))
		d.DisallowUnknownFields()
		if err := d.Decode(&record); err != nil {
			http.Error(w, "invalid manifest", 400)
			return
		}
		if d.Decode(&struct{}{}) != io.EOF {
			http.Error(w, "invalid trailing JSON", 400)
			return
		}
		if err := record.validate(s.cfg); err != nil {
			http.Error(w, err.Error(), 400)
			return
		}
		ack, status, err := s.publish(record)
		if err != nil {
			http.Error(w, err.Error(), status)
			return
		}
		writeJSON(w, 200, ack)
		return
	}
	if rest == "records" && r.Method == "GET" {
		s.listRecords(w, r)
		return
	}
	http.NotFound(w, r)
}
func (s *syncStore) blobRoute(w http.ResponseWriter, r *http.Request, hash string) {
	if !syncHash.MatchString(hash) {
		http.Error(w, "invalid hash", 400)
		return
	}
	if r.Method == "GET" {
		var data []byte
		err := s.db.QueryRow("SELECT data FROM blobs WHERE hash=?", hash).Scan(&data)
		if err == sql.ErrNoRows {
			http.NotFound(w, r)
			return
		}
		if err != nil {
			http.Error(w, "storage unavailable", 500)
			return
		}
		if digest(data) != hash {
			http.Error(w, "stored blob failed verification", 500)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("ETag", `"`+hash+`"`)
		http.ServeContent(w, r, hash, time.Time{}, bytes.NewReader(data))
		return
	}
	if r.Method != "PUT" {
		w.WriteHeader(405)
		return
	}
	// Serialize bounded bodies as well as quota accounting. No unbounded set of
	// in-memory uploads or unaccounted staging files can accumulate.
	s.mu.Lock()
	defer s.mu.Unlock()
	if r.ContentLength < 0 || r.ContentLength > s.cfg.MaxBlobBytes {
		http.Error(w, "bounded Content-Length required", 413)
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, s.cfg.MaxBlobBytes))
	if err != nil || int64(len(data)) != r.ContentLength || digest(data) != hash {
		http.Error(w, "blob size or hash mismatch", 400)
		return
	}
	tx, err := s.db.Begin()
	if err != nil {
		http.Error(w, "storage unavailable", 500)
		return
	}
	defer tx.Rollback()
	var existing []byte
	err = tx.QueryRow("SELECT data FROM blobs WHERE hash=?", hash).Scan(&existing)
	if err == nil {
		if !bytes.Equal(existing, data) {
			http.Error(w, "stored blob failed verification", 500)
			return
		}
		writeJSON(w, 200, map[string]string{"sha256": hash})
		return
	}
	if err != sql.ErrNoRows {
		http.Error(w, "storage unavailable", 500)
		return
	}
	var used, count int64
	if err = tx.QueryRow("SELECT COALESCE(SUM(size),0)+(SELECT COALESCE(SUM(length(body)),0) FROM records),COUNT(*) FROM blobs").Scan(&used, &count); err != nil {
		http.Error(w, "storage unavailable", 500)
		return
	}
	if int64(len(data)) > s.cfg.MaxBytes-used || count >= s.cfg.MaxRecords*256 {
		http.Error(w, "storage quota reached; no saves were pruned", 507)
		return
	}
	if _, err = tx.Exec("INSERT INTO blobs(hash,data,size) VALUES(?,?,?)", hash, data, len(data)); err == nil {
		err = tx.Commit()
	}
	if err != nil {
		http.Error(w, "blob commit failed", 507)
		return
	}
	writeJSON(w, 200, map[string]string{"sha256": hash})
}
func digest(data []byte) string { h := sha256.Sum256(data); return hex.EncodeToString(h[:]) }
func syncHeads(tx *sql.Tx, stream string) ([]int64, error) {
	rows, err := tx.Query("SELECT revision FROM heads WHERE stream=? ORDER BY revision", stream)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []int64{}
	for rows.Next() {
		var v int64
		if err := rows.Scan(&v); err != nil {
			return nil, err
		}
		result = append(result, v)
	}
	return result, rows.Err()
}
func (s *syncStore) publish(r SyncRecord) (SyncAcknowledgement, int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	fail := func(code int, msg string) (SyncAcknowledgement, int, error) {
		return SyncAcknowledgement{}, code, errors.New(msg)
	}
	body, _ := json.Marshal(r)
	tx, err := s.db.Begin()
	if err != nil {
		return fail(500, "storage unavailable")
	}
	defer tx.Rollback()
	var old []byte
	var revision int64
	var created string
	err = tx.QueryRow("SELECT revision,body,created FROM records WHERE op=?", r.Operation).Scan(&revision, &old, &created)
	if err == nil {
		if !bytes.Equal(body, old) {
			return fail(409, "operation ID already used with different data")
		}
		heads, err := syncHeads(tx, r.stream())
		if err != nil {
			return fail(500, "storage unavailable")
		}
		return SyncAcknowledgement{revision, heads, len(heads) > 1, created}, 200, nil
	}
	if err != sql.ErrNoRows {
		return fail(500, "storage unavailable")
	}
	parents := append([]int64{}, r.Resolves...)
	if r.BaseRevision != 0 {
		parents = append(parents, r.BaseRevision)
	}
	for _, p := range parents {
		var stream string
		if p <= 0 || tx.QueryRow("SELECT stream FROM records WHERE revision=?", p).Scan(&stream) != nil || stream != r.stream() {
			return fail(409, "parent revision does not belong to this content and slot")
		}
	}
	var count, used int64
	if tx.QueryRow("SELECT COUNT(*),COALESCE(SUM(length(body)),0)+(SELECT COALESCE(SUM(size),0) FROM blobs) FROM records").Scan(&count, &used) != nil {
		return fail(500, "storage unavailable")
	}
	if count >= s.cfg.MaxRecords || int64(len(body)) > s.cfg.MaxBytes-used {
		return fail(507, "record quota reached; all versions retained")
	}
	for _, f := range r.Files {
		var b []byte
		if tx.QueryRow("SELECT data FROM blobs WHERE hash=?", f.SHA256).Scan(&b) != nil {
			return fail(409, "upload all blobs before publishing")
		}
		if int64(len(b)) != f.Size || digest(b) != f.SHA256 {
			return fail(409, "blob verification failed")
		}
	}
	created = time.Now().UTC().Format(time.RFC3339Nano)
	res, err := tx.Exec("INSERT INTO records(op,stream,body,body_hash,created) VALUES(?,?,?,?,?)", r.Operation, r.stream(), body, digest(body), created)
	if err != nil {
		return fail(507, "record commit failed")
	}
	revision, err = res.LastInsertId()
	if err != nil {
		return fail(500, "storage unavailable")
	}
	for _, f := range r.Files {
		if _, err = tx.Exec("INSERT OR IGNORE INTO refs(revision,hash) VALUES(?,?)", revision, f.SHA256); err != nil {
			return fail(507, "record commit failed")
		}
	}
	for _, p := range parents {
		if _, err = tx.Exec("DELETE FROM heads WHERE stream=? AND revision=?", r.stream(), p); err != nil {
			return fail(507, "record commit failed")
		}
	}
	if _, err = tx.Exec("INSERT INTO heads(stream,revision) VALUES(?,?)", r.stream(), revision); err != nil {
		return fail(507, "record commit failed")
	}
	heads, err := syncHeads(tx, r.stream())
	if err != nil {
		return fail(500, "storage unavailable")
	}
	if err = tx.Commit(); err != nil {
		return fail(507, "record commit failed")
	}
	return SyncAcknowledgement{revision, heads, len(heads) > 1, created}, 200, nil
}
func (s *syncStore) listRecords(w http.ResponseWriter, r *http.Request) {
	after := int64(0)
	if q := r.URL.Query().Get("after"); q != "" {
		var err error
		after, err = strconv.ParseInt(q, 10, 64)
		if err != nil || after < 0 {
			http.Error(w, "invalid cursor", 400)
			return
		}
	}
	tx, err := s.db.Begin()
	if err != nil {
		http.Error(w, "storage unavailable", 500)
		return
	}
	defer tx.Rollback()
	rows, err := tx.Query("SELECT revision,body,body_hash,created FROM records WHERE revision>? ORDER BY revision LIMIT 100", after)
	if err != nil {
		http.Error(w, "storage unavailable", 500)
		return
	}
	records := []SyncStoredRecord{}
	for rows.Next() {
		var v SyncStoredRecord
		var body []byte
		if err = rows.Scan(&v.Revision, &body, &v.ManifestSHA256, &v.Created); err != nil {
			break
		}
		if digest(body) != v.ManifestSHA256 {
			err = errors.New("manifest hash mismatch")
			break
		}
		v.Manifest = string(body)
		if err = json.Unmarshal(body, &v.Record); err != nil {
			break
		}
		records = append(records, v)
	}
	rowErr := rows.Err()
	rows.Close()
	if err != nil || rowErr != nil {
		http.Error(w, "stored manifest failed verification", 500)
		return
	}
	for i := range records {
		records[i].Heads, err = syncHeads(tx, records[i].Record.stream())
		if err != nil {
			http.Error(w, "storage unavailable", 500)
			return
		}
		records[i].NeedsAttention = len(records[i].Heads) > 1
	}
	writeJSON(w, 200, records)
}

type syncContentPart struct {
	Role    string `json:"role"`
	Ordinal int    `json:"ordinal"`
	Path    string `json:"path"`
	Size    int64  `json:"size"`
	SHA256  string `json:"sha256"`
}

func syncContentIdentity(parts []syncContentPart) string {
	parts = append([]syncContentPart(nil), parts...)
	sort.Slice(parts, func(i, j int) bool {
		if parts[i].Ordinal != parts[j].Ordinal {
			return parts[i].Ordinal < parts[j].Ordinal
		}
		return parts[i].Path < parts[j].Path
	})
	var body bytes.Buffer
	field := func(s string) { _ = binary.Write(&body, binary.BigEndian, uint32(len([]byte(s)))); body.WriteString(s) }
	field("cloudshelf-content-v1")
	for _, p := range parts {
		field(p.Role)
		_ = binary.Write(&body, binary.BigEndian, int32(p.Ordinal))
		field(p.Path)
		_ = binary.Write(&body, binary.BigEndian, p.Size)
		field(p.SHA256)
	}
	return digest(body.Bytes())
}

// Complete package identity includes all CUE siblings, not only the descriptor.
func (a *App) syncContent(w http.ResponseWriter, r *http.Request, id string) {
	if !syncID.MatchString(id) {
		http.Error(w, "invalid item", 400)
		return
	}
	rows, err := a.db.Query("SELECT role,ordinal,relative_path,size,sha256 FROM item_files WHERE item_id=? ORDER BY ordinal,relative_path", id)
	if err != nil {
		http.Error(w, "catalog unavailable", 500)
		return
	}
	defer rows.Close()
	parts := []syncContentPart{}
	for rows.Next() {
		var p syncContentPart
		if err = rows.Scan(&p.Role, &p.Ordinal, &p.Path, &p.Size, &p.SHA256); err != nil {
			break
		}
		parts = append(parts, p)
	}
	if err != nil || rows.Err() != nil {
		http.Error(w, "catalog unavailable", 500)
		return
	}
	if len(parts) == 0 {
		http.NotFound(w, r)
		return
	}
	writeJSON(w, 200, map[string]any{"version": 1, "content": syncContentIdentity(parts), "files": parts})
}
