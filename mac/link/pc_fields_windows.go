//go:build windows

package main

import (
	"encoding/json"
	"errors"
	"os"
	"runtime"
	"time"
	"unicode/utf16"
	"unsafe"

	"golang.org/x/sys/windows"
)

var pcSysAllocStr = pcOleAuto.NewProc("SysAllocString")

// allocText hands Windows a BSTR it can use as a [in] string and free again.
func (uiaWindows) allocText(s string) *uint16 {
	units := append(utf16.Encode([]rune(s)), 0)
	p, _, _ := pcSysAllocStr.Call(uintptr(unsafe.Pointer(&units[0])))
	runtime.KeepAlive(units)
	if p == 0 {
		return nil
	}
	return (*uint16)(*(*unsafe.Pointer)(unsafe.Pointer(&p)))
}

type fieldWindows struct{ uiaWindows }

func (fieldWindows) mainScreen() (int, int, bool) {
	w, _, _ := pcMetrics.Call(smCXScreen)
	h, _, _ := pcMetrics.Call(smCYScreen)
	if int32(w) <= 0 || int32(h) <= 0 {
		return 0, 0, false
	}
	return int(int32(w)), int(int32(h)), true
}

func (fieldWindows) foreground() uintptr {
	fg, _, _ := pcForeground.Call()
	return fg
}

func (fieldWindows) windowTitle(hwnd uintptr) string { return pcWindowTitle(hwnd) }

func (fieldWindows) popups(hwnd uintptr) []uintptr { return pcPopups(hwnd) }

func (fieldWindows) windowPid(hwnd uintptr) uint32 { return pcWindowPid(hwnd) }

func (fieldWindows) selfPid() uint32 { return windows.GetCurrentProcessId() }

func (fieldWindows) locked() bool { return pcLocked() }

func (fieldWindows) lockScreen(hwnd uintptr) bool { return pcIsLockScreen(hwnd) }

func (fieldWindows) above(hwnd uintptr) bool { return pcAbove(hwnd) }

func (fieldWindows) hung(hwnd uintptr) bool {
	hung, _, _ := pcIsHung.Call(hwnd)
	return hung != 0
}

func (fieldWindows) newAutomation() (unsafe.Pointer, bool, error) { return newAutomation() }

// fieldsHelperMain is the hidden mode that runs one field act in a copy of
// this program. The request comes on stdin, the answer goes to stdout, and
// no window, tray, network or log is touched.
func fieldsHelperMain() int {
	useRealPixels()
	var res pcFieldsResult
	req, err := readFieldRequest(os.Stdin)
	if err != nil {
		res.Failed = true
	} else {
		err = onAutomationThread(func() error {
			defer pcRealPixels()()
			var aerr error
			res.Res, aerr = runFieldAction(fieldWindows{}, req, time.Now().Add(pcFieldsRead))
			return aerr
		})
		if errors.Is(err, errPCSlow) {
			res.Slow = true
		} else if err != nil {
			res.Failed = true
		}
	}
	out, jerr := json.Marshal(res)
	if jerr != nil {
		return 1
	}
	out = append(out, '\n')
	if _, werr := os.Stdout.Write(out); werr != nil {
		return 1
	}
	return 0
}
