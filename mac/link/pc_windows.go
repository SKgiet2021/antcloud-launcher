package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const (
	pcCreateNoWindow = 0x08000000

	gwlExStyle     = uintptr(0xffffffec) // -20
	wsExToolWindow = uintptr(0x00000080)
	dwmwaCloaked   = uintptr(14)
	dwmwaExtFrame  = uintptr(9) // DWMWA_EXTENDED_FRAME_BOUNDS
	swMaximize     = uintptr(3)
	swMinimize     = uintptr(6)
	swRestore      = uintptr(9)

	swpNoZOrder       = 0x0004
	swpNoActivate     = 0x0010
	swpAsyncWindowPos = 0x4000

	wsThickFrame   = 0x00040000
	wsMaximizeBox  = 0x00010000
	monitorNearest = uintptr(2) // MONITOR_DEFAULTTONEAREST

	vkMenu          = 0x12
	keyeventfKeyUp  = 0x0002
	mbYesNo         = 0x0004
	mbIconQuestion  = 0x0020
	mbTopmost       = 0x00040000
	mbSetForeground = 0x00010000
	mbDefault2      = 0x00000100
	idYes           = 6
	idNo            = 7
	wmCommand       = 0x0111

	clsctxAll    = 23
	clsctxInproc = 1
	eRender      = 0
	eConsole     = 0
)

var (
	pcUser32       = windows.NewLazySystemDLL("user32.dll")
	pcDwmapi       = windows.NewLazySystemDLL("dwmapi.dll")
	pcOle32        = windows.NewLazySystemDLL("ole32.dll")
	pcGetLongPtr   = pcUser32.NewProc("GetWindowLongPtrW")
	pcTextLength   = pcUser32.NewProc("GetWindowTextLengthW")
	pcGetText      = pcUser32.NewProc("GetWindowTextW")
	pcShowWindow   = pcUser32.NewProc("ShowWindow")
	pcShowAsync    = pcUser32.NewProc("ShowWindowAsync")
	pcIsIconic     = pcUser32.NewProc("IsIconic")
	pcIsZoomed     = pcUser32.NewProc("IsZoomed")
	pcSetWindowPos = pcUser32.NewProc("SetWindowPos")
	pcGetWinRect   = pcUser32.NewProc("GetWindowRect")
	pcMonitorFrom  = pcUser32.NewProc("MonitorFromWindow")
	pcGetMonInfo   = pcUser32.NewProc("GetMonitorInfoW")
	pcSetForegrnd  = pcUser32.NewProc("SetForegroundWindow")
	pcKeybdEvent   = pcUser32.NewProc("keybd_event")
	pcSendTimeout  = pcUser32.NewProc("SendMessageTimeoutW")
	pcDwmCloaked   = pcDwmapi.NewProc("DwmGetWindowAttribute")
	pcCoCreate     = pcOle32.NewProc("CoCreateInstance")
	pcMsgBoxTimed  = pcUser32.NewProc("MessageBoxTimeoutW")
	pcPostMessage  = pcUser32.NewProc("PostMessageW")
	pcEnumThread   = pcUser32.NewProc("EnumThreadWindows")
	pcThreadId     = windows.NewLazySystemDLL("kernel32.dll").NewProc("GetCurrentThreadId")

	pcAskMu   sync.Mutex
	pcAskTid  uintptr
	pcAskStop = syscall.NewCallback(func(hwnd, _ uintptr) uintptr {
		if windows.IsWindowVisible(windows.HWND(hwnd)) {
			// WM_COMMAND with IDNO is the same as pressing No.
			pcPostMessage.Call(hwnd, wmCommand, idNo, 0)
		}
		return 1
	})

	pcClsidMMDeviceEnumerator = windows.GUID{Data1: 0xbcde0395, Data2: 0xe52f, Data3: 0x467c,
		Data4: [8]byte{0x8e, 0x3d, 0xc4, 0x57, 0x92, 0x91, 0x69, 0x2e}}
	pcIidIMMDeviceEnumerator = windows.GUID{Data1: 0xa95664d2, Data2: 0x9614, Data3: 0x4f35,
		Data4: [8]byte{0xa7, 0x46, 0xde, 0x8d, 0xb6, 0x36, 0x17, 0xe6}}
	pcIidIAudioEndpointVolume = windows.GUID{Data1: 0x5cdf2c82, Data2: 0x841e, Data3: 0x4546,
		Data4: [8]byte{0x97, 0x22, 0x0c, 0xf7, 0x40, 0x78, 0x22, 0x9a}}
)

