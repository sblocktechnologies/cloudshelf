package server

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
)

var configIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$`)

type LibraryConfig struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Type string `json:"type"`
	Path string `json:"path,omitempty"`
}

type Config struct {
	TLS                 *TLSListenerConfig `json:"tls,omitempty"`
	SaveSync            *SyncConfig        `json:"saveSync,omitempty"`
	Bind                string             `json:"bind"`
	Database            string             `json:"database"`
	Token               string             `json:"token,omitempty"`
	AdminPasswordFile   string             `json:"adminPasswordFile,omitempty"`
	ScanIntervalMinutes int                `json:"scanIntervalMinutes"`
	FFmpegPath          string             `json:"ffmpegPath,omitempty"`
	FFprobePath         string             `json:"ffprobePath,omitempty"`
	// PopplerDir is the directory holding pdftotext, pdftohtml, pdftoppm and pdfimages. Empty means
	// look on PATH and in the usual install locations; see pdf_document.go.
	PopplerDir                string          `json:"popplerDir,omitempty"`
	TranscodeCache            string          `json:"transcodeCache,omitempty"`
	TranscodeCacheMaxBytes    int64           `json:"transcodeCacheMaxBytes,omitempty"`
	TranscodeCacheMaxAgeHours int             `json:"transcodeCacheMaxAgeHours,omitempty"`
	TranscodeMaxConcurrent    int             `json:"transcodeMaxConcurrent,omitempty"`
	TranscodeTimeoutSeconds   int             `json:"transcodeTimeoutSeconds,omitempty"`
	Libraries                 []LibraryConfig `json:"libraries"`

	sourcePath string
}

func LoadConfig(path string) (Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return Config{}, fmt.Errorf("read config: %w", err)
	}
	var cfg Config
	if err := json.Unmarshal(data, &cfg); err != nil {
		return cfg, fmt.Errorf("parse config: %w", err)
	}
	absolute, err := filepath.Abs(path)
	if err != nil {
		return cfg, fmt.Errorf("resolve config path: %w", err)
	}
	cfg.sourcePath = absolute
	if err := normalizeAndValidateConfig(&cfg); err != nil {
		return cfg, err
	}
	return cfg, nil
}

func normalizeAndValidateConfig(cfg *Config) error {
	if cfg.Bind == "" {
		cfg.Bind = "127.0.0.1:8765"
	}
	if cfg.Database == "" {
		cfg.Database = "catalog.db"
	}
	if cfg.ScanIntervalMinutes < 1 {
		cfg.ScanIntervalMinutes = 5
	}
	cfg.Database = expandHome(cfg.Database)
	cfg.AdminPasswordFile = expandHome(cfg.AdminPasswordFile)
	cfg.FFmpegPath = expandHome(cfg.FFmpegPath)
	cfg.FFprobePath = expandHome(cfg.FFprobePath)
	cfg.TranscodeCache = expandHome(cfg.TranscodeCache)
	cfg.PopplerDir = expandHome(cfg.PopplerDir)
	if cfg.PopplerDir != "" {
		if !filepath.IsAbs(cfg.PopplerDir) {
			return fmt.Errorf("popplerDir must be an absolute path")
		}
		if info, err := os.Stat(cfg.PopplerDir); err != nil || !info.IsDir() {
			return fmt.Errorf("popplerDir must name a directory")
		}
	}
	if cfg.TranscodeCacheMaxBytes <= 0 {
		cfg.TranscodeCacheMaxBytes = 20 << 30
	}
	if cfg.TranscodeCacheMaxAgeHours <= 0 {
		cfg.TranscodeCacheMaxAgeHours = 72
	}
	if cfg.TranscodeMaxConcurrent <= 0 {
		cfg.TranscodeMaxConcurrent = 1
	}
	if cfg.TranscodeTimeoutSeconds <= 0 {
		cfg.TranscodeTimeoutSeconds = 2 * 60 * 60
	}
	if cfg.TranscodeMaxConcurrent > 4 || cfg.TranscodeCacheMaxBytes < 256<<20 || cfg.TranscodeCacheMaxAgeHours > 24*365 || cfg.TranscodeTimeoutSeconds > 24*60*60 {
		return fmt.Errorf("invalid transcode resource limits")
	}
	for name, value := range map[string]string{"ffmpegPath": cfg.FFmpegPath, "ffprobePath": cfg.FFprobePath} {
		if value == "" {
			continue
		}
		if !filepath.IsAbs(value) {
			return fmt.Errorf("%s must be an absolute path", name)
		}
		info, err := os.Stat(value)
		if err != nil || !info.Mode().IsRegular() {
			return fmt.Errorf("%s must name a regular file", name)
		}
		if runtime.GOOS != "windows" && info.Mode().Perm()&0o111 == 0 {
			return fmt.Errorf("%s must be executable", name)
		}
	}
	if cfg.FFmpegPath != "" {
		if cfg.FFprobePath == "" {
			return fmt.Errorf("ffprobePath is required when ffmpegPath is configured")
		}
		if cfg.TranscodeCache == "" || !filepath.IsAbs(cfg.TranscodeCache) {
			return fmt.Errorf("transcodeCache must be an absolute path when ffmpegPath is configured")
		}
	}
	seen := map[string]bool{}
	for i := range cfg.Libraries {
		lib := &cfg.Libraries[i]
		lib.Path = expandHome(lib.Path)
		if !configIDPattern.MatchString(lib.ID) || lib.Name == "" || len(lib.Name) > 120 {
			return fmt.Errorf("invalid library configuration at index %d", i)
		}
		switch lib.Type {
		case "notebook":
			if lib.Path != "" {
				return fmt.Errorf("notebook library %q must not have a path", lib.ID)
			}
		case "game", "comic", "book", "music", "anime":
			if lib.Path == "" {
				return fmt.Errorf("scanned library %q requires a path", lib.ID)
			}
		default:
			return fmt.Errorf("invalid library type at index %d", i)
		}
		if seen[lib.ID] {
			return fmt.Errorf("duplicate library id %q", lib.ID)
		}
		seen[lib.ID] = true
	}
	if cfg.TranscodeCache != "" {
		cache, err := canonicalConfigPath(cfg.TranscodeCache)
		if err != nil {
			return fmt.Errorf("resolve transcodeCache: %w", err)
		}
		for _, lib := range cfg.Libraries {
			if lib.Path == "" {
				continue
			}
			root, err := canonicalConfigPath(lib.Path)
			if err != nil {
				return fmt.Errorf("resolve library %q path: %w", lib.ID, err)
			}
			if pathsOverlap(cache, root) {
				return fmt.Errorf("transcodeCache must not equal, contain, or be contained by library %q", lib.ID)
			}
		}
	}
	if err := validateTLSConfig(cfg); err != nil {
		return err
	}
	return validateSyncConfig(cfg)
}

func canonicalConfigPath(path string) (string, error) {
	absolute, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	probe := filepath.Clean(absolute)
	suffix := []string{}
	for {
		if resolved, resolveErr := filepath.EvalSymlinks(probe); resolveErr == nil {
			for index := len(suffix) - 1; index >= 0; index-- {
				resolved = filepath.Join(resolved, suffix[index])
			}
			return filepath.Clean(resolved), nil
		}
		parent := filepath.Dir(probe)
		if parent == probe {
			return "", fmt.Errorf("no resolvable parent for %q", path)
		}
		suffix = append(suffix, filepath.Base(probe))
		probe = parent
	}
}

func pathsOverlap(first, second string) bool {
	contains := func(root, candidate string) bool {
		relative, err := filepath.Rel(root, candidate)
		return err == nil && (relative == "." || relative != ".." && !strings.HasPrefix(relative, ".."+string(filepath.Separator)))
	}
	return contains(first, second) || contains(second, first)
}

// saveConfig atomically replaces the source file retained by LoadConfig. The
// temporary file and final config are owner-readable only.
func saveConfig(cfg Config) error {
	if cfg.sourcePath == "" {
		return fmt.Errorf("configuration was not loaded from a file")
	}
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	dir := filepath.Dir(cfg.sourcePath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".cloudshelf-config-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	defer os.Remove(name)
	if err = tmp.Chmod(0o600); err == nil {
		_, err = tmp.Write(data)
	}
	if err == nil {
		err = tmp.Sync()
	}
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err = os.Rename(name, cfg.sourcePath); err != nil {
		return err
	}
	if err = os.Chmod(cfg.sourcePath, 0o600); err != nil {
		return err
	}
	if directory, openErr := os.Open(dir); openErr == nil {
		err = directory.Sync()
		_ = directory.Close()
	}
	return err
}

func cloneConfig(cfg Config) Config {
	copy := cfg
	if cfg.TLS != nil {
		value := *cfg.TLS
		copy.TLS = &value
	}
	if cfg.SaveSync != nil {
		value := *cfg.SaveSync
		copy.SaveSync = &value
	}
	copy.Libraries = append([]LibraryConfig(nil), cfg.Libraries...)
	return copy
}

func expandHome(path string) string {
	if path == "~" || len(path) > 2 && path[:2] == "~/" {
		if home, err := os.UserHomeDir(); err == nil {
			if path == "~" {
				return home
			}
			return filepath.Join(home, path[2:])
		}
	}
	return path
}
