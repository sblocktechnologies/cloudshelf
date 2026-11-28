package server

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSyncBrowserRoundTripFixture(t *testing.T) {
	dir := os.Getenv("CLOUDSHELF_SYNC_BROWSER_FIXTURE_DIR")
	if dir == "" {
		t.Skip("browser fixture was not requested")
	}
	a := syncTestApp(t)
	a.saves.cfg.MaxBytes = 65536
	page, err := os.ReadFile("../../tools/tests/browser-progress.html")
	if err != nil {
		t.Fatal(err)
	}
	finished := make(chan bool, 1)
	mux := http.NewServeMux()
	mux.HandleFunc("/browser-test", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Write(page)
	})
	mux.HandleFunc("/browser-done", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" {
			http.Error(w, "method", 405)
			return
		}
		body, err := io.ReadAll(io.LimitReader(r.Body, 8192))
		if err != nil {
			http.Error(w, "body", 400)
			return
		}
		var result struct {
			OK bool `json:"ok"`
		}
		json.Unmarshal(body, &result)
		if err := os.WriteFile(filepath.Join(dir, "browser-result.json"), body, 0600); err != nil {
			http.Error(w, "result", 500)
			return
		}
		select {
		case finished <- result.OK:
		default:
		}
		w.WriteHeader(204)
	})
	mux.Handle("/", a.Handler())
	ts := httptest.NewTLSServer(mux)
	defer ts.Close()
	pin := sha256.Sum256(ts.Certificate().RawSubjectPublicKeyInfo)
	endpoint, _ := json.Marshal(map[string]string{"url": ts.URL + "/browser-test", "spki": base64.StdEncoding.EncodeToString(pin[:])})
	if err := os.WriteFile(filepath.Join(dir, "endpoint.json"), endpoint, 0600); err != nil {
		t.Fatal(err)
	}
	select {
	case ok := <-finished:
		if !ok {
			t.Fatal("browser assertions failed")
		}
	case <-time.After(90 * time.Second):
		t.Fatal("browser fixture timed out")
	}
	var records, blobs, heads int
	a.saves.db.QueryRow("SELECT COUNT(*) FROM records").Scan(&records)
	a.saves.db.QueryRow("SELECT COUNT(*) FROM blobs").Scan(&blobs)
	a.saves.db.QueryRow("SELECT COUNT(*) FROM heads").Scan(&heads)
	if records != 6 || blobs != 0 || heads != 2 {
		t.Fatalf("browser effects: records=%d blobs=%d heads=%d", records, blobs, heads)
	}
	rows, err := a.saves.db.Query("SELECT body FROM records ORDER BY revision")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var values []SyncRecord
	for rows.Next() {
		var body string
		if err := rows.Scan(&body); err != nil {
			t.Fatal(err)
		}
		var record SyncRecord
		if err := json.Unmarshal([]byte(body), &record); err != nil {
			t.Fatal(err)
		}
		values = append(values, record)
	}
	if len(values) != 6 || values[1].BaseRevision != 1 || values[2].BaseRevision != 1 || values[5].BaseRevision != 2 || len(values[5].Resolves) != 1 || values[5].Resolves[0] != 3 {
		t.Fatal("competing writes or explicit parents were lost")
	}
	t.Log("Verified browser TLS, IndexedDB restart, backward progress, competing branches, and explicit resolution: 6 retained records, 0 blobs, 2 heads")
}
