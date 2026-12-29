//go:build windows

package main

import (
	"errors"
	"os"
	"path/filepath"
	"unsafe"

	"golang.org/x/sys/windows"
)

func newFiles(logf func(string, ...any)) *Files {
	return &Files{Root: sendRoot, Free: diskFree, LinkFile: os.Link, Logf: logf}
}

// sendRoot is Downloads\From Mac for the signed-in Windows user.
func sendRoot() (string, error) {
	dir, err := windows.KnownFolderPath(windows.FOLDERID_Downloads, 0)
	if err != nil || dir == "" {
		home, homeErr := os.UserHomeDir()
		if homeErr != nil || home == "" {
			if err == nil {
				err = homeErr
			}
			if err == nil {
				err = os.ErrNotExist
			}
			return "", err
		}
		dir = filepath.Join(home, "Downloads")
	}
	return filepath.Join(dir, "From Mac"), nil
}

var getDiskFreeSpaceEx = windows.NewLazySystemDLL("kernel32.dll").NewProc("GetDiskFreeSpaceExW")

func diskFree(path string) (uint64, error) {
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	var free uint64
	r, _, e := getDiskFreeSpaceEx.Call(uintptr(unsafe.Pointer(p)),
		uintptr(unsafe.Pointer(&free)), 0, 0)
	if r == 0 {
		return 0, e
	}
	return free, nil
}

func diskFullError(err error) bool {
	return errors.Is(err, windows.Errno(112)) || errors.Is(err, windows.Errno(39))
}