// askPC asks the pairing question with a time limit a little shorter than the
// Mac's request, and closes it when the request ends. A question nobody
// answers is a no.
func askPC(ctx context.Context, name string, alreadyPaired bool) bool {
	text := pcPairText(name, alreadyPaired)
	t, err := windows.UTF16PtrFromString(text)
	if err != nil {
		return false
	}
	title, err := windows.UTF16PtrFromString("Antcloud Link")
	if err != nil {
		return false
	}
	flags := uintptr(mbYesNo | mbIconQuestion | mbTopmost | mbSetForeground | mbDefault2)
	ms := uint32(pcPairWait / time.Millisecond)
	if deadline, ok := ctx.Deadline(); ok {
		left := time.Until(deadline) - 500*time.Millisecond
		if left < 100*time.Millisecond {
			left = 100 * time.Millisecond
		}
		if n := uint32(left / time.Millisecond); n < ms {
			ms = n
		}
	}
	done := make(chan bool, 1)
	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		tid, _, _ := pcThreadId.Call()
		pcAskMu.Lock()
		pcAskTid = tid
		stopped := ctx.Err() != nil
		pcAskMu.Unlock()
		if stopped {
			pcAskMu.Lock()
			if pcAskTid == tid {
				pcAskTid = 0
			}
			pcAskMu.Unlock()
			done <- false
			return
		}
		var yes bool
		if pcMsgBoxTimed.Find() == nil {
			r, _, _ := pcMsgBoxTimed.Call(0, uintptr(unsafe.Pointer(t)), uintptr(unsafe.Pointer(title)), flags, 0, uintptr(ms))
			yes = r == idYes
		} else {
			r, err := windows.MessageBox(0, t, title, uint32(flags))
			yes = err == nil && r == idYes
		}
		runtime.KeepAlive(t)
		runtime.KeepAlive(title)
		pcAskMu.Lock()
		if pcAskTid == tid {
			pcAskTid = 0
		}
		pcAskMu.Unlock()
		done <- yes
	}()
	select {
	case yes := <-done:
		return yes
	case <-ctx.Done():
		pcAskMu.Lock()
		tid := pcAskTid
		pcAskMu.Unlock()
		if tid != 0 {
			pcEnumThread.Call(tid, pcAskStop, 0)
		}
		timer := time.NewTimer(pcPairGrace)
		defer timer.Stop()
		select {
		case yes := <-done:
			return yes
		case <-timer.C:
			return false
		}
	}
}

// hideControlsWindow starts the helper with no window of its own.
func hideControlsWindow(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: pcCreateNoWindow}
}

// controlsHelperMain is the hidden mode that reads the controls in a copy of
// this program and prints JSON on stdout. It opens no window, tray or network
// and writes no log.
func controlsHelperMain() int {
	useRealPixels()
	view, err := pcReadControlsHint(nil, os.Getenv(pcTaskbarHintEnv))
	res := pcControlsResult{View: view}
	if errors.Is(err, errPCSlow) {
		res.Slow = true
	} else if err != nil {
		res.Failed = true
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

const pcStartAppsScript = `[Console]::OutputEncoding=[Text.Encoding]::UTF8; Get-StartApps | Select-Object Name,AppID | ConvertTo-Json -Compress`

func pcApps() ([]App, error) {
	dir, err := windows.GetSystemDirectory()
	if err != nil {
		return nil, err
	}
	ps := filepath.Join(dir, "WindowsPowerShell", "v1.0", "powershell.exe")
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, ps, "-NoProfile", "-NonInteractive", "-Command", pcStartAppsScript)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: pcCreateNoWindow}
	out, err := cmd.Output()
	if err != nil {
		return nil, err
	}
	return parseStartApps(out)
}

// parseStartApps reads both shapes ConvertTo-Json uses: a list, or one object
// when this PC has only one app.
func parseStartApps(data []byte) ([]App, error) {
	data = bytes.TrimSpace(bytes.TrimPrefix(data, []byte{0xef, 0xbb, 0xbf}))
	if len(data) == 0 || bytes.Equal(data, []byte("null")) {
		return nil, nil
	}
	type entry struct {
		Name  string
		AppID string
	}
	if data[0] == '{' {
		var e entry
		if err := json.Unmarshal(data, &e); err != nil {
			return nil, err
		}
		if e.Name == "" || e.AppID == "" {
			return nil, nil
		}
		return []App{{Name: e.Name, id: e.AppID}}, nil
	}
	var entries []entry
	if err := json.Unmarshal(data, &entries); err != nil {
		return nil, err
	}
	apps := make([]App, 0, len(entries))
	for _, e := range entries {
		if e.Name == "" || e.AppID == "" {
			continue
		}
		apps = append(apps, App{Name: e.Name, id: e.AppID})
	}
	return apps, nil
}

