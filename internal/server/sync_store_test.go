package server

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"
)

func syncTestApp(t *testing.T) *App {
	t.Helper()
	root := t.TempDir()
	a, err := New(Config{Database: filepath.Join(root, "catalog.db"), Token: "test-only", SaveSync: &SyncConfig{Directory: filepath.Join(root, "private"), MaxBlobBytes: 1024, MaxBytes: 4096, MaxRecords: 100}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { a.Close() })
	return a
}
func syncRequest(a *App, method, path string, body []byte, auth, secure bool) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, "https://example.test/api/v1/sync/"+path, bytes.NewReader(body))
	if secure {
		r.TLS = &tls.ConnectionState{}
	} else {
		r.TLS = nil
	}
	if auth {
		r.Header.Set("Authorization", "Bearer test-only")
	}
	w := httptest.NewRecorder()
	a.Handler().ServeHTTP(w, r)
	return w
}
func testRecord(op, slot string) SyncRecord {
	return SyncRecord{Version: 1, Operation: op, ItemID: "game", Content: digest([]byte("cue and every bin")), Kind: "game", Slot: slot, Device: "device-a", Compatibility: &SyncCompatibility{"gba", "disc-1", "com.retroarch", "1.22.2", "mgba", "unknown", "unknown", "arm64"}, Files: []SyncFile{{Role: "state", Mapping: "mGBA/game.state.auto", SHA256: digest([]byte("state")), Size: 5}}}
}
func uploadTestBlob(t *testing.T, a *App, data []byte) {
	t.Helper()
	w := syncRequest(a, "PUT", "blobs/"+digest(data), data, true, true)
	if w.Code != 200 {
		t.Fatalf("blob: %d %s", w.Code, w.Body)
	}
}
func publishTest(t *testing.T, a *App, r SyncRecord) SyncAcknowledgement {
	t.Helper()
	b, _ := json.Marshal(r)
	w := syncRequest(a, "POST", "records", b, true, true)
	if w.Code != 200 {
		t.Fatalf("publish: %d %s", w.Code, w.Body)
	}
	var ack SyncAcknowledgement
	if err := json.Unmarshal(w.Body.Bytes(), &ack); err != nil {
		t.Fatal(err)
	}
	return ack
}

