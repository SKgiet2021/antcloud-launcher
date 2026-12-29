//go:build windows

package main

import (
	"os"
	"path/filepath"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

func newDownloads(logf func(string, ...any)) *Downloads {
	return &Downloads{
		Steam:     windowsSteamDir,
		Epic:      windowsProgramData,
		LastInput: windowsLastInput,
		Logf:      logf,
	}
}

func windowsSteamDir() (string, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Valve\Steam`, registry.QUERY_VALUE)
	if err != nil {
		if os.IsNotExist(err) {
			return "", nil
		}
		return "", err
	}
	defer k.Close()
	steam, _, err := k.GetStringValue("SteamPath")
	if err != nil {
		if os.IsNotExist(err) {
			return "", nil
		}
		return "", err
	}
	return filepath.FromSlash(steam), nil
}

func windowsProgramData() (string, error) {
	return windows.KnownFolderPath(windows.FOLDERID_ProgramData, 0)
}

var (
	getLastInputInfo = windows.NewLazySystemDLL("user32.dll").NewProc("GetLastInputInfo")
	getTickCount     = windows.NewLazySystemDLL("kernel32.dll").NewProc("GetTickCount")
)

type lastInputInfo struct {
	cbSize uint32
	dwTime uint32
}

func windowsLastInput() (time.Duration, error) {
	var info lastInputInfo
	info.cbSize = uint32(unsafe.Sizeof(info))
	r, _, err := getLastInputInfo.Call(uintptr(unsafe.Pointer(&info)))
	if r == 0 {
		return 0, err
	}
	now, _, _ := getTickCount.Call()
	idle := uint32(now) - info.dwTime
	return time.Duration(idle) * time.Millisecond, nil
}
