//go:build !windows && !linux && !darwin

package server

import (
	"fmt"
	"os"
)

func openComicSource(path string) (*os.File, error) { return os.Open(path) }

func comicSourceStamp(file *os.File) (string, error) {
	return "", fmt.Errorf("comic revision caching requires Windows, Linux or macOS file change identity")
}
