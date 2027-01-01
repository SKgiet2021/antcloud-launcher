//go:build windows

package main

import (
	"fmt"
	"path/filepath"
	"strings"
	"syscall"
)

// Use the same long path for native calls as Go uses for opening files.
func pcWindowsPath(path string) string {
	if len(path) < 240 || !filepath.IsAbs(path) || strings.HasPrefix(path, `\\?\`) || strings.HasPrefix(path, `\\.\`) {
		return path
	}
	path = filepath.Clean(path)
	if strings.HasPrefix(path, `\\`) {
		return `\\?\UNC\` + path[2:]
	}
	return `\\?\` + path
}

// pcFileID is the file's volume, file number, size and time of the last
// change, read without following links and without needing access rights.
func pcFileID(path string) (string, error) {
	p, err := syscall.UTF16PtrFromString(pcWindowsPath(path))
	if err != nil {
		return "", err
	}
	h, err := syscall.CreateFile(p, 0,
		syscall.FILE_SHARE_READ|syscall.FILE_SHARE_WRITE|syscall.FILE_SHARE_DELETE,
		nil, syscall.OPEN_EXISTING,
		syscall.FILE_FLAG_BACKUP_SEMANTICS|syscall.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return "", err
	}
	defer syscall.CloseHandle(h)
	return pcHandleID(h)
}

func pcHandleID(h syscall.Handle) (string, error) {
	var info syscall.ByHandleFileInformation
	if err := syscall.GetFileInformationByHandle(h, &info); err != nil {
		return "", err
	}
	index := uint64(info.FileIndexHigh)<<32 | uint64(info.FileIndexLow)
	size := uint64(info.FileSizeHigh)<<32 | uint64(info.FileSizeLow)
	write := uint64(info.LastWriteTime.HighDateTime)<<32 | uint64(info.LastWriteTime.LowDateTime)
	return fmt.Sprintf("%d:%d:%d:%d", info.VolumeSerialNumber, index, size, write), nil
}
