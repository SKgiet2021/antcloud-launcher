package main

import (
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	wsDlgFrame = 0x00400000
)

var (
	pcNewsScanMu    sync.Mutex
	pcNewsScanFg    uintptr
	pcNewsScanSeen  []newsSeen
	pcNewsScanProgs map[uintptr]pcNewsProc
	pcNewsEach      = syscall.NewCallback(func(hwnd, _ uintptr) uintptr {
		pcNewsConsider(hwnd)
		return 1
	})
)

type pcNewsProc struct {
	pid     uint32
	program string
}

type newsWindows struct{}

func pcNewsSource() newsSource { return newsWindows{} }

func (newsWindows) scan() []newsSeen {
	pcNewsScanMu.Lock()
	defer pcNewsScanMu.Unlock()
	pcNewsScanSeen = nil
	if pcNewsScanProgs == nil {
		pcNewsScanProgs = map[uintptr]pcNewsProc{}
	}
	pcNewsScanFg, _, _ = pcForeground.Call()
	_ = windows.EnumWindows(pcNewsEach, nil)
	if len(pcNewsScanProgs) > 512 {
		clear(pcNewsScanProgs)
	}
	return append([]newsSeen(nil), pcNewsScanSeen...)
}

// pcNewsConsider is one window of EnumWindows. It must be cheap: it runs
// every 200 ms while someone waits.
func pcNewsConsider(hwnd uintptr) {
	if hwnd == 0 || !windows.IsWindowVisible(windows.HWND(hwnd)) {
		return
	}
	cls := pcClassName(hwnd)
	lower := strings.ToLower(cls)
	switch lower {
	case "#32768", "tooltips_class32", "xaml_windowedpopupclass", "shell_traywnd", "shell_secondarytraywnd",
		"notifyiconoverflowwindow", "toplevelwindowforoverflowxamlisland":
		return
	}
	var cloaked uint32
	if hr, _, _ := pcDwmCloaked.Call(hwnd, dwmwaCloaked, uintptr(unsafe.Pointer(&cloaked)), unsafe.Sizeof(cloaked)); int32(hr) == 0 && cloaked != 0 {
		return
	}
	pid := pcWindowPid(hwnd)
	if pid == 0 || pid == windows.GetCurrentProcessId() {
		return
	}
	title := pcWindowTitle(hwnd)
	style, _, _ := pcGetLongPtr.Call(hwnd, gwlStyle)
	exStyle, _, _ := pcGetLongPtr.Call(hwnd, gwlExStyle)
	if uint32(exStyle)&uint32(wsExToolWindow) != 0 && title == "" {
		return
	}
	var r pcRect
	if ok, _, _ := pcGetWinRect.Call(hwnd, uintptr(unsafe.Pointer(&r))); ok == 0 {
		return
	}
	if r.right-r.left < 80 || r.bottom-r.top < 40 {
		return
	}
	program := pcNewsWindowProgram(hwnd, pid)
	if program == "lockapp" {
		return
	}
	owner, _, _ := pcGetWindow.Call(hwnd, gwOwner)
	dialog := lower == "#32770" || (owner != 0 && uint32(style)&(wsPopup|wsDlgFrame) != 0)
	pcNewsScanSeen = append(pcNewsScanSeen, newsSeen{
		Handle:  hwnd,
		Title:   title,
		Program: program,
		Dialog:  dialog,
		Front:   hwnd == pcNewsScanFg,
	})
}

func pcNewsWindowProgram(hwnd uintptr, pid uint32) string {
	if e, ok := pcNewsScanProgs[hwnd]; ok && e.pid == pid {
		return e.program
	}
	program := pcProcessProgram(pid)
	pcNewsScanProgs[hwnd] = pcNewsProc{pid: pid, program: program}
	return program
}

func pcProcessProgram(pid uint32) string {
	process, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return ""
	}
	defer windows.CloseHandle(process)
	buf := make([]uint16, windows.MAX_LONG_PATH)
	n := uint32(len(buf))
	if windows.QueryFullProcessImageName(process, 0, &buf[0], &n) != nil {
		return ""
	}
	return pcNewsProgramName(filepath.Base(windows.UTF16ToString(buf[:n])))
}
