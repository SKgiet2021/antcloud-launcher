package main

import "strings"

// Windows shell surfaces that draw windows of their own: the search box and
// Start menu on Windows 10, the search host and Start on Windows 11, and the
// action center, calendar and volume flyouts.
var pcShellSurfaceNames = []string{
	"SearchApp.exe",
	"SearchHost.exe",
	"SearchUI.exe",
	"StartMenuExperienceHost.exe",
	"ShellExperienceHost.exe",
}

// pcWindowFacts is what Windows knows about one top-level window, without
// deciding whether it belongs to the window in front.
type pcWindowFacts struct {
	handle  uintptr
	pid     uint32
	program string
	visible bool
	cloaked bool
	popup   bool
	owned   bool
	menu    bool // an open menu: Windows gives every one the class #32768
	rect    pcRect
}

// pcProgramBase is the process file name, without any folder around it.
func pcProgramBase(program string) string {
	program = strings.TrimSpace(program)
	if i := strings.LastIndexAny(program, `\/`); i >= 0 {
		program = program[i+1:]
	}
	return program
}

// pcIsShellSurface is true for the Windows shell processes whose windows
// belong together: Start and search are separate processes.
func pcIsShellSurface(program string) bool {
	name := pcProgramBase(program)
	if name == "" {
		return false
	}
	for _, want := range pcShellSurfaceNames {
		if strings.EqualFold(name, want) {
			return true
		}
	}
	return false
}

// pcOnMainScreen is true for a window with a real size that reaches the main
// screen, whose top left corner is 0, 0.
func pcOnMainScreen(r pcRect, w, h int) bool {
	if w <= 0 || h <= 0 || r.right <= r.left || r.bottom <= r.top {
		return false
	}
	return r.right > 0 && r.left < int32(w) && r.bottom > 0 && r.top < int32(h)
}

// pcChoosePopups decides which windows other than the one in front belong with
// it. A program's own popup menus come first. When the window in front is a
// Windows shell surface, other visible shell windows on the main screen come
// too: the Start menu is not a popup of the search window. An open menu always
// belongs to the picture, whoever opened it: the menu of a tray icon is often
// not owned by the window in front. Antcloud's own menus are never read.
func pcChoosePopups(fgHandle uintptr, fgPID uint32, fgProgram string, all []pcWindowFacts, screenW, screenH int) []uintptr {
	shell := pcIsShellSurface(fgProgram)
	var out []uintptr
	for _, w := range all {
		if w.handle == 0 || w.handle == fgHandle || !w.visible || w.cloaked {
			continue
		}
		own := fgPID != 0 && w.pid == fgPID && w.owned && w.popup
		other := shell && pcIsShellSurface(w.program) && pcOnMainScreen(w.rect, screenW, screenH)
		menu := w.menu && !pcVendor(pcProgramBase(w.program)) && pcOnMainScreen(w.rect, screenW, screenH)
		if own || other || menu {
			out = append(out, w.handle)
		}
	}
	return out
}
