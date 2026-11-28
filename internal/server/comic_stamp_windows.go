package server

import (
	"fmt"
	"os"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Exclude write sharing so a writer cannot keep LastWriteTime/ChangeTime
// pending while a cached revision is checked. Rename sharing is checked by
// reopening the pathname after validation.
func openComicSource(path string) (*os.File, error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	handle, err := windows.CreateFile(name, windows.GENERIC_READ, windows.FILE_SHARE_READ|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, err
	}
	return os.NewFile(uintptr(handle), path), nil
}

// FileBasicInfo includes NTFS ChangeTime, unlike os.FileInfo on Windows.
// LastWriteTime alone misses same-size edits with a restored modification time.
func comicSourceStamp(file *os.File) (string, error) {
	var basic struct {
		CreationTime, LastAccessTime, LastWriteTime, ChangeTime int64
		FileAttributes                                          uint32
	}
	handle := windows.Handle(file.Fd())
	if err := windows.GetFileInformationByHandleEx(handle, windows.FileBasicInfo, (*byte)(unsafe.Pointer(&basic)), uint32(unsafe.Sizeof(basic))); err != nil {
		return "", err
	}
	var identity windows.ByHandleFileInformation
	if err := windows.GetFileInformationByHandle(handle, &identity); err != nil {
		return "", err
	}
	info, err := file.Stat()
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() || basic.ChangeTime == 0 {
		return "", fmt.Errorf("comic source has no reliable revision identity")
	}
	return fmt.Sprintf("%d:%d:%d:%d:%d:%d", identity.VolumeSerialNumber, identity.FileIndexHigh, identity.FileIndexLow, info.Size(), basic.LastWriteTime, basic.ChangeTime), nil
}
