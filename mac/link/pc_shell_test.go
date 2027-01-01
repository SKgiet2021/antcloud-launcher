package main

import (
	"reflect"
	"testing"
)

func TestPCIsShellSurface(t *testing.T) {
	shell := []string{
		"SearchApp.exe", "SearchHost.exe", "SearchUI.exe",
		"StartMenuExperienceHost.exe", "ShellExperienceHost.exe",
		"searchhost.exe", "SEARCHAPP.EXE", "startmenuexperiencehost.EXE",
		`C:\Windows\SystemApps\Microsoft.Windows.Search_cw5n1h2txyewy\SearchHost.exe`,
		`C:/Windows/SystemApps/Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy/StartMenuExperienceHost.exe`,
		"  ShellExperienceHost.exe  ",
	}
	for _, name := range shell {
		if !pcIsShellSurface(name) {
			t.Errorf("%q was not taken for a shell surface", name)
		}
	}
	other := []string{
		"", "explorer.exe", "SearchApp", "SearchHost", "NotSearchApp.exe",
		"SearchHost.exe.bak", "ShellExperienceHost.exe.old", "SearchAppOther.exe",
		"chrome.exe", `C:\Windows\explorer.exe`,
	}
	for _, name := range other {
		if pcIsShellSurface(name) {
			t.Errorf("%q was taken for a shell surface", name)
		}
	}
}

func TestPCChoosePopupsForOrdinaryProgram(t *testing.T) {
	fg, pid := uintptr(1), uint32(100)
	all := []pcWindowFacts{
		{handle: 1, pid: pid, program: "notepad.exe", visible: true, popup: true, owned: true},
		{handle: 2, pid: pid, program: "notepad.exe", visible: true, popup: true, owned: true, rect: pcRect{left: 10, top: 10, right: 100, bottom: 100}},
		{handle: 3, pid: pid, program: "notepad.exe", visible: true, popup: true, owned: false, rect: pcRect{left: 10, top: 10, right: 100, bottom: 100}},
		{handle: 4, pid: pid, program: "notepad.exe", visible: true, popup: false, owned: true, rect: pcRect{left: 10, top: 10, right: 100, bottom: 100}},
		{handle: 5, pid: pid, program: "notepad.exe", visible: true, popup: true, owned: true, cloaked: true},
		{handle: 6, pid: pid, program: "notepad.exe", visible: false, popup: true, owned: true},
		// Shell windows are not part of an ordinary program's popups.
		{handle: 7, pid: 200, program: "StartMenuExperienceHost.exe", visible: true, rect: pcRect{left: 10, top: 10, right: 300, bottom: 400}},
		{handle: 8, pid: 201, program: "SearchHost.exe", visible: true, popup: true, owned: true, rect: pcRect{left: 10, top: 10, right: 300, bottom: 400}},
	}
	got := pcChoosePopups(fg, pid, "notepad.exe", all, 1000, 500)
	if want := []uintptr{2}; !reflect.DeepEqual(got, want) {
		t.Fatalf("ordinary popups %v, want %v", got, want)
	}
}

