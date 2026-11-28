package server

import (
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Explicit emulator-only integration fixture. The normal suite skips it.
// No catalog media, real saves, or live server configuration is loaded.
func TestSyncAndroidRoundTripFixture(t *testing.T) {
	dir := os.Getenv("CLOUDSHELF_SYNC_FIXTURE_DIR")
	if dir == "" {
		t.Skip("emulator fixture was not requested")
	}
	a := syncTestApp(t)
	a.saves.cfg.MaxBytes = 4 << 20
	a.saves.cfg.MaxBlobBytes = 1 << 20
	ts := httptest.NewTLSServer(a.Handler())
	defer ts.Close()
	cert := ts.Certificate().Raw
	if err := os.WriteFile(filepath.Join(dir, "server.der"), cert, 0600); err != nil {
		t.Fatal(err)
	}
	config, _ := json.Marshal(map[string]string{"url": ts.URL, "token": "test-only"})
	if err := os.WriteFile(filepath.Join(dir, "endpoint.json"), config, 0600); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(120 * time.Second)
	for {
		if _, err := os.Stat(filepath.Join(dir, "done")); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("Android fixture did not complete")
		}
		time.Sleep(200 * time.Millisecond)
	}
	var records, blobs, conflicts int
	if err := a.saves.db.QueryRow("SELECT COUNT(*) FROM records").Scan(&records); err != nil {
		t.Fatal(err)
	}
	a.saves.db.QueryRow("SELECT COUNT(*) FROM blobs").Scan(&blobs)
	a.saves.db.QueryRow("SELECT COUNT(*) FROM (SELECT stream FROM heads GROUP BY stream HAVING COUNT(*)>1)").Scan(&conflicts)
	if records != 21 || blobs != 15 || conflicts != 1 {
		t.Fatalf("actual Android/server effects: records=%d blobs=%d conflicting streams=%d", records, blobs, conflicts)
	}
	rows, err := a.saves.db.Query("SELECT body FROM records")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	slots := map[string]int{}
	gameAutoVersions := 0
	for rows.Next() {
		var body []byte
		if err := rows.Scan(&body); err != nil {
			t.Fatal(err)
		}
		var record SyncRecord
		if err := json.Unmarshal(body, &record); err != nil {
			t.Fatal(err)
		}
		if record.ItemID == "fixture-game" && record.Slot == "auto" {
			gameAutoVersions++
		}
		if record.ItemID == "saf-fixture-game" {
			slots[record.Slot]++
		}
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	for _, slot := range []string{"auto", "manual", "number-1", "number-99", "battery-srm", "memory-card", "rtc"} {
		want := 1
		if slot == "auto" {
			want = 2
		}
		if slots[slot] != want {
			t.Fatalf("missing retained SAF slot/version %s: %v", slot, slots)
		}
	}
	if gameAutoVersions != 4 {
		t.Fatalf("game conflict choice discarded history: %d", gameAutoVersions)
	}
	t.Log("Verified game conflict choice after offline restart: all four auto-state versions retained")
	t.Log("Verified real-SAF fixture retention: seven distinct slots, both auto-state versions, battery, card and RTC")
	t.Logf("Verified actual TLS Android/server round trip: %d immutable records, %d blobs, %d preserved conflict", records, blobs, conflicts)
}