func openPCApp(app App) error {
	return openWithWindows(`shell:AppsFolder\` + app.id)
}

// Go can hand Windows only a limited number of callbacks and never takes one
// back, so there is one for good, and one search at a time.
var (
	pcFoundMu sync.Mutex
	pcFound   []Window
	pcEach    = syscall.NewCallback(func(hwnd, _ uintptr) uintptr {
		if pcListed(hwnd) {
			if title := pcWindowTitle(hwnd); title != "" {
				pcFound = append(pcFound, Window{Title: title, handle: hwnd})
			}
		}
		return 1
	})
)

func pcWindows() []Window {
	pcFoundMu.Lock()
	defer pcFoundMu.Unlock()
	pcFound = nil
	_ = windows.EnumWindows(pcEach, nil)
	return pcFound
}

// pcListed is true for the windows a person sees in Alt+Tab.
func pcListed(hwnd uintptr) bool {
	if !windows.IsWindowVisible(windows.HWND(hwnd)) {
		return false
	}
	if ex, _, _ := pcGetLongPtr.Call(hwnd, gwlExStyle); ex&wsExToolWindow != 0 {
		return false
	}
	var cloaked uint32
	hr, _, _ := pcDwmCloaked.Call(hwnd, dwmwaCloaked, uintptr(unsafe.Pointer(&cloaked)), unsafe.Sizeof(cloaked))
	return int32(hr) != 0 || cloaked == 0
}

func pcWindowTitle(hwnd uintptr) string {
	n, _, _ := pcTextLength.Call(hwnd)
	if n == 0 || n > 1024 {
		return ""
	}
	buf := make([]uint16, n+1)
	r, _, _ := pcGetText.Call(hwnd, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if r == 0 {
		return ""
	}
	return windows.UTF16ToString(buf[:int(r)])
}

// pcVersion is which Windows this is. Windows 11 still calls itself 10 and only its build number tells.
func pcVersion() int {
	if windows.RtlGetVersion().BuildNumber >= 22000 {
		return 11
	}
	return 10
}

type pcMonitorInfo struct {
	cbSize    uint32
	rcMonitor pcRect
	rcWork    pcRect
	dwFlags   uint32
}

// pcWindowsDetailed is pcWindows with each window's state and whether it is
// the one in front, for the list the Mac sees.
func pcWindowsDetailed() []Window {
	// All sizes in the screen's own pixels, also at a scaling other than 100 %.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	defer pcRealPixels()()
	wins := pcWindows()
	fg, _, _ := pcForeground.Call()
	pid := windows.GetCurrentProcessId()
	for i := range wins {
		h := wins[i].handle
		wins[i].State = pcStateOf(h)
		wins[i].Front = h == fg
		wins[i].own = pcWindowPid(h) == pid
	}
	return wins
}

func pcWorkArea(hwnd uintptr) (pcRect, bool) {
	hmon, _, _ := pcMonitorFrom.Call(hwnd, monitorNearest)
	if hmon == 0 {
		return pcRect{}, false
	}
	var info pcMonitorInfo
	info.cbSize = uint32(unsafe.Sizeof(info))
	r, _, _ := pcGetMonInfo.Call(hmon, uintptr(unsafe.Pointer(&info)))
	if r == 0 {
		return pcRect{}, false
	}
	return info.rcWork, true
}

// pcVisibleRect is the frame a person sees, without the invisible borders
// Windows adds around it.
func pcVisibleRect(hwnd uintptr) (pcRect, bool) {
	var wr, vis pcRect
	if r, _, _ := pcGetWinRect.Call(hwnd, uintptr(unsafe.Pointer(&wr))); r == 0 {
		return pcRect{}, false
	}
	vis = wr
	if hr, _, _ := pcDwmCloaked.Call(hwnd, dwmwaExtFrame, uintptr(unsafe.Pointer(&vis)), unsafe.Sizeof(vis)); int32(hr) != 0 {
		vis = wr
	}
	return vis, true
}

// pcBordersOf is how far GetWindowRect reaches past the visible frame.
func pcBordersOf(hwnd uintptr) pcBorders {
	var wr, vis pcRect
	if r, _, _ := pcGetWinRect.Call(hwnd, uintptr(unsafe.Pointer(&wr))); r == 0 {
		return pcBorders{}
	}
	vis = wr
	if hr, _, _ := pcDwmCloaked.Call(hwnd, dwmwaExtFrame, uintptr(unsafe.Pointer(&vis)), unsafe.Sizeof(vis)); int32(hr) != 0 {
		return pcBorders{}
	}
	clamp := func(v int32) int32 {
		if v < 0 {
			return 0
		}
		return v
	}
	return pcBorders{
		Left:   clamp(vis.left - wr.left),
		Top:    clamp(vis.top - wr.top),
		Right:  clamp(wr.right - vis.right),
		Bottom: clamp(wr.bottom - vis.bottom),
	}
}

// pcStateOf asks Windows what state a window is in now.
func pcStateOf(hwnd uintptr) string {
	if r, _, _ := pcIsIconic.Call(hwnd); r != 0 {
		return "minimized"
	}
	work, ok := pcWorkArea(hwnd)
	if !ok {
		return "normal"
	}
	vis, ok := pcVisibleRect(hwnd)
	if !ok {
		return "normal"
	}
	return pcWindowState(vis, work)
}

func pcWantedState(where string) string {
	switch where {
	case "full":
		return "full"
	case "minimize":
		return "minimized"
	case "left", "right", "top_left", "top_right", "bottom_left", "bottom_right":
		return where
	}
	return "normal"
}

// pcIsBigOrSmall is whether a window is maximised or minimised.
func pcIsBigOrSmall(hwnd uintptr) bool {
	zoomed, _, _ := pcIsZoomed.Call(hwnd)
	iconic, _, _ := pcIsIconic.Call(hwnd)
	return zoomed != 0 || iconic != 0
}

// pcRaiseWindow brings a window to the front as showPCWindow does. A program
// that is not answering is left alone. Windows may refuse; the window is at its
// place then, and the list says which one is in front.
func pcRaiseWindow(hwnd uintptr) {
	if hung, _, _ := pcIsHung.Call(hwnd); hung != 0 {
		return
	}
	pcKeybdEvent.Call(vkMenu, 0, 0, 0)
	pcKeybdEvent.Call(vkMenu, 0, keyeventfKeyUp, 0)
	pcSetForegrnd.Call(hwnd)
}

func placePCWindow(w Window, where string) (string, error) {
	// All sizes in the screen's own pixels, also at a scaling other than 100 %.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	defer pcRealPixels()()
	if w.handle == 0 {
		return "", errors.New("no window")
	}
	hwnd := w.handle
	if pcVendor(w.Title) || pcWindowPid(hwnd) == windows.GetCurrentProcessId() {
		return "", errPCProtected
	}
	style, _, _ := pcGetLongPtr.Call(hwnd, gwlStyle)
	if where != "minimize" && where != "normal" && uint32(style)&wsThickFrame == 0 {
		return "", errPCResize
	}
	if where == "full" && uint32(style)&wsMaximizeBox == 0 {
		return "", errPCMaximize
	}
	switch where {
	case "left", "right", "top_left", "top_right", "bottom_left", "bottom_right":
		if pcIsBigOrSmall(hwnd) {
			pcShowAsync.Call(hwnd, swRestore)
			// The window does this in its own time, and until then its borders are those of a full window.
			for end := time.Now().Add(400 * time.Millisecond); pcIsBigOrSmall(hwnd) && time.Now().Before(end); {
				time.Sleep(15 * time.Millisecond)
			}
			time.Sleep(30 * time.Millisecond)
		}
		work, ok := pcWorkArea(hwnd)
		if !ok {
			return "", errors.New("no work area")
		}
		rect, ok := pcPlaceRect(work, where, pcBordersOf(hwnd))
		if !ok {
			return "", errors.New("unknown place")
		}
		flags := uintptr(swpNoZOrder | swpNoActivate | swpAsyncWindowPos)
		r, _, _ := pcSetWindowPos.Call(hwnd, 0, uintptr(rect.left), uintptr(rect.top),
			uintptr(rect.right-rect.left), uintptr(rect.bottom-rect.top), flags)
		if r == 0 {
			return "", errors.New("Windows did not move the window")
		}
		pcRaiseWindow(hwnd)
	case "full":
		pcShowAsync.Call(hwnd, swMaximize)
		pcRaiseWindow(hwnd)
	case "normal":
		pcShowAsync.Call(hwnd, swRestore)
		pcRaiseWindow(hwnd)
	case "minimize":
		pcShowAsync.Call(hwnd, swMinimize)
	default:
		return "", errors.New("unknown place")
	}
	want := pcWantedState(where)
	deadline := time.Now().Add(500 * time.Millisecond)
	state := pcStateOf(hwnd)
	for state != want && time.Now().Before(deadline) {
		left := time.Until(deadline)
		if left > 25*time.Millisecond {
			left = 25 * time.Millisecond
		}
		time.Sleep(left)
		state = pcStateOf(hwnd)
	}
	return state, nil
}

func showPCWindow(w Window) error {
	if w.handle == 0 {
		return errors.New("no window")
	}
	if hung, _, _ := pcIsHung.Call(w.handle); hung != 0 {
		return errPCSlow // ShowWindow would wait for it, perhaps for ever
	}
	if r, _, _ := pcIsIconic.Call(w.handle); r != 0 {
		pcShowWindow.Call(w.handle, swRestore)
	}
	// What Windows answers is not reliable: look which window is in front.
	front := func() bool {
		pcSetForegrnd.Call(w.handle)
		for i := 0; i < 6; i++ {
			if fg, _, _ := pcForeground.Call(); fg == w.handle {
				return true
			}
			time.Sleep(25 * time.Millisecond)
		}
		return false
	}
	if front() {
		return nil
	}
	// Windows lets a background program take the foreground only after a key.
	pcKeybdEvent.Call(vkMenu, 0, 0, 0)
	pcKeybdEvent.Call(vkMenu, 0, keyeventfKeyUp, 0)
	if front() {
		return nil
	}
	// Last way: share the input of the window in front for a moment.
	fg, _, _ := pcForeground.Call()
	if fg != 0 {
		if hung, _, _ := pcIsHung.Call(fg); hung != 0 {
			return errors.New("Windows did not bring the window to the front")
		}
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		other, _, _ := pcWinPid.Call(fg, 0)
		own := uintptr(windows.GetCurrentThreadId())
		if other != 0 && other != own {
			if ok, _, _ := pcAttachInput.Call(own, other, 1); ok != 0 {
				defer pcAttachInput.Call(own, other, 0)
			}
		}
	}
	pcBringToTop.Call(w.handle)
	if front() {
		return nil
	}
	return errors.New("Windows did not bring the window to the front")
}

func pcFolder(name string) (string, error) {
	var id *windows.KNOWNFOLDERID
	switch name {
	case "Desktop":
		id = windows.FOLDERID_Desktop
	case "Documents":
		id = windows.FOLDERID_Documents
	case "Downloads":
		id = windows.FOLDERID_Downloads
	case "Pictures":
		id = windows.FOLDERID_Pictures
	case "Music":
		id = windows.FOLDERID_Music
	case "Videos":
		id = windows.FOLDERID_Videos
	default:
		return "", errors.New("unknown folder")
	}
	return windows.KnownFolderPath(id, 0)
}

func pcOpen(target string) error {
	return openWithWindows(target)
}

// comObject is a Windows object: a pointer to its table of functions.
type comObject struct{ vtbl *[32]uintptr }

// call keeps what the arguments point to in place until Windows is done with it.
//
//go:uintptrescapes
func (o *comObject) call(slot int, args ...uintptr) uintptr {
	return windowsCall(o.vtbl[slot], append([]uintptr{uintptr(unsafe.Pointer(o))}, args...)...)
}

func (o *comObject) release() { o.call(2) }

func pcWithEndpoint(f func(*comObject) error) error {
	return onShellThread(func() error {
		var enum *comObject
		hr, _, _ := pcCoCreate.Call(
			uintptr(unsafe.Pointer(&pcClsidMMDeviceEnumerator)),
			0,
			uintptr(clsctxAll),
			uintptr(unsafe.Pointer(&pcIidIMMDeviceEnumerator)),
			uintptr(unsafe.Pointer(&enum)),
		)
		if int32(hr) < 0 || enum == nil {
			return fmt.Errorf("audio enumerator: %w", windows.Errno(hr))
		}
		defer enum.release()
		var device *comObject
		hr = enum.call(4, eRender, eConsole, uintptr(unsafe.Pointer(&device)))
		if int32(hr) < 0 || device == nil {
			return fmt.Errorf("audio device: %w", windows.Errno(hr))
		}
		defer device.release()
		var volume *comObject
		hr = device.call(3,
			uintptr(unsafe.Pointer(&pcIidIAudioEndpointVolume)),
			uintptr(clsctxAll),
			0,
			uintptr(unsafe.Pointer(&volume)),
		)
		if int32(hr) < 0 || volume == nil {
			return fmt.Errorf("audio volume: %w", windows.Errno(hr))
		}
		defer volume.release()
		return f(volume)
	})
}

func pcVolume() (int, bool, error) {
	level, muted := 0, false
	err := pcWithEndpoint(func(v *comObject) error {
		var scalar float32
		if hr := v.call(9, uintptr(unsafe.Pointer(&scalar))); int32(hr) < 0 {
			return fmt.Errorf("volume: %w", windows.Errno(hr))
		}
		var m int32
		if hr := v.call(15, uintptr(unsafe.Pointer(&m))); int32(hr) < 0 {
			return fmt.Errorf("mute: %w", windows.Errno(hr))
		}
		level = int(math.Round(float64(scalar) * 100))
		if level < 0 {
			level = 0
		}
		if level > 100 {
			level = 100
		}
		muted = m != 0
		return nil
	})
	return level, muted, err
}

func pcSetVolume(percent int) error {
	if percent < 0 {
		percent = 0
	}
	if percent > 100 {
		percent = 100
	}
	return pcWithEndpoint(func(v *comObject) error {
		bits := math.Float32bits(float32(percent) / 100)
		if hr := v.call(7, uintptr(bits), 0); int32(hr) < 0 {
			return fmt.Errorf("set volume: %w", windows.Errno(hr))
		}
		return nil
	})
}

func pcMute(on bool) error {
	value := uintptr(0)
	if on {
		value = 1
	}
	return pcWithEndpoint(func(v *comObject) error {
		if hr := v.call(14, value, 0); int32(hr) < 0 {
			return fmt.Errorf("mute: %w", windows.Errno(hr))
		}
		return nil
	})
}

func pcDark(on bool) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER,
		`Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`,
		registry.CREATE_SUB_KEY|registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	var light uint32 = 1
	if on {
		light = 0
	}
	if err := k.SetDWordValue("AppsUseLightTheme", light); err != nil {
		return err
	}
	if err := k.SetDWordValue("SystemUsesLightTheme", light); err != nil {
		return err
	}
	target, err := windows.UTF16PtrFromString("ImmersiveColorSet")
	if err != nil {
		return err
	}
	var out uintptr
	// Tell open windows that changed; a hung window must not hold this up.
	pcSendTimeout.Call(
		uintptr(0xffff), // HWND_BROADCAST
		uintptr(0x001a), // WM_SETTINGCHANGE
		0,
		uintptr(unsafe.Pointer(target)),
		uintptr(0x0002), // SMTO_ABORTIFHUNG
		1000,
		uintptr(unsafe.Pointer(&out)),
	)
	return nil
}

// --- UI Automation for GET /pc/controls ---

const (
	smCXScreen = 0
	smCYScreen = 1

	gwlStyle = uintptr(0xfffffff0) // -16
	gwOwner  = 4
	wsPopup  = uint32(0x80000000)

	pcDpiAwarenessV2 = ^uintptr(3) // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
)

var (
	pcForeground   = pcUser32.NewProc("GetForegroundWindow")
	pcMetrics      = pcUser32.NewProc("GetSystemMetrics")
	pcDpiCtx       = pcUser32.NewProc("SetThreadDpiAwarenessContext")
	pcDpiProcess   = pcUser32.NewProc("SetProcessDpiAwarenessContext")
	pcGetWindow    = pcUser32.NewProc("GetWindow")
	pcWinPid       = pcUser32.NewProc("GetWindowThreadProcessId")
	pcInputDesktop = pcUser32.NewProc("OpenInputDesktop")
	pcCloseDesktop = pcUser32.NewProc("CloseDesktop")
	pcFindWindow   = pcUser32.NewProc("FindWindowW")
	pcFindWindowEx = pcUser32.NewProc("FindWindowExW")
	pcAttachInput  = pcUser32.NewProc("AttachThreadInput")
	pcBringToTop   = pcUser32.NewProc("BringWindowToTop")
	pcGetClassName = pcUser32.NewProc("GetClassNameW")
	pcIsHung       = pcUser32.NewProc("IsHungAppWindow")
	pcMTAUsage     = pcOle32.NewProc("CoIncrementMTAUsage")
	pcOleAuto      = windows.NewLazySystemDLL("oleaut32.dll")
	pcVarClear     = pcOleAuto.NewProc("VariantClear")
	pcSysFreeStr   = pcOleAuto.NewProc("SysFreeString")
)

// uiaWindows calls the real objects.
type uiaWindows struct{}

func (uiaWindows) call(object unsafe.Pointer, slot int, args ...uiaArg) uint32 {
	table := *(*unsafe.Pointer)(object)
	fn := *(*uintptr)(unsafe.Add(table, slot*int(unsafe.Sizeof(uintptr(0)))))
	list := make([]uintptr, 1, 8)
	list[0] = uintptr(object)
	for _, a := range args {
		if a.p != nil {
			list = append(list, uintptr(a.p))
		} else {
			list = append(list, a.n)
		}
	}
	// What the addresses point to went through an interface, so it is on the
	// heap, where nothing moves; args keeps it alive until Windows is done.
	r := windowsCall(fn, list...)
	runtime.KeepAlive(args)
	return uint32(r)
}

func (uiaWindows) freeText(p *uint16) { pcSysFreeStr.Call(uintptr(unsafe.Pointer(p))) }
func (uiaWindows) clear(v *pcVariant) { pcVarClear.Call(uintptr(unsafe.Pointer(v))) }

var pcKeepCOM sync.Once

// onAutomationThread runs f the way Microsoft asks of a UI Automation client:
// on a thread without windows, in the multithreaded apartment.
func onAutomationThread(f func() error) error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	// Without this, Windows would take UI Automation out of memory after every
	// read, while threads of its own may still be running in it.
	pcKeepCOM.Do(func() {
		if pcMTAUsage.Find() == nil {
			cookie := new(uintptr)
			pcMTAUsage.Call(uintptr(unsafe.Pointer(cookie)))
		}
	})
	err := windows.CoInitializeEx(0, windows.COINIT_MULTITHREADED)
	if err != nil && !errors.Is(err, windows.Errno(1)) { // 1, S_FALSE: this thread was ready already
		var code windows.Errno
		errors.As(err, &code)
		return &uiaError{"COM", uint32(code)}
	}
	defer windows.CoUninitialize()
	return f()
}

// newAutomation makes the UI Automation object, the one that knows time limits
// if Windows has it (8 and later).
func newAutomation() (uia unsafe.Pointer, version2 bool, err error) {
	create := func(class, iid *pcGUID) (unsafe.Pointer, uint32) {
		out := new(unsafe.Pointer)
		hr, _, _ := pcCoCreate.Call(uintptr(unsafe.Pointer(class)), 0, clsctxInproc,
			uintptr(unsafe.Pointer(iid)), uintptr(unsafe.Pointer(out)))
		if failed(uint32(hr)) {
			return nil, uint32(hr)
		}
		return *out, uint32(hr)
	}
	if uia, _ = create(&uiaClsid8, &uiaIid2); uia != nil {
		return uia, true, nil
	}
	uia, hr := create(&uiaClsid, &uiaIid)
	if uia == nil {
		return nil, false, &uiaError{"UI Automation", hr}
	}
	return uia, false, nil
}

// useRealPixels tells Windows, before the first window is made, that this
// program counts in the screen's own pixels. UI Automation works on threads of
// its own too, which only follow the setting of the whole program: without it
// every place would be off at a scaling other than 100 %.
func useRealPixels() {
	if pcDpiProcess.Find() == nil {
		pcDpiProcess.Call(pcDpiAwarenessV2)
	}
}

// pcRealPixels does the same for this thread, and returns how to undo it.
func pcRealPixels() func() {
	if pcDpiCtx.Find() != nil {
		return func() {}
	}
	before, _, _ := pcDpiCtx.Call(pcDpiAwarenessV2)
	return func() {
		if before != 0 {
			pcDpiCtx.Call(before)
		}
	}
}

// pcLocked is true while Windows shows its sign-in page or asks for
// administrator permission: both are on a desktop of their own that no normal
// program may look at.
func pcLocked() bool {
	const readObjects = 0x0001
	desk, _, _ := pcInputDesktop.Call(0, 0, readObjects)
	if desk == 0 {
		return true
	}
	pcCloseDesktop.Call(desk)
	return false
}

// pcAbove is true when the program of this window has administrator rights and
// this one has not: Windows then hides its controls from us.
func pcAbove(hwnd uintptr) bool {
	if windows.GetCurrentProcessToken().IsElevated() {
		return false
	}
	process, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pcWindowPid(hwnd))
	if err != nil {
		return errors.Is(err, windows.ERROR_ACCESS_DENIED)
	}
	defer windows.CloseHandle(process)
	var token windows.Token
	if err := windows.OpenProcessToken(process, windows.TOKEN_QUERY, &token); err != nil {
		return errors.Is(err, windows.ERROR_ACCESS_DENIED)
	}
	defer token.Close()
	return token.IsElevated()
}

// pcIsLockScreen knows the picture that covers a locked PC before the sign-in
// page: it is a normal window of a program of its own.
func pcIsLockScreen(hwnd uintptr) bool {
	process, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pcWindowPid(hwnd))
	if err != nil {
		return false
	}
	defer windows.CloseHandle(process)
	buf := make([]uint16, windows.MAX_LONG_PATH)
	n := uint32(len(buf))
	if windows.QueryFullProcessImageName(process, 0, &buf[0], &n) != nil {
		return false
	}
	return strings.EqualFold(filepath.Base(windows.UTF16ToString(buf[:n])), "LockApp.exe")
}

func pcControls() (ControlView, error) { return pcReadControls(nil) }

// pcReadControls reads the controls of the foreground window, and of an open
// menu or popup that is a separate top-level window of the same program. step
// hears how far it got, for the check; it is never told a name.
func pcReadControls(step func(stage, detail string)) (ControlView, error) {
	return pcReadControlsHint(step, "")
}

func pcReadControlsHint(step func(stage, detail string), cachedTaskbarKey string) (ControlView, error) {
	var view ControlView
	say := func(stage, format string, a ...any) {
		if step != nil {
			step(stage, fmt.Sprintf(format, a...))
		}
	}
	until := time.Now().Add(pcControlsRead)
	err := onAutomationThread(func() error {
		say("COM", "started")
		defer pcRealPixels()()
		w, _, _ := pcMetrics.Call(smCXScreen)
		h, _, _ := pcMetrics.Call(smCYScreen)
		if int32(w) <= 0 || int32(h) <= 0 {
			return errors.New("no main screen")
		}
		view.Width, view.Height = int(int32(w)), int(int32(h))
		say("main screen", "%d x %d pixels", view.Width, view.Height)

		if pcLocked() {
			view.Why = pcWhyLocked
			return nil
		}
		fg, _, _ := pcForeground.Call()
		if fg == 0 {
			view.Why = pcWhyNothing
			return nil
		}
		if pcWindowPid(fg) == windows.GetCurrentProcessId() {
			view.Why = pcWhyNothing // our own question or menu: nobody else presses in it
			return nil
		}
		if pcIsLockScreen(fg) {
			view.Why = pcWhyLocked
			return nil
		}
		view.Window = pcWindowTitle(fg)
		if pcVendor(view.Window) {
			say("front window", "one that is never read")
			return nil // the pure part blanks this too; do not touch its controls
		}
		if hung, _, _ := pcIsHung.Call(fg); hung != 0 {
			return errPCSlow
		}
		popups := pcPopups(fg)
		say("front window", "found, and %d menus or popups", len(popups))
		uia, version2, err := newAutomation()
		if err != nil {
			return err
		}
		say("UI Automation", "started, knows time limits: %v", version2)
		reader := &uiaReader{sys: uiaWindows{}, until: until, step: step}
		defer reader.release(uia)
		// An open menu comes first: a full page behind it can use up the time.
		var order, rest []uintptr
		for _, hwnd := range popups {
			if pcClassName(hwnd) == "#32768" {
				order = append(order, hwnd)
			} else {
				rest = append(rest, hwnd)
			}
		}
		order = append(append(order, fg), rest...)
		view.Items, view.Partial, err = reader.read(uia, version2, order)
		// Windows does not always say no: it may show an empty window, or only
		// the buttons of its frame.
		if pcAbove(fg) {
			view.Why, err = pcWhyAdmin, nil
		}
		if now, _, _ := pcForeground.Call(); err == nil && now != fg {
			return errPCMoved
		}
		if err != nil {
			return err
		}
		// The taskbar comes after the front window and never changes its answer.
		if !pcIsTaskbarClass(pcClassName(fg)) && !pcFullscreenGame(fg, view.Width, view.Height) {
			pcFillTaskbar(&view, uia, version2, reader.sys, until, cachedTaskbarKey, step)
		}
		return nil
	})
	return view, err
}

// pcFillTaskbar reads the taskbar and its overflow on the same automation
// thread. Time, errors and a missing answer all only leave it empty.
func pcFillTaskbar(view *ControlView, uia unsafe.Pointer, version2 bool, sys uiaSystem,
	until time.Time, cachedKey string, step func(stage, detail string)) {
	wins := pcTaskbarWindows(view.Width, view.Height)
	if len(wins) == 0 {
		return
	}
	key := pcTaskbarKeyOf(wins)
	view.TaskbarKey = key
	if cachedKey != "" && cachedKey == key {
		view.TaskbarCached = true
		return
	}
	left := time.Until(until)
	if left > pcTaskbarRead {
		left = pcTaskbarRead
	}
	if left <= 0 {
		return
	}
	ms := int(left / time.Millisecond)
	if ms < 1 {
		ms = 1
	}
	handles := make([]uintptr, len(wins))
	for i, w := range wins {
		handles[i] = w.hwnd
	}
	reader := &uiaReader{
		sys: sys, until: time.Now().Add(left), wanted: pcTaskbarKinds,
		connMs: ms, transMs: ms, step: step,
	}
	items, cut, err := reader.read(uia, version2, handles)
	if err != nil || (cut && len(items) == 0) {
		return
	}
	view.Taskbar = items
	view.TaskbarDone = !cut
}

type pcTaskbarWindow struct {
	hwnd uintptr
	rect pcRect
}

var (
	pcTrayMu      sync.Mutex
	pcTrayHandles []uintptr
	pcTrayEach    = syscall.NewCallback(func(hwnd, _ uintptr) uintptr {
		if strings.EqualFold(pcClassName(hwnd), "Shell_SecondaryTrayWnd") {
			pcTrayHandles = append(pcTrayHandles, hwnd)
		}
		return 1
	})
)

func pcClassName(hwnd uintptr) string {
	var buf [256]uint16
	n, _, _ := pcGetClassName.Call(hwnd, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 {
		return ""
	}
	if int(n) > len(buf) {
		n = uintptr(len(buf))
	}
	return windows.UTF16ToString(buf[:int(n)])
}

func pcFindWindowClass(class string) uintptr {
	p, err := windows.UTF16PtrFromString(class)
	if err != nil {
		return 0
	}
	r, _, _ := pcFindWindow.Call(uintptr(unsafe.Pointer(p)), 0)
	runtime.KeepAlive(p)
	return r
}

// pcTaskbarWindows finds the taskbar on the main screen and an open tray
// overflow window, only when they are visible.
func pcTaskbarWindows(w, h int) []pcTaskbarWindow {
	var wins []pcTaskbarWindow
	add := func(hwnd uintptr) {
		if hwnd == 0 || !windows.IsWindowVisible(windows.HWND(hwnd)) {
			return
		}
		var cloaked uint32
		if hr, _, _ := pcDwmCloaked.Call(hwnd, dwmwaCloaked, uintptr(unsafe.Pointer(&cloaked)), unsafe.Sizeof(cloaked)); int32(hr) == 0 && cloaked != 0 {
			return
		}
		var r pcRect
		if ok, _, _ := pcGetWinRect.Call(hwnd, uintptr(unsafe.Pointer(&r))); ok == 0 {
			return
		}
		if r.right <= r.left || r.bottom <= r.top {
			return
		}
		if r.right <= 0 || r.left >= int32(w) || r.bottom <= 0 || r.top >= int32(h) {
			return
		}
		wins = append(wins, pcTaskbarWindow{hwnd: hwnd, rect: r})
	}
	add(pcFindWindowClass("Shell_TrayWnd"))
	pcTrayMu.Lock()
	pcTrayHandles = nil
	_ = windows.EnumWindows(pcTrayEach, nil)
	secondaries := append([]uintptr(nil), pcTrayHandles...)
	pcTrayMu.Unlock()
	sort.Slice(secondaries, func(i, j int) bool { return secondaries[i] < secondaries[j] })
	for _, hwnd := range secondaries {
		if hwnd != pcFindWindowClass("Shell_TrayWnd") { // never twice
			add(hwnd)
		}
	}
	overflow := "NotifyIconOverflowWindow"
	if pcVersion() >= 11 {
		overflow = "TopLevelWindowForOverflowXamlIsland"
	}
	add(pcFindWindowClass(overflow))
	return wins
}

func pcTaskbarKeyOf(wins []pcTaskbarWindow) string {
	var b strings.Builder
	for i, w := range wins {
		if i > 0 {
			b.WriteByte(';')
		}
		fmt.Fprintf(&b, "%d:%d,%d,%d,%d", w.hwnd, w.rect.left, w.rect.top, w.rect.right, w.rect.bottom)
	}
	return b.String()
}

// pcFullscreenGame is true when a game covers the whole main screen, so the
// taskbar is not worth looking at. The desktop and Explorer do not count.
func pcFullscreenGame(fg uintptr, w, h int) bool {
	if fg == 0 || w <= 0 || h <= 0 {
		return false
	}
	if pcIsDesktopClass(pcClassName(fg)) {
		return false
	}
	if pcProcessProgram(pcWindowPid(fg)) == "explorer" {
		return false
	}
	r, ok := pcVisibleRect(fg)
	if !ok {
		return false
	}
	return pcFullscreenCovers(r, w, h)
}

var (
	pcPopMu    sync.Mutex
	pcPopFg    uintptr
	pcPopPid   uint32
	pcPopShell bool
	pcPopCands []pcWindowFacts
	pcPopEach  = syscall.NewCallback(func(hwnd, _ uintptr) uintptr {
		if hwnd != 0 && hwnd != pcPopFg {
			pcPopCands = append(pcPopCands, pcPopFacts(hwnd))
		}
		return 1
	})
)

// pcPopFacts is called with pcPopMu held.
func pcPopFacts(hwnd uintptr) pcWindowFacts {
	f := pcWindowFacts{handle: hwnd, visible: windows.IsWindowVisible(windows.HWND(hwnd))}
	if !f.visible {
		return f
	}
	var cloaked uint32
	if hr, _, _ := pcDwmCloaked.Call(hwnd, dwmwaCloaked, uintptr(unsafe.Pointer(&cloaked)), unsafe.Sizeof(cloaked)); int32(hr) == 0 && cloaked != 0 {
		f.cloaked = true
		return f
	}
	if f.pid = pcWindowPid(hwnd); f.pid == 0 {
		return f
	}
	style, _, _ := pcGetLongPtr.Call(hwnd, gwlStyle)
	f.popup = uint32(style)&wsPopup != 0
	if f.pid == pcPopPid {
		f.owned = pcOwnedBy(hwnd, pcPopFg)
	}
	f.menu = pcClassName(hwnd) == "#32768"
	if pcPopShell || f.menu {
		var r pcRect
		if ok, _, _ := pcGetWinRect.Call(hwnd, uintptr(unsafe.Pointer(&r))); ok != 0 {
			f.rect = r
		}
	}
	return f
}

// pcAddCoreWindows adds the windows EnumWindows leaves out: since Windows 8 it
// lists desktop programs only, so the Start menu is never among them.
// Called with pcPopMu held.
func pcAddCoreWindows() {
	class, err := windows.UTF16PtrFromString("Windows.UI.Core.CoreWindow")
	if err != nil {
		return
	}
	known := map[uintptr]bool{pcPopFg: true}
	for _, c := range pcPopCands {
		known[c.handle] = true
	}
	prev := uintptr(0)
	for i := 0; i < 100; i++ {
		prev, _, _ = pcFindWindowEx.Call(0, prev, uintptr(unsafe.Pointer(class)), 0)
		if prev == 0 {
			break
		}
		if !known[prev] {
			known[prev] = true
			pcPopCands = append(pcPopCands, pcPopFacts(prev))
		}
	}
	runtime.KeepAlive(class)
}

func pcWindowPid(hwnd uintptr) uint32 {
	var pid uint32
	pcWinPid.Call(hwnd, uintptr(unsafe.Pointer(&pid)))
	return pid
}

// pcProcessFileName is the process's exe name, like "SearchHost.exe".
func pcProcessFileName(pid uint32) string {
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
	return filepath.Base(windows.UTF16ToString(buf[:n]))
}

func pcOwnedBy(hwnd, root uintptr) bool {
	owner, _, _ := pcGetWindow.Call(hwnd, gwOwner)
	for i := 0; i < 8 && owner != 0; i++ {
		if owner == root {
			return true
		}
		owner, _, _ = pcGetWindow.Call(owner, gwOwner)
	}
	return false
}

func pcPopups(fg uintptr) []uintptr {
	if fg == 0 {
		return nil
	}
	pid := pcWindowPid(fg)
	if pid == 0 {
		return nil
	}
	program := pcProcessFileName(pid)
	shell := pcIsShellSurface(program)
	w, _, _ := pcMetrics.Call(smCXScreen)
	h, _, _ := pcMetrics.Call(smCYScreen)
	screenW, screenH := int(int32(w)), int(int32(h))
	pcPopMu.Lock()
	defer pcPopMu.Unlock()
	pcPopFg, pcPopPid, pcPopShell = fg, pid, shell
	pcPopCands = nil
	_ = windows.EnumWindows(pcPopEach, nil)
	if shell {
		pcAddCoreWindows()
	}
	cands := pcPopCands
	programs := map[uint32]string{}
	for i := range cands {
		c := &cands[i]
		if !c.visible || c.cloaked || c.pid == 0 || !shell && !c.menu {
			continue
		}
		name, ok := programs[c.pid]
		if !ok {
			name = pcProcessFileName(c.pid)
			programs[c.pid] = name
		}
		c.program = name
	}
	out := pcChoosePopups(fg, pid, program, cands, screenW, screenH)
	pcPopCands = nil
	return out
}