func TestPCChoosePopupsForShellSurfaces(t *testing.T) {
	fg, pid := uintptr(10), uint32(300)
	all := []pcWindowFacts{
		// The search window itself, and an ordinary popup of its own.
		{handle: 10, pid: pid, program: "SearchHost.exe", visible: true, rect: pcRect{left: 100, top: 100, right: 500, bottom: 300}},
		{handle: 11, pid: pid, program: "SearchHost.exe", visible: true, popup: true, owned: true, rect: pcRect{left: 100, top: 100, right: 200, bottom: 200}},
		// The Start menu is a window of another shell process.
		{handle: 12, pid: 301, program: "StartMenuExperienceHost.exe", visible: true, rect: pcRect{left: 0, top: 0, right: 400, bottom: 450}},
		// Action center and volume flyout of other shell processes.
		{handle: 13, pid: 302, program: "ShellExperienceHost.exe", visible: true, rect: pcRect{left: 600, top: 0, right: 1000, bottom: 500}},
		{handle: 14, pid: 303, program: "ShellExperienceHost.exe", visible: true, rect: pcRect{left: 400, top: 400, right: 500, bottom: 500}},
		// Another window of the same search process.
		{handle: 15, pid: pid, program: "SearchHost.exe", visible: true, rect: pcRect{left: 10, top: 10, right: 100, bottom: 100}},
		// Cloaked: closed shell surfaces stay visible but cloaked.
		{handle: 16, pid: 301, program: "StartMenuExperienceHost.exe", visible: true, cloaked: true, rect: pcRect{left: 0, top: 0, right: 400, bottom: 450}},
		{handle: 17, pid: 302, program: "ShellExperienceHost.exe", visible: true, cloaked: true, rect: pcRect{left: 0, top: 0, right: 400, bottom: 450}},
		// Not visible.
		{handle: 18, pid: 301, program: "StartMenuExperienceHost.exe", visible: false, rect: pcRect{left: 0, top: 0, right: 400, bottom: 450}},
		// No real size.
		{handle: 19, pid: 301, program: "StartMenuExperienceHost.exe", visible: true, rect: pcRect{left: 10, top: 10, right: 10, bottom: 200}},
		{handle: 20, pid: 301, program: "StartMenuExperienceHost.exe", visible: true, rect: pcRect{left: 10, top: 10, right: 200, bottom: 10}},
		{handle: 21, pid: 301, program: "StartMenuExperienceHost.exe", visible: true, rect: pcRect{left: 10, top: 10, right: 5, bottom: 5}},
		// Whole windows off the main screen.
		{handle: 22, pid: 302, program: "ShellExperienceHost.exe", visible: true, rect: pcRect{left: -200, top: 0, right: 0, bottom: 300}},
		{handle: 23, pid: 302, program: "ShellExperienceHost.exe", visible: true, rect: pcRect{left: 1000, top: 0, right: 1200, bottom: 300}},
		{handle: 24, pid: 302, program: "ShellExperienceHost.exe", visible: true, rect: pcRect{left: 0, top: 500, right: 300, bottom: 700}},
		// A window of another program is never taken, even when it is big.
		{handle: 25, pid: 400, program: "notepad.exe", visible: true, popup: true, owned: false, rect: pcRect{left: 0, top: 0, right: 1000, bottom: 500}},
		// Partly on the main screen counts as on it.
		{handle: 26, pid: 304, program: "SearchApp.exe", visible: true, rect: pcRect{left: -50, top: -20, right: 100, bottom: 100}},
		// Lower and upper case file name and a path count.
		{handle: 27, pid: 305, program: `C:\Windows\SystemApps\SearchUI.exe`, visible: true, rect: pcRect{left: 0, top: 0, right: 100, bottom: 100}},
	}
	got := pcChoosePopups(fg, pid, "SearchHost.exe", all, 1000, 500)
	want := []uintptr{11, 12, 13, 14, 15, 26, 27}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("shell popups %v, want %v", got, want)
	}
}

func TestPCChoosePopupsShellWithoutMainScreen(t *testing.T) {
	all := []pcWindowFacts{
		{handle: 2, pid: 301, program: "StartMenuExperienceHost.exe", visible: true, rect: pcRect{left: 0, top: 0, right: 400, bottom: 450}},
	}
	for _, size := range [][2]int{{0, 500}, {1000, 0}, {-1, -1}} {
		if got := pcChoosePopups(1, 300, "SearchApp.exe", all, size[0], size[1]); len(got) != 0 {
			t.Errorf("screen %dx%d: got %v, want none", size[0], size[1], got)
		}
	}
}

func TestPCChoosePopupsShellStyledPopupStillTaken(t *testing.T) {
	// A shell window that is also an owned popup counts once.
	all := []pcWindowFacts{
		{handle: 2, pid: 300, program: "SearchApp.exe", visible: true, popup: true, owned: true, rect: pcRect{left: 10, top: 10, right: 100, bottom: 100}},
	}
	got := pcChoosePopups(1, 300, "SearchApp.exe", all, 1000, 500)
	if want := []uintptr{2}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestPCChoosePopupsTakesOpenMenus(t *testing.T) {
	on := pcRect{left: 800, top: 300, right: 900, bottom: 450}
	all := []pcWindowFacts{
		// The menu of a tray icon: another process, no owner in front.
		{handle: 2, pid: 400, program: "ollama app.exe", visible: true, popup: true, menu: true, rect: on},
		// The same kind of window without being a menu.
		{handle: 3, pid: 400, program: "ollama app.exe", visible: true, popup: true, rect: on},
		// Closed, off the screen, or a menu that could end the session.
		{handle: 4, pid: 400, program: "ollama app.exe", popup: true, menu: true, rect: on},
		{handle: 5, pid: 400, program: "ollama app.exe", visible: true, popup: true, menu: true, rect: pcRect{left: 2000, top: 0, right: 2100, bottom: 50}},
		{handle: 6, pid: 401, program: "antcloud-link.exe", visible: true, popup: true, menu: true, rect: on},
		{handle: 7, pid: 402, program: `C:\Program Files\Apollo\Apollo.exe`, visible: true, popup: true, menu: true, rect: on},
	}
	for _, front := range []string{"explorer.exe", "SearchApp.exe", ""} {
		got := pcChoosePopups(1, 300, front, all, 1000, 500)
		if want := []uintptr{2}; !reflect.DeepEqual(got, want) {
			t.Errorf("%s in front: got %v, want %v", front, got, want)
		}
	}
}
