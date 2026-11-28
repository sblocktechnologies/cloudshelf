package server

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func listenerTLSFixture(t *testing.T, expires time.Time) (*TLSListenerConfig, *x509.CertPool) {
	t.Helper()
	root := t.TempDir()
	if err := os.Chmod(root, 0o700); err != nil {
		t.Fatal(err)
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: expires,
		IPAddresses: []net.IP{net.ParseIP("127.0.0.1")}, KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	private, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	cfg := &TLSListenerConfig{CertificateFile: filepath.Join(root, "certificate.pem"), PrivateKeyFile: filepath.Join(root, "private.pem"), WindowsACLVerified: true}
	if err := os.WriteFile(cfg.CertificateFile, certPEM, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cfg.PrivateKeyFile, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: private}), 0o600); err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(certPEM) {
		t.Fatal("fixture certificate")
	}
	return cfg, pool
}

func TestConfiguredTLSListenerAuthenticatesSyncWithoutPlaintextFallback(t *testing.T) {
	material, roots := listenerTLSFixture(t, time.Now().Add(time.Hour))
	root := t.TempDir()
	app, err := New(Config{Bind: "127.0.0.1:0", Database: filepath.Join(root, "catalog.db"), Token: "isolated-test-token", TLS: material, SaveSync: &SyncConfig{Directory: filepath.Join(root, "saves"), WindowsACLVerified: true}})
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	server, err := app.configuredHTTPServer(app.configSnapshot())
	if err != nil {
		t.Fatal(err)
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	done := make(chan error, 1)
	go func() { done <- server.ServeTLS(listener, "", "") }()
	client := &http.Client{Timeout: 3 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS13}}}
	defer client.CloseIdleConnections()
	url := "https://" + listener.Addr().String() + "/api/v1/sync/records"
	for _, authorized := range []bool{false, true} {
		request, _ := http.NewRequest(http.MethodGet, url, nil)
		if authorized {
			request.Header.Set("Authorization", "Bearer isolated-test-token")
		}
		response, err := client.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		want := http.StatusUnauthorized
		if authorized {
			want = http.StatusOK
		}
		if response.StatusCode != want || response.TLS == nil || response.TLS.Version != tls.VersionTLS13 {
			t.Fatalf("unexpected authenticated TLS result: status %d", response.StatusCode)
		}
	}
	plain := &http.Client{Timeout: 3 * time.Second}
	response, err := plain.Get("http://" + listener.Addr().String() + "/healthz")
	if err == nil {
		response.Body.Close()
		if response.StatusCode == http.StatusOK {
			t.Fatal("plaintext fallback was accepted")
		}
	}
	old := &http.Client{Timeout: 3 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12, MaxVersion: tls.VersionTLS12}}}
	response, err = old.Get(url)
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if response.TLS.Version != tls.VersionTLS12 || response.StatusCode != http.StatusUnauthorized {
		t.Fatal("API 26-compatible TLS 1.2 failed")
	}
	old.CloseIdleConnections()
	legacy := &http.Client{Timeout: 3 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS11, MaxVersion: tls.VersionTLS11}}}
	if response, err := legacy.Get(url); err == nil {
		response.Body.Close()
		t.Fatal("TLS 1.1 was accepted")
	}
	server.Close()
	if err := <-done; err != http.ErrServerClosed {
		t.Fatalf("listener exit: %v", err)
	}
}

func TestTLSConfigurationRejectsUnsafeOrExpiredMaterial(t *testing.T) {
	material, _ := listenerTLSFixture(t, time.Now().Add(time.Hour))
	cfg := Config{TLS: material, Libraries: []LibraryConfig{{ID: "games", Name: "Games", Type: "game", Path: filepath.Dir(material.PrivateKeyFile)}}}
	if err := validateTLSConfig(&cfg); err == nil {
		t.Fatal("catalog contained TLS material")
	}
	cfg.Libraries = nil
	if err := validateTLSConfig(&cfg); err != nil {
		t.Fatal(err)
	}
	copy := cloneConfig(cfg)
	copy.TLS.PrivateKeyFile = "changed"
	if cfg.TLS.PrivateKeyFile == "changed" {
		t.Fatal("TLS configuration alias")
	}
	if runtime.GOOS != "windows" {
		if err := os.Chmod(material.PrivateKeyFile, 0o644); err != nil {
			t.Fatal(err)
		}
		if _, err := loadListenerTLS(material); err == nil {
			t.Fatal("public private key accepted")
		}
	}
	expired, _ := listenerTLSFixture(t, time.Now().Add(-time.Minute))
	if _, err := loadListenerTLS(expired); err == nil {
		t.Fatal("expired certificate accepted")
	}
	missing := &TLSListenerConfig{CertificateFile: "/missing/certificate", PrivateKeyFile: "/missing/key"}
	if _, err := (&App{}).configuredHTTPServer(Config{TLS: missing}); err == nil {
		t.Fatal("bad TLS silently fell back to HTTP")
	}
}
