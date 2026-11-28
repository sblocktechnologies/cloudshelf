package server

import (
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"time"
)

// TLSListenerConfig contains file paths only. Private key bytes are never part
// of a catalog, configuration response, or save manifest.
type TLSListenerConfig struct {
	CertificateFile    string `json:"certificateFile"`
	PrivateKeyFile     string `json:"privateKeyFile"`
	WindowsACLVerified bool   `json:"windowsAclVerified,omitempty"`
}

func validateTLSConfig(cfg *Config) error {
	if cfg.TLS == nil {
		return nil
	}
	cfg.TLS.CertificateFile = expandHome(cfg.TLS.CertificateFile)
	cfg.TLS.PrivateKeyFile = expandHome(cfg.TLS.PrivateKeyFile)
	for _, name := range []string{cfg.TLS.CertificateFile, cfg.TLS.PrivateKeyFile} {
		if !filepath.IsAbs(name) {
			return errors.New("TLS requires absolute certificate and private-key file paths")
		}
		resolved, err := canonicalConfigPath(name)
		if err != nil {
			return err
		}
		for _, library := range cfg.Libraries {
			if library.Path == "" {
				continue
			}
			root, err := canonicalConfigPath(library.Path)
			if err != nil {
				return err
			}
			if pathsOverlap(resolved, root) {
				return errors.New("TLS material must be outside every catalog library")
			}
		}
	}
	_, err := loadListenerTLS(cfg.TLS)
	return err
}

func loadListenerTLS(cfg *TLSListenerConfig) (*tls.Config, error) {
	if cfg == nil {
		return nil, nil
	}
	for _, name := range []string{cfg.CertificateFile, cfg.PrivateKeyFile} {
		info, err := os.Lstat(name)
		if err != nil || !info.Mode().IsRegular() || info.Size() > 1<<20 {
			return nil, errors.New("TLS certificate and key must be existing regular files smaller than 1 MiB")
		}
	}
	key, err := os.Stat(cfg.PrivateKeyFile)
	if err != nil {
		return nil, err
	}
	parent, err := os.Stat(filepath.Dir(cfg.PrivateKeyFile))
	if err != nil {
		return nil, err
	}
	if runtime.GOOS == "windows" {
		if !cfg.WindowsACLVerified {
			return nil, errors.New("TLS on Windows requires an audited owner/admin-only key-directory ACL and windowsAclVerified")
		}
	} else if key.Mode().Perm()&0o077 != 0 || parent.Mode().Perm()&0o077 != 0 {
		return nil, errors.New("TLS private key and its parent directory must be owner-only")
	}
	certificate, err := tls.LoadX509KeyPair(cfg.CertificateFile, cfg.PrivateKeyFile)
	if err != nil {
		return nil, fmt.Errorf("load TLS certificate and key: %w", err)
	}
	leaf, err := x509.ParseCertificate(certificate.Certificate[0])
	if err != nil {
		return nil, fmt.Errorf("parse TLS certificate: %w", err)
	}
	if now := time.Now(); now.Before(leaf.NotBefore) || !now.Before(leaf.NotAfter) {
		return nil, errors.New("TLS certificate is not currently valid; renew it before starting the listener")
	}
	return &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{certificate}, CipherSuites: []uint16{
		tls.TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, tls.TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,
		tls.TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, tls.TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
		tls.TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256, tls.TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
	}}, nil // TLS 1.2 AEAD supports the app's API 26 minimum; TLS 1.3 stays enabled.
}

func (a *App) configuredHTTPServer(cfg Config) (*http.Server, error) {
	transport, err := loadListenerTLS(cfg.TLS)
	if err != nil {
		return nil, err // Never fall back to HTTP after a TLS configuration failure.
	}
	return &http.Server{Addr: cfg.Bind, Handler: a.Handler(), TLSConfig: transport, ReadHeaderTimeout: 10 * time.Second}, nil
}
