package server

import (
	"context"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestRunContextListensBeforeInitialScanFinishes(t *testing.T) {
	root := t.TempDir()
	library := filepath.Join(root, "games")
	if err := os.MkdirAll(library, 0o755); err != nil {
		t.Fatal(err)
	}
	game := filepath.Join(library, "game.gba")
	if err := os.WriteFile(game, []byte("rom"), 0o644); err != nil {
		t.Fatal(err)
	}
	probe, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	address := probe.Addr().String()
	if err := probe.Close(); err != nil {
		t.Fatal(err)
	}

	originalHash := hashFileForScan
	started := make(chan struct{})
	release := make(chan struct{})
	released := false
	hashFileForScan = func(path string) (string, error) {
		close(started)
		<-release
		return hashFile(path)
	}
	t.Cleanup(func() {
		hashFileForScan = originalHash
		if !released {
			close(release)
		}
	})

	app, err := NewForServing(Config{Bind: address, Database: filepath.Join(root, "catalog.db"), Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: library}}})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- app.RunContext(ctx) }()
	select {
	case <-started:
	case err := <-done:
		t.Fatalf("server stopped before scan: %v", err)
	case <-time.After(3 * time.Second):
		t.Fatal("initial scan did not start")
	}
	client := &http.Client{Timeout: 3 * time.Second}
	response, err := client.Get("http://" + address + "/healthz")
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("health status=%d", response.StatusCode)
	}
	close(release)
	released = true
	cancel()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if err := app.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestRunContextStopsBeforeDatabaseClose(t *testing.T) {
	app, err := New(Config{Bind: "127.0.0.1:0", Database: filepath.Join(t.TempDir(), "catalog.db")})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- app.RunContext(ctx) }()
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("shutdown did not finish")
	}
	if err := app.Close(); err != nil {
		t.Fatal(err)
	}
}
