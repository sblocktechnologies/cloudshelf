//go:build linux || darwin

package server

import (
	"fmt"
	"os"
	"reflect"
)

func openComicSource(path string) (*os.File, error) { return os.Open(path) }

func comicSourceStamp(file *os.File) (string, error) {
	info, err := file.Stat()
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() {
		return "", fmt.Errorf("comic source is not a regular file")
	}
	// Include the device as well as inode, nanosecond mtime and ctime.
	dev := reflect.ValueOf(info.Sys()).Elem().FieldByName("Dev")
	return fmt.Sprintf("%v:%s", dev.Interface(), fileChangeFingerprint(info)), nil
}
