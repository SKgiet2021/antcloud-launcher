//go:build windows

package main

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	outboxAttrDirectory          = 0x00000010
	outboxAttrOffline            = 0x00001000
	outboxAttrRecallOnOpen       = 0x00040000
	outboxAttrRecallOnDataAccess = 0x00400000
)

// toMacRoot is Downloads\To Mac for the signed-in Windows user.
func toMacRoot() (string, error) {
	from, err := sendRoot()
	if err != nil {
		return "", err
	}
	return filepath.Join(filepath.Dir(from), outboxFolderName), nil
}

func outboxDiskFree(path string) (uint64, error) { return diskFree(path) }

func outboxIsReparseAny(path string, info os.FileInfo) bool {
	if info.Mode()&os.ModeSymlink != 0 {
		return true
	}
	attrs, ok := pcFileAttrs(info)
	return ok && attrs&pcFileAttrReparsePoint != 0
}

func outboxPlainDir(path string, info os.FileInfo) bool {
	if info == nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return false
	}
	return !outboxIsReparseAny(path, info)
}

// outboxPlainFile lets only files that are on this disk pass: no links or
// junctions, no hidden or system files, and no OneDrive file kept online only.
func outboxPlainFile(path string, info os.FileInfo) bool {
	if info == nil || !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0 {
		return false
	}
	attrs, ok := pcFileAttrs(info)
	if !ok {
		return false
	}
	if attrs&(pcFileAttrHidden|pcFileAttrSystem|outboxAttrDirectory) != 0 {
		return false
	}
	if attrs&(outboxAttrOffline|outboxAttrRecallOnOpen|outboxAttrRecallOnDataAccess) != 0 {
		return false
	}
	if attrs&pcFileAttrReparsePoint != 0 {
		tag, ok := pcReparseTag(path)
		if !ok || !pcReparseTagAllowed(tag) {
			return false
		}
	}
	return true
}

func outboxHiddenFile(info os.FileInfo) bool {
	attrs, ok := pcFileAttrs(info)
	return ok && attrs&(pcFileAttrHidden|pcFileAttrSystem) != 0
}

// outboxOpenRead opens the file without following a reparse point and sharing
// only for reading, so it fails while another program has it open for writing.
func outboxOpenRead(path string) (*os.File, error) {
	return outboxOpen(path, windows.GENERIC_READ, windows.FILE_SHARE_READ|windows.FILE_SHARE_DELETE)
}

func outboxOpenForMove(path string) (*os.File, error) {
	// Keep the checked name in place until the rename finishes.
	return outboxOpen(path, windows.GENERIC_READ|windows.DELETE, windows.FILE_SHARE_READ)
}

func outboxOpen(path string, access, share uint32) (*os.File, error) {
	p, err := windows.UTF16PtrFromString(pcWindowsPath(path))
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateFile(p, access, share, nil, windows.OPEN_EXISTING,
		windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return nil, err
	}
	var info syscall.ByHandleFileInformation
	if err := syscall.GetFileInformationByHandle(syscall.Handle(h), &info); err != nil {
		windows.CloseHandle(h)
		return nil, err
	}
	bad := pcFileAttrHidden | pcFileAttrSystem | outboxAttrDirectory |
		outboxAttrOffline | outboxAttrRecallOnOpen | outboxAttrRecallOnDataAccess
	if info.FileAttributes&uint32(bad) != 0 {
		windows.CloseHandle(h)
		return nil, errors.New("not a plain file")
	}
	return os.NewFile(uintptr(h), path), nil
}

// Rename the same file we checked. ReplaceIfExists stays off.
func outboxRename(f *os.File, dst string) error {
	name, err := windows.UTF16FromString(pcWindowsPath(dst))
	if err != nil {
		return err
	}
	var info struct {
		replace uint32
		root    windows.Handle
		length  uint32
		name    [windows.MAX_LONG_PATH]uint16
	}
	if len(name) > len(info.name) {
		return windows.ERROR_FILENAME_EXCED_RANGE
	}
	info.length = uint32(len(name)-1) * 2
	copy(info.name[:], name)
	return windows.SetFileInformationByHandle(windows.Handle(f.Fd()), windows.FileRenameInfo,
		(*byte)(unsafe.Pointer(&info)), uint32(unsafe.Offsetof(info.name))+uint32(len(name))*2)
}

func outboxHandleFileID(f *os.File) (string, error) {
	return pcHandleID(syscall.Handle(f.Fd()))
}

func outboxBusyError(err error) bool {
	return errors.Is(err, windows.ERROR_SHARING_VIOLATION) || errors.Is(err, windows.ERROR_LOCK_VIOLATION)
}