func TestSyncAllSlotsRoundTripRestartAndLostAck(t *testing.T) {
	a := syncTestApp(t)
	uploadTestBlob(t, a, []byte("state"))
	uploadTestBlob(t, a, []byte("preview"))
	for i, slot := range []string{"auto", "manual", "1", "2", "99"} {
		r := testRecord(fmt.Sprintf("op%d", i), slot)
		if i == 0 {
			r.Files = append(r.Files, SyncFile{Role: "thumbnail", Mapping: "mGBA/game.state.auto.png", SHA256: digest([]byte("preview")), Size: 7, StateSHA256: digest([]byte("state"))})
		}
		first := publishTest(t, a, r)
		retry := publishTest(t, a, r)
		if first.Revision != retry.Revision || retry.NeedsAttention {
			t.Fatal("lost ack changed revision")
		}
	}
	cfg := a.saves.cfg
	if err := a.saves.db.Close(); err != nil {
		t.Fatal(err)
	}
	var err error
	a.saves, err = openSyncStore(cfg)
	if err != nil {
		t.Fatal(err)
	}
	w := syncRequest(a, "GET", "records", nil, true, true)
	var records []SyncStoredRecord
	if err := json.Unmarshal(w.Body.Bytes(), &records); err != nil || len(records) != 5 {
		t.Fatalf("restart: %s %v", w.Body, err)
	}
	for _, r := range records {
		for _, f := range r.Record.Files {
			w := syncRequest(a, "GET", "blobs/"+f.SHA256, nil, true, true)
			if w.Code != 200 || digest(w.Body.Bytes()) != f.SHA256 {
				t.Fatal("round trip failed")
			}
		}
	}
}
func TestSyncConcurrentBranchesAndExplicitResolution(t *testing.T) {
	a := syncTestApp(t)
	uploadTestBlob(t, a, []byte("state"))
	base := publishTest(t, a, testRecord("base", "auto"))
	var wg sync.WaitGroup
	acks := make(chan SyncAcknowledgement, 2)
	for _, op := range []string{"a", "b"} {
		wg.Add(1)
		go func(op string) {
			defer wg.Done()
			r := testRecord(op, "auto")
			r.BaseRevision = base.Revision
			ack, _, err := a.saves.publish(r)
			if err != nil {
				t.Error(err)
			}
			acks <- ack
		}(op)
	}
	wg.Wait()
	close(acks)
	var parents []int64
	for ack := range acks {
		parents = append(parents, ack.Revision)
	}
	w := syncRequest(a, "GET", "records", nil, true, true)
	var records []SyncStoredRecord
	json.Unmarshal(w.Body.Bytes(), &records)
	if len(records) != 3 || len(records[0].Heads) != 2 {
		t.Fatalf("branches lost: %s", w.Body)
	}
	r := testRecord("resolve", "auto")
	r.BaseRevision = parents[0]
	r.Resolves = parents[1:]
	ack := publishTest(t, a, r)
	if ack.NeedsAttention {
		t.Fatal("resolution did not remove chosen heads")
	}
	// Resolution never deletes an immutable version.
	w = syncRequest(a, "GET", "records", nil, true, true)
	json.Unmarshal(w.Body.Bytes(), &records)
	if len(records) != 4 {
		t.Fatal("version pruned")
	}
}
func TestSyncProgressPreservesBackwardSeeksAndChangedContent(t *testing.T) {
	a := syncTestApp(t)
	r := SyncRecord{Version: 1, Operation: "first", ItemID: "video", Content: digest([]byte("edition1")), Kind: "video", Slot: "progress", Device: "a", Locator: &SyncLocator{Position: 90, Duration: 100}}
	base := publishTest(t, a, r)
	r.Operation = "backward"
	r.BaseRevision = base.Revision
	r.Locator.Position = 10
	back := publishTest(t, a, r)
	if back.NeedsAttention {
		t.Fatal("sequential seek conflict")
	}
	r.Operation = "offline"
	r.Locator.Position = 80
	fork := publishTest(t, a, r)
	if !fork.NeedsAttention {
		t.Fatal("concurrent seek discarded")
	}
	r.Operation = "edition2"
	r.Content = digest([]byte("edition2"))
	b, _ := json.Marshal(r)
	if w := syncRequest(a, "POST", "records", b, true, true); w.Code != 409 {
		t.Fatal("cross-content parent accepted")
	}
	r.BaseRevision = 0
	if publishTest(t, a, r).NeedsAttention {
		t.Fatal("new content mixed")
	}
	book := SyncRecord{Version: 1, Operation: "book-place", ItemID: "book", Content: digest([]byte("epub-edition")), Kind: "book", Slot: "progress", Device: "reader", Locator: &SyncLocator{Page: 16, Fraction: .25}}
	bookBase := publishTest(t, a, book)
	if bookBase.NeedsAttention {
		t.Fatal("book progress unexpectedly conflicted")
	}
	book.Operation = "book-narration-place"
	book.BaseRevision = bookBase.Revision
	book.Locator.AudioPositionMS = 557463
	if publishTest(t, a, book).NeedsAttention {
		t.Fatal("book narration progress unexpectedly conflicted")
	}
	book.Operation = "book-text-place"
	book.BaseRevision = 0
	book.Content = digest([]byte("epub-edition-2"))
	book.Locator = &SyncLocator{Page: 20, Fraction: .25, Offset: 20650, ReadAt: 1795000000000}
	if publishTest(t, a, book).NeedsAttention {
		t.Fatal("book text place unexpectedly conflicted")
	}
	if listed := syncRequest(a, "GET", "records", nil, true, true); !bytes.Contains(listed.Body.Bytes(), []byte(`\"offset\":20650,\"readAt\":1795000000000`)) {
		t.Fatal("book text place was not kept in the stored manifest")
	}
	book.Locator = &SyncLocator{Page: 16, Fraction: .25}
	for name, record := range map[string]SyncRecord{
		"negative read time":  {Version: 1, Operation: "negative-read-at", ItemID: "book", Content: digest([]byte("epub-edition")), Kind: "book", Slot: "progress", Device: "reader", Locator: &SyncLocator{Page: 1, ReadAt: -1}},
		"negative text place": {Version: 1, Operation: "negative-offset", ItemID: "book", Content: digest([]byte("epub-edition")), Kind: "book", Slot: "progress", Device: "reader", Locator: &SyncLocator{Page: 1, Offset: -1}},
		"comic text place":    {Version: 1, Operation: "comic-offset", ItemID: "comic", Content: digest([]byte("comic-edition")), Kind: "comic", Slot: "progress", Device: "reader", Locator: &SyncLocator{Page: 1, Offset: 5}},
		"negative narration": func() SyncRecord {
			value := book
			value.Operation = "negative-narration"
			value.BaseRevision = 0
			value.Locator.AudioPositionMS = -1
			return value
		}(),
		"comic narration": {Version: 1, Operation: "comic-narration", ItemID: "comic", Content: digest([]byte("comic-edition")), Kind: "comic", Slot: "progress", Device: "reader", Locator: &SyncLocator{Page: 1, AudioPositionMS: 1}},
	} {
		body, _ := json.Marshal(record)
		if response := syncRequest(a, "POST", "records", body, true, true); response.Code != 400 {
			t.Fatalf("%s accepted: %d", name, response.Code)
		}
	}
}
func TestSyncFailClosedAndIntegrity(t *testing.T) {
	a := syncTestApp(t)
	for _, path := range []string{"records", "blobs/" + digest([]byte("state")), "content/game"} {
		if w := syncRequest(a, "GET", path, nil, false, true); w.Code != 401 {
			t.Fatalf("auth %s: %d", path, w.Code)
		}
		if w := syncRequest(a, "GET", path, nil, true, false); w.Code != 403 {
			t.Fatal("plaintext accepted")
		}
	}
	if w := syncRequest(a, "PUT", "blobs/"+digest([]byte("state")), []byte("wrong"), true, true); w.Code != 400 {
		t.Fatal("corruption accepted")
	}
	r := testRecord("missing", "auto")
	b, _ := json.Marshal(r)
	if w := syncRequest(a, "POST", "records", b, true, true); w.Code != 409 {
		t.Fatal("missing blob accepted")
	}
	uploadTestBlob(t, a, []byte("state"))
	publishTest(t, a, r)
	r.Device = "changed"
	b, _ = json.Marshal(r)
	if w := syncRequest(a, "POST", "records", b, true, true); w.Code != 409 {
		t.Fatal("operation mutated")
	}
	if _, err := a.saves.db.Exec("UPDATE blobs SET data=?", []byte("wrong")); err != nil {
		t.Fatal(err)
	}
	if w := syncRequest(a, "GET", "blobs/"+digest([]byte("state")), nil, true, true); w.Code != 500 {
		t.Fatal("corrupt stored data served")
	}
}
func TestSyncQuotaAndDiskFullDoNotPublish(t *testing.T) {
	a := syncTestApp(t)
	uploadTestBlob(t, a, []byte("state"))
	publishTest(t, a, testRecord("base", "auto"))
	a.saves.cfg.MaxRecords = 1
	r := testRecord("over", "1")
	b, _ := json.Marshal(r)
	if w := syncRequest(a, "POST", "records", b, true, true); w.Code != 507 {
		t.Fatal("record quota not enforced")
	}
	a.saves.cfg.MaxBytes = 5
	if w := syncRequest(a, "PUT", "blobs/"+digest([]byte("extra")), []byte("extra"), true, true); w.Code != 507 {
		t.Fatal("byte quota not enforced")
	}
	a.saves.cfg.MaxBytes = 4096
	a.saves.cfg.MaxRecords = 100
	// SQLite's page cap returns SQLITE_FULL deterministically, without filling
	// the host disk or touching another project's storage.
	a.saves.db.Exec("PRAGMA wal_checkpoint(TRUNCATE)")
	var pages int
	a.saves.db.QueryRow("PRAGMA page_count").Scan(&pages)
	a.saves.db.Exec(fmt.Sprintf("PRAGMA max_page_count=%d", pages))
	a.saves.cfg.MaxBlobBytes = 65536
	a.saves.cfg.MaxBytes = 65536
	data := bytes.Repeat([]byte("x"), 32768)
	if w := syncRequest(a, "PUT", "blobs/"+digest(data), data, true, true); w.Code != 507 {
		t.Fatalf("disk-full %d %s", w.Code, w.Body)
	}
	w := syncRequest(a, "GET", "records", nil, true, true)
	var records []SyncStoredRecord
	json.Unmarshal(w.Body.Bytes(), &records)
	if len(records) != 1 {
		t.Fatal("failed write changed published saves")
	}
}
func TestSyncManifestCorruption(t *testing.T) {
	a := syncTestApp(t)
	uploadTestBlob(t, a, []byte("state"))
	publishTest(t, a, testRecord("first", "auto"))
	if _, err := a.saves.db.Exec("UPDATE records SET body=replace(CAST(body AS TEXT),'device-a','device-b')"); err != nil {
		t.Fatal(err)
	}
	if w := syncRequest(a, "GET", "records", nil, true, true); w.Code != 500 {
		t.Fatal("valid JSON corruption was not detected")
	}
}

