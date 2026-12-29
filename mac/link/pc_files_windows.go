//go:build windows

package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	pcEFileOpNoInterface = 0x80004002
	pcEFileOpAbort       = 0x80004004

	pcFileAttrHidden       = 0x00000002
	pcFileAttrSystem       = 0x00000004
	pcFileAttrReparsePoint = 0x00000400

	pcMoveFileReplace = 0x00000001
)

var (
	pcShell32      = windows.NewLazySystemDLL("shell32.dll")
	pcKernel32File = windows.NewLazySystemDLL("kernel32.dll")
	pcSHFileOp     = pcShell32.NewProc("SHFileOperationW")
	pcSHQueryBin   = pcShell32.NewProc("SHQueryRecycleBinW")
	pcSHEmptyBin   = pcShell32.NewProc("SHEmptyRecycleBinW")
	pcGetDriveType = pcKernel32File.NewProc("GetDriveTypeW")
	pcMoveFileEx   = pcKernel32File.NewProc("MoveFileExW")

	pcClsidFileOp = windows.GUID{Data1: 0x3ad05575, Data2: 0x8857, Data3: 0x4850,
		Data4: [8]byte{0x92, 0x77, 0x11, 0xb8, 0x5b, 0xdb, 0x8e, 0x09}}
	pcIidFileOp = windows.GUID{Data1: 0x947aab5f, Data2: 0x0a5c, Data3: 0x4c13,
		Data4: [8]byte{0xb4, 0xd6, 0x4b, 0xf7, 0x83, 0x6f, 0xc9, 0xf8}}
	pcIidShellItem = windows.GUID{Data1: 0x43826d1e, Data2: 0xe718, Data3: 0x42ee,
		Data4: [8]byte{0xbc, 0x55, 0xa1, 0xe2, 0x61, 0xc3, 0x7b, 0xfe}}
	pcIidFileOpSink = windows.GUID{Data1: 0x04b0f1a7, Data2: 0x9490, Data3: 0x44bc,
		Data4: [8]byte{0x96, 0xe1, 0x42, 0x96, 0xa3, 0x12, 0x52, 0xe2}}
	pcIidUnknown = windows.GUID{Data4: [8]byte{0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
)

func pcFileAttrs(info os.FileInfo) (uint32, bool) {
	d, ok := info.Sys().(*syscall.Win32FileAttributeData)
	if !ok || d == nil {
		return 0, false
	}
	return d.FileAttributes, true
}

func pcIsReparse(info os.FileInfo) bool {
	if info.Mode()&os.ModeSymlink != 0 {
		return true
	}
	attrs, ok := pcFileAttrs(info)
	return ok && attrs&pcFileAttrReparsePoint != 0
}

func pcHidden(info os.FileInfo) bool {
	attrs, ok := pcFileAttrs(info)
	return ok && attrs&(pcFileAttrHidden|pcFileAttrSystem) != 0
}

func pcBinCount() (int, error) {
	count := 0
	err := pcShellWithin(5*time.Second, func() error {
		var info shQueryRbInfo
		info.cbSize = uint32(unsafe.Sizeof(info))
		hr, _, _ := pcSHQueryBin.Call(0, uintptr(unsafe.Pointer(&info)))
		if int32(hr) < 0 {
			return windows.Errno(hr)
		}
		if info.numItems > 0 {
			count = int(info.numItems)
		}
		return nil
	})
	return count, err
}

func pcQueryBinRoot(root string) error {
	rootPtr, err := windows.UTF16PtrFromString(root)
	if err != nil {
		return err
	}
	var info shQueryRbInfo
	info.cbSize = uint32(unsafe.Sizeof(info))
	hr, _, _ := pcSHQueryBin.Call(uintptr(unsafe.Pointer(rootPtr)), uintptr(unsafe.Pointer(&info)))
	runtime.KeepAlive(rootPtr)
	if int32(hr) < 0 {
		return windows.Errno(hr)
	}
	return nil
}

func pcEmptyBin() error {
	return pcShellWithin(60*time.Second, func() error {
		return onShellThread(func() error {
			hr, _, _ := pcSHEmptyBin.Call(0, 0, uintptr(sherbNoConfirmation|sherbNoProgressUI|sherbNoSound))
			if int32(hr) < 0 {
				return fmt.Errorf("empty recycle bin: %w", windows.Errno(hr))
			}
			return nil
		})
	})
}

// pcRecycle moves one path to the Recycle Bin and never deletes it for good.
// Before the shell is asked, the drive must be a fixed disk and its Recycle
// Bin must answer. Then IFileOperation is asked to recycle, and the progress
// sink stops it before any delete that Windows would do for good (a file
// larger than the bin allows, a bin turned off, a policy). Should Windows only
// notice that later, it asks the person on the PC instead of going on.
func pcRecycle(path string) error {
	root := filepath.VolumeName(path)
	if len(root) != 2 || root[1] != ':' {
		return errPCNoRecycle
	}
	root += `\`
	return pcShellWithin(20*time.Second, func() error {
		rootPtr, err := windows.UTF16PtrFromString(root)
		if err != nil {
			return errPCNoRecycle
		}
		kind, _, _ := pcGetDriveType.Call(uintptr(unsafe.Pointer(rootPtr)))
		runtime.KeepAlive(rootPtr)
		if uint32(kind) != driveFixed {
			return errPCNoRecycle
		}
		if err := pcQueryBinRoot(root); err != nil {
			return errPCNoRecycle
		}
		return pcRecycleShell(path)
	})
}

func pcRecycleShell(path string) error {
	pathPtr, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	defer runtime.KeepAlive(pathPtr)
	return onShellThread(func() error {
		pcSinkReset()
		var op *comObject
		hr, _, _ := pcCoCreate.Call(
			uintptr(unsafe.Pointer(&pcClsidFileOp)), 0, uintptr(clsctxAll),
			uintptr(unsafe.Pointer(&pcIidFileOp)), uintptr(unsafe.Pointer(&op)))
		if int32(hr) < 0 || op == nil {
			return fmt.Errorf("file operation: %w", windows.Errno(hr))
		}
		defer op.release()
		flags := uintptr(fofAllowUndo | fofNoConfirmation | fofSilent | fofNoErrorUI | fofWantNukeWarning | fofxRecycleOnDelete | fofxEarlyFailure)
		if hr := op.call(5, flags); int32(hr) < 0 {
			return fmt.Errorf("file operation flags: %w", windows.Errno(hr))
		}
		var cookie uint32
		if hr := op.call(3, pcSinkPointer(), uintptr(unsafe.Pointer(&cookie))); int32(hr) < 0 {
			return fmt.Errorf("file operation sink: %w", windows.Errno(hr))
		}
		defer op.call(4, uintptr(cookie))
		var item *comObject
		hr, _, _ = shCreateItem.Call(uintptr(unsafe.Pointer(pathPtr)), 0,
			uintptr(unsafe.Pointer(&pcIidShellItem)), uintptr(unsafe.Pointer(&item)))
		if int32(hr) < 0 || item == nil {
			return pcRecycleErr(uint32(hr))
		}
		defer item.release()
		if hr := op.call(18, uintptr(unsafe.Pointer(item)), 0); int32(hr) < 0 {
			return pcRecycleErr(uint32(hr))
		}
		if hr := op.call(21); int32(hr) < 0 {
			return pcRecycleErr(uint32(hr))
		}
		var aborted int32
		if hr := op.call(22, uintptr(unsafe.Pointer(&aborted))); int32(hr) < 0 {
			return fmt.Errorf("file operation result: %w", windows.Errno(hr))
		}
		if pcSinkRefused() {
			return errPCNoRecycle
		}
		if pcSinkNuked() {
			return errPCGone
		}
		if aborted != 0 {
			return errPCNoRecycle
		}
		return nil
	})
}

func pcRecycleErr(hr uint32) error {
	switch hr {
	case 0x80070020, 0x80070021: // sharing or lock violation
		return errPCBusy
	case 0x80070002, 0x80070003: // file or path not found
		return errPCNotFound
	}
	return fmt.Errorf("%w: 0x%08X", errPCNoRecycle, hr)
}

func pcMoveErr(err error) error {
	switch {
	case errors.Is(err, windows.ERROR_SHARING_VIOLATION),
		errors.Is(err, windows.ERROR_LOCK_VIOLATION),
		errors.Is(err, windows.ERROR_ACCESS_DENIED):
		return errPCBusy
	case errors.Is(err, windows.ERROR_FILE_EXISTS),
		errors.Is(err, windows.ERROR_ALREADY_EXISTS):
		return errPCExists
	case errors.Is(err, windows.ERROR_FILE_NOT_FOUND),
		errors.Is(err, windows.ERROR_PATH_NOT_FOUND):
		return errPCNotFound
	}
	if err == nil {
		return errors.New("Windows did not move it")
	}
	return err
}

func pcRenameFile(from, to string) error {
	return pcShellWithin(10*time.Second, func() error {
		fromPtr, err := windows.UTF16PtrFromString(from)
		if err != nil {
			return err
		}
		toPtr, err := windows.UTF16PtrFromString(to)
		if err != nil {
			return err
		}
		defer runtime.KeepAlive(fromPtr)
		defer runtime.KeepAlive(toPtr)
		r, _, e := pcMoveFileEx.Call(uintptr(unsafe.Pointer(fromPtr)), uintptr(unsafe.Pointer(toPtr)), 0)
		if int32(r) == 0 && strings.EqualFold(from, to) &&
			(errors.Is(e, windows.ERROR_ALREADY_EXISTS) || errors.Is(e, windows.ERROR_FILE_EXISTS)) {
			// Only the letter case changes: the name that is there is this file.
			r, _, e = pcMoveFileEx.Call(uintptr(unsafe.Pointer(fromPtr)), uintptr(unsafe.Pointer(toPtr)), pcMoveFileReplace)
		}
		if int32(r) != 0 {
			return nil
		}
		return pcMoveErr(e)
	})
}

func pcMoveFile(from, to string) error {
	return pcShellWithin(30*time.Second, func() error {
		fromPtr, err := windows.UTF16PtrFromString(from)
		if err != nil {
			return err
		}
		toPtr, err := windows.UTF16PtrFromString(to)
		if err != nil {
			return err
		}
		defer runtime.KeepAlive(fromPtr)
		defer runtime.KeepAlive(toPtr)
		r, _, e := pcMoveFileEx.Call(uintptr(unsafe.Pointer(fromPtr)), uintptr(unsafe.Pointer(toPtr)), 0)
		if int32(r) != 0 {
			return nil
		}
		if errors.Is(e, windows.ERROR_NOT_SAME_DEVICE) {
			return pcShellFileOp(foMove, from, to, fofNoConfirmation|fofSilent|fofNoErrorUI)
		}
		return pcMoveErr(e)
	})
}

func pcShellFileOp(wFunc uint32, from, to string, flags uint16) error {
	fromW, err := windows.UTF16FromString(from)
	if err != nil {
		return err
	}
	toW, err := windows.UTF16FromString(to)
	if err != nil {
		return err
	}
	// SHFILEOPSTRUCTW takes paths ended by two zero units.
	fromW = append(fromW, 0)
	toW = append(toW, 0)
	return onShellThread(func() error {
		op := shFileOpStructW{wFunc: wFunc, pFrom: &fromW[0], pTo: &toW[0], fFlags: flags}
		r, _, _ := pcSHFileOp.Call(uintptr(unsafe.Pointer(&op)))
		runtime.KeepAlive(fromW)
		runtime.KeepAlive(toW)
		if int32(r) != 0 {
			return pcShellOpErr(syscall.Errno(uint32(r)))
		}
		if op.fAnyOperationsAborted != 0 {
			return errPCBusy
		}
		return nil
	})
}

func pcShellOpErr(code syscall.Errno) error {
	switch code {
	case windows.ERROR_SHARING_VIOLATION, windows.ERROR_LOCK_VIOLATION, windows.ERROR_ACCESS_DENIED, 0x78:
		return errPCBusy
	case windows.ERROR_FILE_EXISTS, windows.ERROR_ALREADY_EXISTS:
		return errPCExists
	case windows.ERROR_FILE_NOT_FOUND, windows.ERROR_PATH_NOT_FOUND, 0x7C:
		return errPCNotFound
	}
	return fmt.Errorf("file operation failed: 0x%X", uint32(code))
}

// --- IFileOperationProgressSink: refuses any delete that is not a recycle ---

var (
	pcSinkOnce  sync.Once
	pcSinkCell  *uintptr
	pcSinkTable []uintptr
	pcSinkAbort atomic.Bool
	pcSinkNuke  atomic.Bool
)

func pcSinkReset() {
	pcSinkAbort.Store(false)
	pcSinkNuke.Store(false)
}

func pcSinkRefused() bool { return pcSinkAbort.Load() }

func pcSinkNuked() bool { return pcSinkNuke.Load() }

func pcSinkInit() {
	pcSinkOnce.Do(func() {
		pcSinkTable = []uintptr{
			syscall.NewCallback(pcSinkQueryInterface),
			syscall.NewCallback(pcSinkAddRef),
			syscall.NewCallback(pcSinkRelease),
			syscall.NewCallback(pcSinkStart),
			syscall.NewCallback(pcSinkFinish),
			syscall.NewCallback(pcSinkPreRename),
			syscall.NewCallback(pcSinkPostRename),
			syscall.NewCallback(pcSinkPreMove),
			syscall.NewCallback(pcSinkPostMove),
			syscall.NewCallback(pcSinkPreCopy),
			syscall.NewCallback(pcSinkPostCopy),
			syscall.NewCallback(pcSinkPreDelete),
			syscall.NewCallback(pcSinkPostDelete),
			syscall.NewCallback(pcSinkPreNew),
			syscall.NewCallback(pcSinkPostNew),
			syscall.NewCallback(pcSinkUpdateProgress),
			syscall.NewCallback(pcSinkResetTimer),
			syscall.NewCallback(pcSinkPauseTimer),
			syscall.NewCallback(pcSinkResumeTimer),
		}
		pcSinkCell = new(uintptr)
		*pcSinkCell = uintptr(unsafe.Pointer(&pcSinkTable[0]))
	})
}

func pcSinkPointer() uintptr {
	pcSinkInit()
	return uintptr(unsafe.Pointer(pcSinkCell))
}

func pcSinkQueryInterface(this unsafe.Pointer, riid *windows.GUID, out *uintptr) uintptr {
	if riid != nil && out != nil {
		g := *riid
		if g == pcIidUnknown || g == pcIidFileOpSink {
			*out = uintptr(this)
			return 0
		}
		*out = 0
	}
	return pcEFileOpNoInterface
}

func pcSinkAddRef(uintptr) uintptr  { return 1 }
func pcSinkRelease(uintptr) uintptr { return 0 }

func pcSinkStart(uintptr) uintptr                                { return 0 }
func pcSinkFinish(uintptr, uintptr) uintptr                      { return 0 }
func pcSinkPreRename(uintptr, uintptr, uintptr, uintptr) uintptr { return 0 }
func pcSinkPostRename(uintptr, uintptr, uintptr, uintptr, uintptr, uintptr) uintptr {
	return 0
}
func pcSinkPreMove(uintptr, uintptr, uintptr, uintptr, uintptr) uintptr { return 0 }
func pcSinkPostMove(uintptr, uintptr, uintptr, uintptr, uintptr, uintptr, uintptr) uintptr {
	return 0
}
func pcSinkPreCopy(uintptr, uintptr, uintptr, uintptr, uintptr) uintptr { return 0 }
func pcSinkPostCopy(uintptr, uintptr, uintptr, uintptr, uintptr, uintptr, uintptr) uintptr {
	return 0
}

// pcSinkPreDelete is asked before the shell deletes an item. Without
// TSF_DELETE_RECYCLE_IF_POSSIBLE Windows means to delete it for good, so the
// operation is stopped and the file stays where it is.
func pcSinkPreDelete(_ uintptr, flags, _ uintptr) uintptr {
	if flags&tsfRecycleIfPossible == 0 {
		pcSinkAbort.Store(true)
		return pcEFileOpAbort
	}
	return 0
}

// pcSinkPostDelete remembers a file that was deleted for good, as a last check
// even though pcSinkPreDelete should have stopped it before that. Windows
// gives no Recycle Bin item back for a permanent delete.
func pcSinkPostDelete(_ uintptr, _, _, hrDelete, created uintptr) uintptr {
	if int32(hrDelete) >= 0 && created == 0 {
		pcSinkNuke.Store(true)
	}
	return 0
}

func pcSinkPreNew(uintptr, uintptr, uintptr, uintptr) uintptr { return 0 }
func pcSinkPostNew(uintptr, uintptr, uintptr, uintptr, uintptr, uintptr, uintptr, uintptr) uintptr {
	return 0
}
func pcSinkUpdateProgress(uintptr, uintptr, uintptr) uintptr { return 0 }
func pcSinkResetTimer(uintptr) uintptr                       { return 0 }
func pcSinkPauseTimer(uintptr) uintptr                       { return 0 }
func pcSinkResumeTimer(uintptr) uintptr                      { return 0 }
