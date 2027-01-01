//go:build !windows

package main

import (
	"errors"
	"fmt"
	"os"
	"strings"
	"syscall"
)

func toMacRoot() (string, error) { return "", errors.New("no folder") }

func outboxDiskFree(string) (uint64, error) { return ^uint64(0), nil }

func outboxPlainDir(_ string, info os.FileInfo) bool {
	return info != nil && info.IsDir() && info.Mode()&os.ModeSymlink == 0
}

func outboxPlainFile(_ string, info os.FileInfo) bool {
	return info != nil && info.Mode().IsRegular() && info.Mode()&os.ModeSymlink == 0
}

func outboxHiddenFile(info os.FileInfo) bool {
	return strings.HasPrefix(info.Name(), ".")
}

func outboxOpenRead(path string) (*os.File, error) {
	return os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW, 0)
}

func outboxOpenForMove(path string) (*os.File, error) { return outboxOpenRead(path) }

func outboxRename(f *os.File, dst string) error {
	if err := os.Link(f.Name(), dst); err != nil {
		return err
	}
	if err := os.Remove(f.Name()); err != nil {
		_ = os.Remove(dst)
		return err
	}
	return nil
}

func outboxHandleFileID(f *os.File) (string, error) {
	info, err := f.Stat()
	if err != nil {
		return "", err
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok || st == nil {
		return "", errors.New("no file id")
	}
	return fmt.Sprintf("%d:%d:%d:%d", uint64(st.Dev), uint64(st.Ino), info.Size(), info.ModTime().UnixNano()), nil
}

func outboxBusyError(err error) bool {
	return errors.Is(err, syscall.EBUSY) || errors.Is(err, syscall.ETXTBSY)
}