func TestSyncCompleteContentFingerprint(t *testing.T) {
	parts := []syncContentPart{{"primary", 0, "game.cue", 3, digest([]byte("cue"))}, {"disc-data", 1, "game.bin", 3, digest([]byte("bin"))}}
	before := syncContentIdentity(parts)
	if before != "1f16b0c524b2f0a82fee19b995da6679405499adaf711fd68bb2ee7f51716fe7" {
		t.Fatal("Android/server fingerprint contract changed")
	}
	unicodeParts := []syncContentPart{{"disc-data", 0, "😀.bin", 3, digest([]byte("cue"))}, {"disc-data", 0, "\uE000.bin", 3, digest([]byte("bin"))}}
	if syncContentIdentity(unicodeParts) != "73b37954e0fa5b62e20af4e23f5bb5f12d27b06ebfb6846447e0b44a410e3189" {
		t.Fatal("Android/server Unicode path ordering changed")
	}
	parts[1].SHA256 = digest([]byte("new"))
	if before == syncContentIdentity(parts) {
		t.Fatal("CUE sibling revision was ignored")
	}
}

func TestSyncUnsafeMappingsAndPrivateRoots(t *testing.T) {
	for _, p := range []string{"../state", "/state", "a\\b", "a:b", "a//b", "CON.srm", "LPT1", "x/../y", "x. ", "x\x00y", "a?b"} {
		if safeSyncMapping(p) {
			t.Errorf("unsafe %q", p)
		}
	}
	for _, p := range []string{"mGBA/Game.state.auto", "PCSX-ReARMed/ゲーム.srm"} {
		if !safeSyncMapping(p) {
			t.Errorf("safe rejected %q", p)
		}
	}
	root := t.TempDir()
	cfg := Config{Database: filepath.Join(root, "catalog.db"), Token: "test", SaveSync: &SyncConfig{Directory: filepath.Join(root, "media", "saves")}, Libraries: []LibraryConfig{{ID: "g", Name: "Games", Type: "game", Path: filepath.Join(root, "media")}}}
	if normalizeAndValidateConfig(&cfg) == nil {
		t.Fatal("scanned saves accepted")
	}
	private := filepath.Join(root, "private")
	os.Mkdir(private, 0755)
	if _, err := openSyncStore(SyncConfig{Directory: private}); err == nil {
		t.Fatal("public directory accepted")
	}
}
