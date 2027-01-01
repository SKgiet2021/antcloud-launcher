//go:build !windows

package main

import (
	"errors"
	"fmt"
	"os"
	"syscall"
)

// pcFileID is the file's device, inode, size and time of the last change.
func pcFileID(path string) (string, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return "", err
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok || st == nil {
		return "", errors.New("no file id")
	}
	return fmt.Sprintf("%d:%d:%d:%d", uint64(st.Dev), uint64(st.Ino), info.Size(), info.ModTime().UnixNano()), nil
}
