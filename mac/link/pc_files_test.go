package main

import (
	"context"
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
	"unsafe"
)

func newFileFixture(t *testing.T) (*pcFixture, *pcCalls) {
	t.Helper()
	var calls pcCalls
	f := newPCFixture(t, &calls)
	for _, name := range pcFolders {
		if err := os.MkdirAll(filepath.Join(f.root, name), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	calls.reset()
	return f, &calls
}

func pcFileReq(t *testing.T, f *pcFixture, body map[string]any) (int, map[string]any) {
	t.Helper()
	return pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(body))
}

func pcMakeFile(t *testing.T, path string, mod time.Time) {
	t.Helper()
	pcWriteFile(t, path, filepath.Base(path))
	if !mod.IsZero() {
		if err := os.Chtimes(path, mod, mod); err != nil {
			t.Fatal(err)
		}
	}
}

func pcCheckFiles(t *testing.T, out map[string]any, want ...string) {
	t.Helper()
	arr, ok := out["files"].([]any)
	if !ok {
		t.Fatalf("files is not a list: %v", out["files"])
	}
	var got []string
	for _, x := range arr {
		m, _ := x.(map[string]any)
		dir, _ := m["dir"].(bool)
		n := ""
		if dir {
			n = "/"
		}
		got = append(got, m["folder"].(string)+"/"+m["name"].(string)+n)
	}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("files = %q, want %q", got, want)
	}
}

func TestPCFindFileRungs(t *testing.T) {
	t.Run("exact ignoring case", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "ChromeSetup.exe"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "chromESETUP.EXE", "folder": "Documents"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, "Documents/ChromeSetup.exe")
	})
	t.Run("without extension", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "ChromeSetup.exe"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Documents", "ChromeSetupTool.pdf"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "ChromeSetup", "folder": "Documents"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, "Documents/ChromeSetup.exe")
	})
	t.Run("without file folder the", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "ChromeSetup.exe"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Documents", "Notes.txt"), time.Time{})
		for _, c := range []struct{ asked, want string }{
			{"the Chrome setup file", "Documents/ChromeSetup.exe"},
			{"the folder notes file", "Documents/Notes.txt"},
		} {
			code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": c.asked, "folder": "Documents"})
			if code != 200 {
				t.Fatalf("%s: code %d: %v", c.asked, code, out)
			}
			pcCheckFiles(t, out, c.want)
		}
	})
	t.Run("all words", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "ChromeSetupGuide.pdf"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "SetupOnly.txt"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "setup guide", "folder": "Downloads"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, "Downloads/ChromeSetupGuide.pdf")
	})
	t.Run("first rung wins", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "Setup"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Documents", "Setup.exe"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Documents", "SetupGuide.txt"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "setup", "folder": "Documents"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, "Documents/Setup")
	})
	t.Run("folder only", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Pictures", "photo.png"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Documents", "photo.png"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "photo.png", "folder": "Pictures"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, "Pictures/photo.png")
	})
	t.Run("top level only", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "sub", "nested.txt"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "nested.txt", "folder": "Documents"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out)
	})
	t.Run("directories listed", func(t *testing.T) {
		f, _ := newFileFixture(t)
		if err := os.MkdirAll(filepath.Join(f.root, "Music", "My Album"), 0o755); err != nil {
			t.Fatal(err)
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "my album", "folder": "Music"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, "Music/My Album/")
	})
}

func TestPCFindFileNoMatchSeveralAndOrder(t *testing.T) {
	f, calls := newFileFixture(t)
	base := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	for i := 1; i <= 12; i++ {
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "report"+string(rune('0'+i/10))+string(rune('0'+i%10))+".txt"),
			base.Add(time.Duration(i)*time.Minute))
	}
	code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "report", "folder": "Downloads"})
	if code != 200 {
		t.Fatalf("code %d: %v", code, out)
	}
	want := []string{
		"Downloads/report12.txt", "Downloads/report11.txt", "Downloads/report10.txt",
		"Downloads/report09.txt", "Downloads/report08.txt", "Downloads/report07.txt",
		"Downloads/report06.txt", "Downloads/report05.txt", "Downloads/report04.txt",
		"Downloads/report03.txt",
	}
	pcCheckFiles(t, out, want...)
	say, _ := out["say"].(string)
	if !strings.Contains(say, "12") || !strings.Contains(say, "10") {
		t.Fatalf("say does not mention the cut: %q", say)
	}
	if len(calls.logs) == 0 || calls.logs[0] != "pc find_file Downloads" {
		t.Fatalf("logs = %q", calls.logs)
	}

	// Nothing found: still 200, an empty list and a sentence naming the ask.
	code, out = pcFileReq(t, f, map[string]any{"act": "find_file", "name": "missing thing", "folder": "Downloads"})
	if code != 200 {
		t.Fatalf("no match code %d: %v", code, out)
	}
	pcCheckFiles(t, out)
	say, _ = out["say"].(string)
	if !strings.Contains(say, "missing thing") || !strings.Contains(say, "Downloads") {
		t.Fatalf("say = %q", say)
	}
	code, out = pcFileReq(t, f, map[string]any{"act": "find_file", "name": "missing thing"})
	if code != 200 {
		t.Fatalf("no match all folders code %d: %v", code, out)
	}
	pcCheckFiles(t, out)
	say, _ = out["say"].(string)
	if !strings.Contains(say, "missing thing") {
		t.Fatalf("say = %q", say)
	}
}

func TestPCFindFileAcrossFoldersNewestFirst(t *testing.T) {
	f, _ := newFileFixture(t)
	base := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	pcMakeFile(t, filepath.Join(f.root, "Documents", "photo.png"), base)
	pcMakeFile(t, filepath.Join(f.root, "Pictures", "photo.png"), base.Add(time.Hour))
	code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "photo.png"})
	if code != 200 {
		t.Fatalf("code %d: %v", code, out)
	}
	pcCheckFiles(t, out, "Pictures/photo.png", "Documents/photo.png")
}

func TestPCFindFileSkipsHiddenVendorAndLinks(t *testing.T) {
	f, _ := newFileFixture(t)
	pcMakeFile(t, filepath.Join(f.root, "Documents", ".secret.txt"), time.Time{})
	pcMakeFile(t, filepath.Join(f.root, "Documents", "desktop.ini"), time.Time{})
	pcMakeFile(t, filepath.Join(f.root, "Documents", "Sunshine.exe"), time.Time{})
	pcMakeFile(t, filepath.Join(f.root, "Documents", "real.txt"), time.Time{})
	link := filepath.Join(f.root, "Documents", "link.txt")
	if err := os.Symlink(filepath.Join(f.root, "Documents", "real.txt"), link); err != nil {
		t.Skip("symlinks are not available:", err)
	}
	if err := os.Symlink(filepath.Join(f.root, "Downloads"), filepath.Join(f.root, "Documents", "dirlink")); err != nil {
		t.Skip("symlinks are not available:", err)
	}
	for _, asked := range []string{"secret.txt", "desktop.ini", "Sunshine.exe", "link.txt", "dirlink"} {
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": asked, "folder": "Documents"})
		if code != 200 {
			t.Fatalf("%s: code %d: %v", asked, code, out)
		}
		pcCheckFiles(t, out)
	}
	// The link is refused, and its target stays.
	code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "link.txt", "folder": "Documents"})
	if code != 403 {
		t.Fatalf("delete link: code %d: %v", code, out)
	}
	for _, act := range []string{"rename_file", "move_file"} {
		code, out = pcFileReq(t, f, map[string]any{"act": act, "name": "link.txt", "folder": "Documents", "to": "Downloads"})
		if code != 403 {
			t.Fatalf("%s link: code %d: %v", act, code, out)
		}
	}
	if _, err := os.Lstat(filepath.Join(f.root, "Documents", "real.txt")); err != nil {
		t.Fatal("target vanished:", err)
	}
	// Hidden files are not deleted either.
	code, out = pcFileReq(t, f, map[string]any{"act": "delete_file", "name": ".secret.txt", "folder": "Documents"})
	if code != 403 {
		t.Fatalf("delete hidden: code %d: %v", code, out)
	}
	if _, err := os.Lstat(filepath.Join(f.root, "Documents", ".secret.txt")); err != nil {
		t.Fatal("hidden file vanished:", err)
	}
}

func TestPCFindFileBadNamesAndFolders(t *testing.T) {
	f, calls := newFileFixture(t)
	for _, name := range []string{"../x", "a/b", `a\b`, "a:b", "trail.", "trail ", "CON", "con.txt", "COM1", "LPT9", "a\nb"} {
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": name, "folder": "Documents"})
		if code != 400 {
			t.Errorf("find %q: code %d: %v", name, code, out)
		}
	}
	code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "alpha", "folder": "Secret"})
	if code != 404 {
		t.Fatalf("unknown folder: code %d: %v", code, out)
	}
	if len(calls.logs) != 0 {
		t.Fatalf("a refused request was logged: %q", calls.logs)
	}
}

func TestPCValidFileName(t *testing.T) {
	bad := []string{
		"", ".", "..", "a/b", `a\b`, "a:b", "a*b", "a?b", `a"b`, "a<b", "a>b", "a|b",
		"a\nb", "a\x00b", "a\x1fb", "a..b", "trail.", "trail ",
		"CON", "con.txt", "PRN", "AUX", "NUL", "COM1", "com9.log", "LPT1", "LPT9",
		"CONIN$", "CONOUT$", "CLOCK$", "COM¹", "LPT³", "CON .txt", "COM1 .txt",
		strings.Repeat("a", 256),
	}
	for _, n := range bad {
		if pcValidFileName(n) {
			t.Errorf("%q was allowed", n)
		}
	}
	good := []string{"ChromeSetup.exe", "my file (1).txt", "résumé.pdf", "a-b_c", ".hidden",
		"COM10", "LPT0", "CONSOLE.txt", "report 2024.pdf"}
	for _, n := range good {
		if !pcValidFileName(n) {
			t.Errorf("%q was refused", n)
		}
	}
}

func TestPCDeleteFile(t *testing.T) {
	t.Run("moves to recycle bin", func(t *testing.T) {
		f, calls := newFileFixture(t)
		target := filepath.Join(f.root, "Documents", "ChromeSetup.exe")
		pcMakeFile(t, target, time.Time{})
		var recycled []string
		f.pc.Recycle = func(path string) error {
			recycled = append(recycled, path)
			return os.RemoveAll(path)
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "ChromeSetup.exe", "folder": "Documents"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		if out["say"] != "ChromeSetup.exe is in the Recycle Bin." || out["done"] != true {
			t.Fatalf("answer %v", out)
		}
		if len(recycled) != 1 || filepath.Base(recycled[0]) != "ChromeSetup.exe" {
			t.Fatalf("recycled %q", recycled)
		}
		if _, err := os.Lstat(target); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("file still there: %v", err)
		}
		pcCheckStrings(t, "logs", calls.logs, "pc delete_file Documents")
	})
	t.Run("exact name only", func(t *testing.T) {
		f, _ := newFileFixture(t)
		target := filepath.Join(f.root, "Documents", "Upper.txt")
		pcMakeFile(t, target, time.Time{})
		called := false
		f.pc.Recycle = func(string) error { called = true; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "upper.txt", "folder": "Documents"})
		if code != 404 || called {
			t.Fatalf("code %d, called %v: %v", code, called, out)
		}
		if _, err := os.Lstat(target); err != nil {
			t.Fatal("file vanished:", err)
		}
	})
	t.Run("file vanished", func(t *testing.T) {
		f, _ := newFileFixture(t)
		called := false
		f.pc.Recycle = func(string) error { called = true; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "ghost.txt", "folder": "Documents"})
		if code != 404 || called {
			t.Fatalf("code %d, called %v: %v", code, called, out)
		}
		if say, _ := out["say"].(string); !strings.Contains(say, "ghost.txt") {
			t.Fatalf("say = %q", say)
		}
	})
	t.Run("ok but still there", func(t *testing.T) {
		f, _ := newFileFixture(t)
		target := filepath.Join(f.root, "Documents", "still.txt")
		pcMakeFile(t, target, time.Time{})
		f.pc.Recycle = func(string) error { return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "still.txt", "folder": "Documents"})
		if code != 500 {
			t.Fatalf("code %d: %v", code, out)
		}
		if out["done"] == true {
			t.Fatalf("said done: %v", out)
		}
		if say, _ := out["say"].(string); say == "" || strings.Contains(say, "is in the Recycle Bin") {
			t.Fatalf("say = %q", say)
		}
		if _, err := os.Lstat(target); err != nil {
			t.Fatal("file vanished:", err)
		}
	})
	t.Run("cannot recycle refuses", func(t *testing.T) {
		f, _ := newFileFixture(t)
		target := filepath.Join(f.root, "Documents", "alpha.txt")
		f.pc.Recycle = func(string) error { return errPCNoRecycle }
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "alpha.txt", "folder": "Documents"})
		if code != 403 || out["done"] == true {
			t.Fatalf("code %d: %v", code, out)
		}
		if say, _ := out["say"].(string); say == "" {
			t.Fatal("no say")
		}
		if _, err := os.Lstat(target); err != nil {
			t.Fatal("file vanished:", err)
		}
	})
	t.Run("errors map to status", func(t *testing.T) {
		for _, c := range []struct {
			err  error
			want int
		}{
			{errPCBusy, 409},
			{errPCNotFound, 404},
			{errPCTimeout, 500},
			{errPCGone, 500},
			{errors.New("other"), 403},
		} {
			f, _ := newFileFixture(t)
			f.pc.Recycle = func(string) error { return c.err }
			code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "alpha.txt", "folder": "Documents"})
			if code != c.want {
				t.Errorf("%v: code %d, want %d (%v)", c.err, code, c.want, out)
			}
			if say, _ := out["say"].(string); say == "" {
				t.Errorf("%v: no say", c.err)
			}
		}
	})
	t.Run("directory", func(t *testing.T) {
		f, _ := newFileFixture(t)
		dir := filepath.Join(f.root, "Documents", "old folder")
		pcMakeFile(t, filepath.Join(dir, "inside.txt"), time.Time{})
		f.pc.Recycle = os.RemoveAll
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "old folder", "folder": "Documents"})
		if code != 200 || out["done"] != true {
			t.Fatalf("code %d: %v", code, out)
		}
		if _, err := os.Lstat(dir); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("dir still there: %v", err)
		}
	})
}

func TestPCDeleteRenameMoveRefuseBadNamesAndTargets(t *testing.T) {
	bad := []string{"../x", "a/b", `a\b`, "a:b", "a\x01b", "a..b", "trail.", "trail ", "CON", "nul.txt", "COM1", "LPT9"}
	for _, name := range bad {
		f, calls := newFileFixture(t)
		recycled := false
		f.pc.Recycle = func(string) error { recycled = true; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": name, "folder": "Documents"})
		if code != 400 || recycled {
			t.Errorf("delete %q: code %d recycled %v: %v", name, code, recycled, out)
		}
		if len(calls.logs) != 0 {
			t.Errorf("delete %q logged %q", name, calls.logs)
		}
		// rename_file checks the new name in the same way.
		code, out = pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": name})
		if code != 400 {
			t.Errorf("rename to %q: code %d: %v", name, code, out)
		}
	}
	f, _ := newFileFixture(t)
	pcMakeFile(t, filepath.Join(f.root, "Documents", "Sunshine.exe"), time.Time{})
	pcMakeFile(t, filepath.Join(f.root, "Documents", "desktop.ini"), time.Time{})
	for _, name := range []string{"Sunshine.exe", "desktop.ini"} {
		for _, act := range []string{"delete_file", "rename_file", "move_file"} {
			body := map[string]any{"act": act, "name": name, "folder": "Documents", "to": "Downloads"}
			if act == "rename_file" {
				body["to"] = "other"
			}
			code, out := pcFileReq(t, f, body)
			if code != 403 {
				t.Errorf("%s %s: code %d: %v", act, name, code, out)
			}
		}
	}
}

func TestPCRenameKeepsTheExtension(t *testing.T) {
	for _, c := range [][3]string{
		{"alpha.pdf", "Report 2.0", "Report 2.0.pdf"},
		{"alpha.pdf", "Mr. Smith", "Mr. Smith.pdf"},
		{"alpha.pdf", "beta.docx", "beta.docx"},
		{"song.mp3", "beta.7z", "beta.7z"},
		{"Game 1.2", "Stuff", "Stuff"},
	} {
		if got := pcRenameName(c[0], c[1]); got != c[2] {
			t.Errorf("%s to %s: %s, want %s", c[0], c[1], got, c[2])
		}
	}
}

func TestPCRenameFile(t *testing.T) {
	t.Run("keeps extension", func(t *testing.T) {
		f, calls := newFileFixture(t)
		f.pc.RenameFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "gamma"})
		if code != 200 || out["say"] != "Renamed alpha.txt to gamma.txt." || out["done"] != true {
			t.Fatalf("code %d: %v", code, out)
		}
		if _, err := os.Lstat(filepath.Join(f.root, "Documents", "alpha.txt")); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("old still there: %v", err)
		}
		if _, err := os.Lstat(filepath.Join(f.root, "Documents", "gamma.txt")); err != nil {
			t.Fatal("new missing:", err)
		}
		pcCheckStrings(t, "logs", calls.logs, "pc rename_file Documents")
	})
	t.Run("given extension replaces it", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.RenameFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "delta.md"})
		if code != 200 || out["say"] != "Renamed alpha.txt to delta.md." {
			t.Fatalf("code %d: %v", code, out)
		}
		if _, err := os.Lstat(filepath.Join(f.root, "Documents", "delta.md")); err != nil {
			t.Fatal("new missing:", err)
		}
	})
	t.Run("no old extension", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.RenameFile = os.Rename
		pcMakeFile(t, filepath.Join(f.root, "Documents", "plain"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "plain", "folder": "Documents", "to": "moved"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		if _, err := os.Lstat(filepath.Join(f.root, "Documents", "moved")); err != nil {
			t.Fatal("new missing:", err)
		}
	})
	t.Run("directory", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.RenameFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "sub", "folder": "Documents", "to": "renamed"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		if info, err := os.Lstat(filepath.Join(f.root, "Documents", "renamed")); err != nil || !info.IsDir() {
			t.Fatalf("dir missing: %v", err)
		}
	})
	t.Run("onto existing is 409 and nothing replaced", func(t *testing.T) {
		f, _ := newFileFixture(t)
		called := false
		f.pc.RenameFile = func(from, to string) error { called = true; return os.Rename(from, to) }
		for _, to := range []string{"beta", "beta.txt"} {
			code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": to})
			if code != 409 || called {
				t.Fatalf("to %q: code %d called %v: %v", to, code, called, out)
			}
			if got, err := os.ReadFile(filepath.Join(f.root, "Documents", "beta.txt")); err != nil || string(got) != "b" {
				t.Fatalf("beta.txt changed: %q %v", got, err)
			}
			if _, err := os.Lstat(filepath.Join(f.root, "Documents", "alpha.txt")); err != nil {
				t.Fatal("alpha.txt moved:", err)
			}
		}
	})
	t.Run("same name is 409", func(t *testing.T) {
		f, _ := newFileFixture(t)
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "alpha.txt"})
		if code != 409 {
			t.Fatalf("code %d: %v", code, out)
		}
	})
	t.Run("new name vendor or desktop.ini refused", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "x.ini"), time.Time{})
		for _, c := range []struct{ name, to string }{
			{"alpha.txt", "Sunshine"},
			{"alpha.txt", "antcloud"},
			{"alpha.txt", "desktop.ini"},
			{"x.ini", "desktop"},
		} {
			code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": c.name, "folder": "Documents", "to": c.to})
			if code != 403 {
				t.Errorf("%s -> %s: code %d: %v", c.name, c.to, code, out)
			}
		}
		if _, err := os.Lstat(filepath.Join(f.root, "Documents", "alpha.txt")); err != nil {
			t.Fatal("alpha.txt changed:", err)
		}
	})
	t.Run("vanished and failed checks", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.RenameFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "ghost.txt", "folder": "Documents", "to": "new"})
		if code != 404 {
			t.Fatalf("vanished: code %d: %v", code, out)
		}
		f.pc.RenameFile = func(string, string) error { return nil }
		code, out = pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "new"})
		if code != 500 {
			t.Fatalf("lied ok: code %d: %v", code, out)
		}
		f.pc.RenameFile = func(string, string) error { return errPCExists }
		code, out = pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "new"})
		if code != 409 {
			t.Fatalf("exists race: code %d: %v", code, out)
		}
		f.pc.RenameFile = func(string, string) error { return errPCBusy }
		code, out = pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "new"})
		if code != 409 {
			t.Fatalf("busy: code %d: %v", code, out)
		}
		f.pc.RenameFile = func(string, string) error { return errors.New("other") }
		code, out = pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "new"})
		if code != 500 {
			t.Fatalf("other: code %d: %v", code, out)
		}
	})
}

func TestPCMoveFile(t *testing.T) {
	t.Run("moves to another folder", func(t *testing.T) {
		f, calls := newFileFixture(t)
		f.pc.MoveFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Downloads"})
		if code != 200 || out["say"] != "Moved alpha.txt to Downloads." || out["done"] != true {
			t.Fatalf("code %d: %v", code, out)
		}
		if _, err := os.Lstat(filepath.Join(f.root, "Documents", "alpha.txt")); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("old still there: %v", err)
		}
		if got, err := os.ReadFile(filepath.Join(f.root, "Downloads", "alpha.txt")); err != nil || string(got) != "a" {
			t.Fatalf("new missing or changed: %q %v", got, err)
		}
		pcCheckStrings(t, "logs", calls.logs, "pc move_file Documents")
	})
	t.Run("directory across", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.MoveFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "move_file", "name": "sub", "folder": "Documents", "to": "Music"})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		if info, err := os.Lstat(filepath.Join(f.root, "Music", "sub")); err != nil || !info.IsDir() {
			t.Fatalf("dir missing: %v", err)
		}
	})
	t.Run("name taken is 409 and nothing replaced", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcWriteFile(t, filepath.Join(f.root, "Downloads", "alpha.txt"), "old")
		called := false
		f.pc.MoveFile = func(from, to string) error { called = true; return os.Rename(from, to) }
		code, out := pcFileReq(t, f, map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Downloads"})
		if code != 409 || called {
			t.Fatalf("code %d called %v: %v", code, called, out)
		}
		if got, _ := os.ReadFile(filepath.Join(f.root, "Downloads", "alpha.txt")); string(got) != "old" {
			t.Fatalf("replaced: %q", got)
		}
	})
	t.Run("taken in another case is 409", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcWriteFile(t, filepath.Join(f.root, "Downloads", "ALPHA.TXT"), "old")
		code, out := pcFileReq(t, f, map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Downloads"})
		if code != 409 {
			t.Fatalf("code %d: %v", code, out)
		}
	})
	t.Run("bad target and same folder", func(t *testing.T) {
		f, _ := newFileFixture(t)
		for _, c := range []struct {
			body map[string]any
			want int
		}{
			{map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents"}, 400},
			{map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Secret"}, 400},
			{map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Documents"}, 400},
			{map[string]any{"act": "move_file", "name": "alpha.txt", "to": "Downloads"}, 400},
		} {
			code, out := pcFileReq(t, f, c.body)
			if code != c.want {
				t.Errorf("%v: code %d, want %d (%v)", c.body, code, c.want, out)
			}
		}
	})
	t.Run("vanished and failed checks", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.MoveFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "move_file", "name": "ghost.txt", "folder": "Documents", "to": "Downloads"})
		if code != 404 {
			t.Fatalf("vanished: code %d: %v", code, out)
		}
		f.pc.MoveFile = func(string, string) error { return nil }
		code, out = pcFileReq(t, f, map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Downloads"})
		if code != 500 {
			t.Fatalf("lied ok: code %d: %v", code, out)
		}
		for _, c := range []struct {
			err  error
			want int
		}{
			{errPCExists, 409}, {errPCBusy, 409}, {errPCNotFound, 404},
			{errPCTimeout, 500}, {errors.New("other"), 500},
		} {
			f.pc.MoveFile = func(string, string) error { return c.err }
			code, out = pcFileReq(t, f, map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Downloads"})
			if code != c.want {
				t.Errorf("%v: code %d, want %d (%v)", c.err, code, c.want, out)
			}
			if say, _ := out["say"].(string); say == "" {
				t.Errorf("%v: no say", c.err)
			}
		}
	})
}

func TestPCBinInfo(t *testing.T) {
	for _, c := range []struct {
		count int
		say   string
	}{
		{0, "The Recycle Bin is empty."},
		{1, "There is 1 item in the Recycle Bin."},
		{3, "There are 3 items in the Recycle Bin."},
	} {
		f, calls := newFileFixture(t)
		f.pc.BinCount = func() (int, error) { return c.count, nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "bin_info"})
		if code != 200 || out["say"] != c.say || out["count"] != float64(c.count) {
			t.Fatalf("count %d: code %d: %v", c.count, code, out)
		}
		pcCheckStrings(t, "logs", calls.logs, "pc bin_info")
	}
	f, _ := newFileFixture(t)
	f.pc.BinCount = func() (int, error) { return 0, errPCTimeout }
	code, out := pcFileReq(t, f, map[string]any{"act": "bin_info"})
	if code != 500 {
		t.Fatalf("error: code %d: %v", code, out)
	}
}

func TestPCEmptyBin(t *testing.T) {
	t.Run("already empty", func(t *testing.T) {
		f, calls := newFileFixture(t)
		emptyCalls := 0
		f.pc.BinCount = func() (int, error) { return 0, nil }
		f.pc.EmptyBin = func(string) error { emptyCalls++; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin"})
		if code != 200 || out["say"] != "The Recycle Bin is empty." || out["done"] != true || out["count"] != float64(0) {
			t.Fatalf("code %d: %v", code, out)
		}
		if emptyCalls != 0 {
			t.Fatalf("empty bin was emptied again")
		}
		pcCheckStrings(t, "logs", calls.logs, "pc empty_bin")
	})
	t.Run("empties and checks zero", func(t *testing.T) {
		f, _ := newFileFixture(t)
		left := 3
		emptyCalls := 0
		f.pc.BinCount = func() (int, error) { return left, nil }
		f.pc.EmptyBin = func(string) error { emptyCalls++; left = 0; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin"})
		if code != 200 || out["say"] != "The Recycle Bin is empty." || out["done"] != true || out["count"] != float64(3) {
			t.Fatalf("code %d: %v", code, out)
		}
		if emptyCalls != 1 {
			t.Fatalf("empty calls %d", emptyCalls)
		}
	})
	t.Run("stays non-empty", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.BinCount = func() (int, error) { return 2, nil }
		f.pc.EmptyBin = func(string) error { return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin"})
		if code != 500 || out["done"] == true {
			t.Fatalf("code %d: %v", code, out)
		}
		if say, _ := out["say"].(string); say == "" {
			t.Fatal("no say")
		}
	})
	t.Run("empty error", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.BinCount = func() (int, error) { return 2, nil }
		f.pc.EmptyBin = func(string) error { return errors.New("nope") }
		code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin"})
		if code != 500 || out["done"] == true {
			t.Fatalf("code %d: %v", code, out)
		}
	})
}

func TestPCOpenBin(t *testing.T) {
	f, calls := newFileFixture(t)
	code, out := pcFileReq(t, f, map[string]any{"act": "open_bin"})
	if code != 200 || out["say"] != "Opened the Recycle Bin." {
		t.Fatalf("code %d: %v", code, out)
	}
	pcCheckStrings(t, "opens", calls.opens, "shell:RecycleBinFolder")
	pcCheckStrings(t, "logs", calls.logs, "pc open_bin")
	f.pc.Open = func(string) error { return errors.New("nope") }
	code, out = pcFileReq(t, f, map[string]any{"act": "open_bin"})
	if code != 500 {
		t.Fatalf("error: code %d: %v", code, out)
	}
}

func TestPCListCanFilesAndNewActsNeedKey(t *testing.T) {
	f, _ := newFileFixture(t)
	code, out := pcReq(f.h, "GET", "/pc/lists", pcTestKey, "")
	if code != 200 {
		t.Fatalf("lists: %d", code)
	}
	pcCheckStrings(t, "can", pcStrings(out["can"]), "files", "fields", "taskbar", "news", "send_to_mac", "outbox")
	pcCheckStrings(t, "folders", pcStrings(out["folders"]), pcFolders...)

	acts := []map[string]any{
		{"act": "find_file", "name": "alpha"},
		{"act": "delete_file", "name": "alpha.txt", "folder": "Documents"},
		{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": "beta2"},
		{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Downloads"},
		{"act": "bin_info"},
		{"act": "empty_bin"},
		{"act": "open_bin"},
	}
	acted := 0
	f.pc.Recycle = func(string) error { acted++; return nil }
	f.pc.RenameFile = func(string, string) error { acted++; return nil }
	f.pc.MoveFile = func(string, string) error { acted++; return nil }
	f.pc.BinCount = func() (int, error) { acted++; return 1, nil }
	f.pc.EmptyBin = func(string) error { acted++; return nil }
	for _, body := range acts {
		for _, key := range []string{"", strings.Repeat("z", 40)} {
			code, out := pcReq(f.h, "POST", "/pc/do", key, pcBody(body))
			if code != 401 {
				t.Errorf("%v with key %q: code %d, want 401", body["act"], key, code)
			}
			if say, _ := out["say"].(string); say == "" {
				t.Errorf("%v: no say", body["act"])
			}
		}
	}
	if acted != 0 {
		t.Fatalf("a call without the key acted %d times", acted)
	}
}

func TestPCLogsHoldNoFileNames(t *testing.T) {
	f, calls := newFileFixture(t)
	pcMakeFile(t, filepath.Join(f.root, "Documents", "private report.pdf"), time.Time{})
	fakeRecycle := func(path string) error { return os.RemoveAll(path) }
	f.pc.Recycle = fakeRecycle
	f.pc.RenameFile = os.Rename
	f.pc.MoveFile = os.Rename
	f.pc.BinCount = func() (int, error) { return 0, nil }
	for _, body := range []map[string]any{
		{"act": "find_file", "name": "private report.pdf", "folder": "Documents"},
		{"act": "rename_file", "name": "private report.pdf", "folder": "Documents", "to": "secret name"},
		{"act": "move_file", "name": "secret name.pdf", "folder": "Documents", "to": "Downloads"},
		{"act": "delete_file", "name": "secret name.pdf", "folder": "Downloads"},
		{"act": "bin_info"},
	} {
		code, out := pcFileReq(t, f, body)
		if code != 200 {
			t.Fatalf("%v: code %d: %v", body["act"], code, out)
		}
	}
	joined := strings.Join(calls.logs, "\n")
	for _, secret := range []string{"private", "report", "secret name", "alpha"} {
		if strings.Contains(joined, secret) {
			t.Fatalf("log holds %q: %q", secret, calls.logs)
		}
	}
}

func TestPCShellTimeLimit(t *testing.T) {
	release := make(chan struct{})
	start := time.Now()
	err := pcShellWithin(30*time.Millisecond, func() error {
		<-release
		return nil
	})
	if !errors.Is(err, errPCTimeout) {
		t.Fatalf("hanging call: %v", err)
	}
	if time.Since(start) > time.Second {
		t.Fatalf("time limit took %v", time.Since(start))
	}
	close(release)
	deadline := time.Now().Add(time.Second)
	for {
		err = pcShellWithin(50*time.Millisecond, func() error { return nil })
		if err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("slot not released: %v", err)
		}
		time.Sleep(10 * time.Millisecond)
	}
	err = pcShellWithin(time.Second, func() error { panic("boom") })
	if err == nil || errors.Is(err, errPCTimeout) {
		t.Fatalf("panicking call: %v", err)
	}
}

func TestPCShellStructLayout(t *testing.T) {
	var op shFileOpStructW
	var rb shQueryRbInfo
	if unsafe.Sizeof(rb) != 24 || unsafe.Offsetof(rb.cbSize) != 0 ||
		unsafe.Offsetof(rb.size) != 8 || unsafe.Offsetof(rb.numItems) != 16 {
		t.Fatalf("SHQUERYRBINFO layout: size %d offsets %d %d %d",
			unsafe.Sizeof(rb), unsafe.Offsetof(rb.cbSize), unsafe.Offsetof(rb.size), unsafe.Offsetof(rb.numItems))
	}
	if unsafe.Sizeof(uintptr(0)) == 8 {
		if unsafe.Sizeof(op) != 56 ||
			unsafe.Offsetof(op.hwnd) != 0 ||
			unsafe.Offsetof(op.wFunc) != 8 ||
			unsafe.Offsetof(op.pFrom) != 16 ||
			unsafe.Offsetof(op.pTo) != 24 ||
			unsafe.Offsetof(op.fFlags) != 32 ||
			unsafe.Offsetof(op.fAnyOperationsAborted) != 36 ||
			unsafe.Offsetof(op.hNameMappings) != 40 ||
			unsafe.Offsetof(op.lpszProgressTitle) != 48 {
			t.Fatalf("SHFILEOPSTRUCTW layout on 64-bit: size %d hwnd %d wFunc %d pFrom %d pTo %d fFlags %d aborted %d hNameMappings %d title %d",
				unsafe.Sizeof(op), unsafe.Offsetof(op.hwnd), unsafe.Offsetof(op.wFunc),
				unsafe.Offsetof(op.pFrom), unsafe.Offsetof(op.pTo), unsafe.Offsetof(op.fFlags),
				unsafe.Offsetof(op.fAnyOperationsAborted), unsafe.Offsetof(op.hNameMappings),
				unsafe.Offsetof(op.lpszProgressTitle))
		}
	} else if unsafe.Sizeof(op) != 32 || unsafe.Offsetof(op.pFrom) != 8 ||
		unsafe.Offsetof(op.fFlags) != 16 || unsafe.Offsetof(op.fAnyOperationsAborted) != 20 {
		t.Fatalf("SHFILEOPSTRUCTW layout on 32-bit: size %d pFrom %d fFlags %d aborted %d",
			unsafe.Sizeof(op), unsafe.Offsetof(op.pFrom), unsafe.Offsetof(op.fFlags), unsafe.Offsetof(op.fAnyOperationsAborted))
	}
}

func TestPCReparseTagAllowedOnlyCloud(t *testing.T) {
	for _, tag := range []uint32{0x9000001A, 0x9000101A, 0x9000201A, 0x9000301A, 0x9000F01A} {
		if !pcReparseTagAllowed(tag) {
			t.Errorf("cloud tag 0x%08X was refused", tag)
		}
	}
	for _, tag := range []uint32{
		0, 0x9000001B, 0x9001001A, 0x8000001A, 0xA000000C, 0xA0000003, 0x80000021,
	} {
		if pcReparseTagAllowed(tag) {
			t.Errorf("reparse tag 0x%08X was allowed", tag)
		}
	}
}

func TestPCPathTooLongCountsUTF16(t *testing.T) {
	if pcPathTooLong(strings.Repeat("a", 259)) {
		t.Error("259 units plus the ending zero were refused")
	}
	if !pcPathTooLong(strings.Repeat("a", 260)) {
		t.Error("260 units plus the ending zero were allowed")
	}
	if pcPathTooLong(strings.Repeat("a", 257) + "\U0001F600") {
		t.Error("259 UTF-16 units were refused")
	}
	if !pcPathTooLong(strings.Repeat("a", 258) + "\U0001F600") {
		t.Error("260 UTF-16 units were allowed")
	}
	if pcPathTooLong(strings.Repeat("\U0001F600", 129)) {
		t.Error("258 UTF-16 units were refused")
	}
	if !pcPathTooLong(strings.Repeat("\U0001F600", 130)) {
		t.Error("260 UTF-16 units were allowed")
	}
}

func pcLongFolder(t *testing.T, base string) string {
	t.Helper()
	long := filepath.Join(base, strings.Repeat("a", 120), strings.Repeat("b", 120))
	if err := os.MkdirAll(long, 0o755); err != nil {
		t.Fatal(err)
	}
	if !pcPathTooLong(filepath.Join(long, "x.txt")) {
		t.Fatalf("test folder is too short: %d", len(long))
	}
	return long
}

func TestPCFileActionsRefusePathsTooLong(t *testing.T) {
	t.Run("long source", func(t *testing.T) {
		f, _ := newFileFixture(t)
		long := pcLongFolder(t, filepath.Join(f.root, "Documents"))
		pcMakeFile(t, filepath.Join(long, "alpha.txt"), time.Time{})
		orig := f.pc.Folder
		f.pc.Folder = func(name string) (string, error) {
			if name == "Documents" {
				return long, nil
			}
			return orig(name)
		}
		called := false
		f.pc.Recycle = func(string) error { called = true; return nil }
		f.pc.RenameFile = func(string, string) error { called = true; return nil }
		f.pc.MoveFile = func(string, string) error { called = true; return nil }
		for _, c := range []struct{ act, to string }{
			{"delete_file", ""},
			{"rename_file", "beta"},
			{"move_file", "Downloads"},
		} {
			body := map[string]any{"act": c.act, "name": "alpha.txt", "folder": "Documents"}
			if c.to != "" {
				body["to"] = c.to
			}
			code, out := pcFileReq(t, f, body)
			if code != 400 || called || out["done"] == true {
				t.Fatalf("%s: code %d called %v: %v", c.act, code, called, out)
			}
			say, _ := out["say"].(string)
			if !strings.Contains(say, "too long") || !strings.Contains(say, "alpha.txt") {
				t.Fatalf("%s: say = %q", c.act, say)
			}
		}
		if _, err := os.Lstat(filepath.Join(long, "alpha.txt")); err != nil {
			t.Fatal("file vanished:", err)
		}
	})

	t.Run("long destination for move", func(t *testing.T) {
		f, _ := newFileFixture(t)
		long := pcLongFolder(t, filepath.Join(f.root, "Downloads"))
		orig := f.pc.Folder
		f.pc.Folder = func(name string) (string, error) {
			if name == "Downloads" {
				return long, nil
			}
			return orig(name)
		}
		called := false
		f.pc.MoveFile = func(string, string) error { called = true; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "Downloads"})
		if code != 400 || called || out["done"] == true {
			t.Fatalf("code %d called %v: %v", code, called, out)
		}
		if say, _ := out["say"].(string); !strings.Contains(say, "too long") {
			t.Fatalf("say = %q", say)
		}
		if _, err := os.Lstat(filepath.Join(f.root, "Documents", "alpha.txt")); err != nil {
			t.Fatal("file vanished:", err)
		}
	})

	t.Run("long destination for rename", func(t *testing.T) {
		f, _ := newFileFixture(t)
		dir := filepath.Join(f.root, "Documents")
		for len(dir) < 240 {
			n := 240 - len(dir) - 1
			if n > 200 {
				n = 200
			}
			if n <= 0 {
				t.Fatalf("cannot pad folder: %d", len(dir))
			}
			dir = filepath.Join(dir, strings.Repeat("z", n))
		}
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		pcMakeFile(t, filepath.Join(dir, "alpha.txt"), time.Time{})
		if pcPathTooLong(filepath.Join(dir, "alpha.txt")) {
			t.Fatalf("source path is too long: %d", len(dir))
		}
		orig := f.pc.Folder
		f.pc.Folder = func(name string) (string, error) {
			if name == "Documents" {
				return dir, nil
			}
			return orig(name)
		}
		called := false
		f.pc.RenameFile = func(string, string) error { called = true; return nil }
		to := strings.Repeat("n", 20)
		if !pcPathTooLong(filepath.Join(dir, to+".txt")) {
			t.Fatalf("target path is not too long: %d", len(dir))
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": "Documents", "to": to})
		if code != 400 || called || out["done"] == true {
			t.Fatalf("code %d called %v: %v", code, called, out)
		}
		if say, _ := out["say"].(string); !strings.Contains(say, "too long") {
			t.Fatalf("say = %q", say)
		}
		if _, err := os.Lstat(filepath.Join(dir, "alpha.txt")); err != nil {
			t.Fatal("file vanished:", err)
		}
	})
}

func pcFindID(t *testing.T, f *pcFixture, folder, name string) string {
	t.Helper()
	code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": name, "folder": folder})
	if code != 200 {
		t.Fatalf("find %s: code %d: %v", name, code, out)
	}
	arr, _ := out["files"].([]any)
	if len(arr) == 0 {
		t.Fatalf("find %s: no files: %v", name, out)
	}
	m, _ := arr[0].(map[string]any)
	id, _ := m["id"].(string)
	if id == "" {
		t.Fatalf("find %s: no id: %v", name, m)
	}
	return id
}

func TestPCFileIDAfterShellWait(t *testing.T) {
	for _, act := range []string{"rename_file", "move_file", "delete_file"} {
		t.Run(act, func(t *testing.T) {
			// Wait for the previous job, then use a slot synctest can see.
			slot := pcShellBusy
			slot <- struct{}{}
			defer func() {
				pcShellBusy = slot
				<-slot
			}()
			synctest.Test(t, func(t *testing.T) {
				pcShellBusy = make(chan struct{}, 1)
				pcShellBusy <- struct{}{}
				f, _ := newFileFixture(t)
				id := pcFindID(t, f, "Documents", "alpha.txt")
				called := false
				f.pc.RenameFile = func(string, string) error { called = true; return nil }
				f.pc.MoveFile = f.pc.RenameFile
				f.pc.Recycle = func(string) error { called = true; return nil }
				body := map[string]any{"act": act, "folder": "Documents", "name": "alpha.txt", "id": id}
				switch act {
				case "rename_file":
					body["to"] = "final.txt"
				case "move_file":
					body["to"] = "Downloads"
				}
				var code int
				var out map[string]any
				go func() { code, out = pcFileReq(t, f, body) }()
				synctest.Wait()
				path := filepath.Join(f.root, "Documents", "alpha.txt")
				if err := os.Rename(path, path+".old"); err != nil {
					t.Fatal(err)
				}
				pcWriteFile(t, path, "replacement")
				<-pcShellBusy
				synctest.Wait()
				if called || code != 409 || out["done"] != false || out["error"] != "alpha.txt"+pcFileChanged {
					t.Fatalf("called %v, code %d: %v", called, code, out)
				}
			})
		})
	}
}

func TestPCFileIDChecksBeforeChange(t *testing.T) {
	t.Run("find gives a stable id", func(t *testing.T) {
		f, _ := newFileFixture(t)
		first := pcFindID(t, f, "Documents", "alpha.txt")
		second := pcFindID(t, f, "Documents", "alpha.txt")
		if first != second {
			t.Fatalf("id changed for an unchanged file: %q then %q", first, second)
		}
	})
	t.Run("delete refuses another file with the same name", func(t *testing.T) {
		f, _ := newFileFixture(t)
		target := filepath.Join(f.root, "Documents", "alpha.txt")
		id := pcFindID(t, f, "Documents", "alpha.txt")
		if err := os.Remove(target); err != nil {
			t.Fatal(err)
		}
		pcWriteFile(t, target, "a different file")
		recycled := false
		f.pc.Recycle = func(string) error { recycled = true; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "alpha.txt", "folder": "Documents", "id": id})
		if code != 409 || out["done"] != false || out["error"] != "alpha.txt has changed since you looked. Look again." {
			t.Fatalf("stale delete: code %d: %v", code, out)
		}
		if recycled {
			t.Fatal("a replaced file was recycled")
		}
		if _, err := os.Lstat(target); err != nil {
			t.Fatal("the file vanished:", err)
		}
		// The new id works.
		newID := pcFindID(t, f, "Documents", "alpha.txt")
		f.pc.Recycle = os.RemoveAll
		code, out = pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "alpha.txt", "folder": "Documents", "id": newID})
		if code != 200 || out["done"] != true {
			t.Fatalf("fresh delete: code %d: %v", code, out)
		}
	})
	t.Run("rename and move check the id too", func(t *testing.T) {
		for _, act := range []string{"rename_file", "move_file"} {
			f, _ := newFileFixture(t)
			id := pcFindID(t, f, "Documents", "alpha.txt")
			// Change the file without changing its name.
			pcWriteFile(t, filepath.Join(f.root, "Documents", "alpha.txt"), "changed content")
			called := false
			f.pc.RenameFile = func(string, string) error { called = true; return nil }
			f.pc.MoveFile = func(string, string) error { called = true; return nil }
			body := map[string]any{"act": act, "name": "alpha.txt", "folder": "Documents", "id": id}
			if act == "rename_file" {
				body["to"] = "beta2"
			} else {
				body["to"] = "Downloads"
			}
			code, out := pcFileReq(t, f, body)
			if code != 409 || out["done"] != false || out["error"] != "alpha.txt has changed since you looked. Look again." {
				t.Fatalf("%s stale: code %d: %v", act, code, out)
			}
			if called {
				t.Fatalf("%s touched a replaced file", act)
			}
			// A matching id goes ahead.
			newID := pcFindID(t, f, "Documents", "alpha.txt")
			f.pc.RenameFile = os.Rename
			f.pc.MoveFile = os.Rename
			body["id"] = newID
			code, out = pcFileReq(t, f, body)
			if code != 200 || out["done"] != true {
				t.Fatalf("%s fresh: code %d: %v", act, code, out)
			}
		}
	})
	t.Run("vanished file with an id is a change", func(t *testing.T) {
		f, _ := newFileFixture(t)
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "ghost.txt", "folder": "Documents", "id": "old"})
		if code != 409 || out["error"] != "ghost.txt has changed since you looked. Look again." {
			t.Fatalf("vanished with id: code %d: %v", code, out)
		}
		code, _ = pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "ghost.txt", "folder": "Documents"})
		if code != 404 {
			t.Fatalf("vanished without id: code %d, want 404", code)
		}
	})
	t.Run("my own rewrite changes the id", func(t *testing.T) {
		f, _ := newFileFixture(t)
		target := filepath.Join(f.root, "Documents", "alpha.txt")
		id := pcFindID(t, f, "Documents", "alpha.txt")
		pcWriteFile(t, target, "a much longer content")
		newID := pcFindID(t, f, "Documents", "alpha.txt")
		if newID == id {
			t.Fatalf("id stayed %q after the file changed", id)
		}
	})
	if _, err := pcFileID(filepath.Join(t.TempDir(), "missing")); err == nil {
		t.Fatal("a missing file gave an id")
	}
}

func TestPCBinInfoBytesAndEmptyBinChecks(t *testing.T) {
	t.Run("bin info carries bytes", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.BinInfo = func() (int, int64, error) { return 2, 1234, nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "bin_info"})
		if code != 200 || out["count"] != float64(2) || out["bytes"] != float64(1234) {
			t.Fatalf("bin info: code %d: %v", code, out)
		}
	})
	t.Run("matching items and bytes empty the bin", func(t *testing.T) {
		f, _ := newFileFixture(t)
		items, bytes := 2, int64(99)
		emptyCalls := 0
		f.pc.BinInfo = func() (int, int64, error) { return items, bytes, nil }
		f.pc.EmptyBin = func(string) error {
			emptyCalls++
			items, bytes = 0, 0
			return nil
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin", "items": 2, "bytes": 99})
		if code != 200 || out["done"] != true || emptyCalls != 1 {
			t.Fatalf("empty: code %d calls %d: %v", code, emptyCalls, out)
		}
	})
	t.Run("a changed bin is refused and nothing is emptied", func(t *testing.T) {
		for _, c := range []map[string]any{
			{"items": 1, "bytes": 99},
			{"items": 2, "bytes": 98},
			{"items": 0},
			{"bytes": 0},
		} {
			f, _ := newFileFixture(t)
			emptyCalls := 0
			f.pc.BinInfo = func() (int, int64, error) { return 2, 99, nil }
			f.pc.EmptyBin = func(string) error { emptyCalls++; return nil }
			body := map[string]any{"act": "empty_bin"}
			for k, v := range c {
				body[k] = v
			}
			code, out := pcFileReq(t, f, body)
			if code != 409 || out["done"] != false || out["error"] != pcBinChanged || emptyCalls != 0 {
				t.Fatalf("%v: code %d calls %d: %v", c, code, emptyCalls, out)
			}
		}
	})
	t.Run("bytes expected but unknown is refused", func(t *testing.T) {
		f, _ := newFileFixture(t)
		emptyCalls := 0
		f.pc.BinCount = func() (int, error) { return 2, nil }
		f.pc.EmptyBin = func(string) error { emptyCalls++; return nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin", "items": 2, "bytes": 10})
		if code != 409 || out["error"] != pcBinChanged || emptyCalls != 0 {
			t.Fatalf("code %d calls %d: %v", code, emptyCalls, out)
		}
	})
}

func TestPCShellGivingUp(t *testing.T) {
	release := make(chan struct{})
	started := make(chan struct{})
	var changed atomic.Bool
	err := pcShellRun(40*time.Millisecond, func(job *pcShellJob) error {
		close(started)
		<-release
		if err := job.check(); err != nil {
			return err
		}
		if err := job.begin(); err != nil {
			return err
		}
		changed.Store(true)
		return nil
	})
	if !errors.Is(err, errPCTimeout) {
		t.Fatalf("stage that gave up: %v", err)
	}
	<-started
	close(release)
	deadline := time.Now().Add(time.Second)
	for {
		err = pcShellRun(50*time.Millisecond, func(*pcShellJob) error { return nil })
		if err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("slot not released: %v", err)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if changed.Load() {
		t.Fatal("a change was started after the caller gave up")
	}

	release2 := make(chan struct{})
	begun := make(chan struct{})
	err = pcShellRun(40*time.Millisecond, func(job *pcShellJob) error {
		if err := job.begin(); err != nil {
			return err
		}
		close(begun)
		<-release2
		return nil
	})
	if !errors.Is(err, errPCUncertain) {
		t.Fatalf("change already begun: %v, want uncertain", err)
	}
	<-begun
	close(release2)
	deadline = time.Now().Add(time.Second)
	for {
		err = pcShellRun(50*time.Millisecond, func(*pcShellJob) error { return nil })
		if err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("slot not released: %v", err)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestPCBinSnapshotTimeout(t *testing.T) {
	slot := pcSnapshotBusy
	slot <- struct{}{}
	defer func() {
		pcSnapshotBusy = slot
		<-slot
	}()
	synctest.Test(t, func(t *testing.T) {
		pcSnapshotBusy = make(chan struct{}, 1)
		f, _ := newFileFixture(t)
		f.pc.BinCount = func() (int, error) { return 2, nil }
		release := make(chan struct{})
		defer close(release)
		reads, emptied := 0, 0
		f.pc.BinSnapshot = func() (string, error) {
			reads++
			<-release
			return "old", nil
		}
		f.pc.EmptyBin = func(string) error { emptied++; return nil }
		var code int
		var out map[string]any
		go func() { code, out = pcFileReq(t, f, map[string]any{"act": "bin_info"}) }()
		synctest.Wait()
		time.Sleep(6 * time.Second)
		synctest.Wait()
		if code != 200 || out["snapshot"] != nil || reads != 1 {
			t.Fatalf("blocked bin_info: code %d reads %d: %v", code, reads, out)
		}
		// Without an earlier list nothing is known to have changed: the answer says what is wrong.
		for snap, say := range map[string]string{"old": pcBinChanged, "": "Windows could not show what is in the Recycle Bin, so nothing was emptied."} {
			code, out = pcFileReq(t, f, map[string]any{"act": "empty_bin", "snapshot": snap})
			if code != 409 || out["error"] != say || reads != 1 || emptied != 0 {
				t.Fatalf("code %d reads %d emptied %d: %v", code, reads, emptied, out)
			}
		}
	})
}

func TestPCBinSnapshotCancellation(t *testing.T) {
	f, _ := newFileFixture(t)
	f.pc.BinCount = func() (int, error) { return 1, nil }
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	f.pc.binSnapCtx = func(readCtx context.Context) (string, error) {
		cancel()
		<-readCtx.Done()
		return "old", nil
	}
	f.pc.EmptyBin = func(string) error { t.Fatal("emptied after cancellation"); return nil }
	w := httptest.NewRecorder()
	f.pc.emptyBin(w, ctx, nil, nil, "old")
	if w.Code != 409 {
		t.Fatalf("canceled empty_bin: %d %s", w.Code, w.Body.String())
	}
}

func TestPCBinSnapshot(t *testing.T) {
	t.Run("folder reader hashes only $I entries, sorted", func(t *testing.T) {
		dirA, dirB := t.TempDir(), t.TempDir()
		put := func(dir, name string, size int, mod int64) {
			t.Helper()
			p := filepath.Join(dir, name)
			if err := os.WriteFile(p, []byte(strings.Repeat("x", size)), 0o644); err != nil {
				t.Fatal(err)
			}
			tm := time.Unix(1700000000+mod, 0)
			if err := os.Chtimes(p, tm, tm); err != nil {
				t.Fatal(err)
			}
		}
		put(dirA, "$IAAAA", 10, 1)
		put(dirA, "$RAAAA", 99, 1)
		put(dirA, "notes.txt", 5, 1)
		put(dirB, "$IBBBB", 20, 2)
		s1, err := pcBinSnapshotFolders([]string{dirA, dirB})
		if err != nil {
			t.Fatal(err)
		}
		if len(s1) != 64 {
			t.Fatalf("snapshot length %d: %q", len(s1), s1)
		}
		for _, r := range s1 {
			if !strings.ContainsRune("0123456789abcdef", r) {
				t.Fatalf("snapshot is not hex: %q", s1)
			}
		}
		s2, err := pcBinSnapshotFolders([]string{dirB, dirA})
		if err != nil || s2 != s1 {
			t.Fatalf("folder order changed the snapshot: %q %q %v", s1, s2, err)
		}
		put(dirA, "$RZZZZ", 10, 3)
		put(dirA, "other.txt", 1, 4)
		s3, err := pcBinSnapshotFolders([]string{dirA, dirB})
		if err != nil || s3 != s1 {
			t.Fatalf("other entries changed the snapshot: %q %q %v", s1, s3, err)
		}
		if err := os.Remove(filepath.Join(dirA, "$IAAAA")); err != nil {
			t.Fatal(err)
		}
		put(dirA, "$IDDDD", 10, 1)
		s4, err := pcBinSnapshotFolders([]string{dirA, dirB})
		if err != nil || s4 == s1 {
			t.Fatalf("a same-size replacement kept the snapshot: %q %q %v", s1, s4, err)
		}
		tm := time.Unix(1700000100, 0)
		if err := os.Chtimes(filepath.Join(dirB, "$IBBBB"), tm, tm); err != nil {
			t.Fatal(err)
		}
		s5, err := pcBinSnapshotFolders([]string{dirA, dirB})
		if err != nil || s5 == s4 {
			t.Fatalf("a changed time kept the snapshot: %q %q %v", s4, s5, err)
		}
		if _, err := pcBinSnapshotFolders([]string{filepath.Join(dirA, "missing")}); err != nil {
			t.Fatalf("a folder that is not there: %v", err)
		}
	})
	t.Run("bin_info carries the snapshot and leaves it out on error", func(t *testing.T) {
		f, _ := newFileFixture(t)
		const snap = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
		f.pc.BinInfo = func() (int, int64, error) { return 2, 1234, nil }
		f.pc.BinSnapshot = func() (string, error) { return snap, nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "bin_info"})
		if code != 200 || out["snapshot"] != snap {
			t.Fatalf("bin info: code %d: %v", code, out)
		}
		f.pc.BinSnapshot = func() (string, error) { return "", errors.New("nope") }
		code, out = pcFileReq(t, f, map[string]any{"act": "bin_info"})
		if _, there := out["snapshot"]; code != 200 || there {
			t.Fatalf("unreadable snapshot: code %d: %v", code, out)
		}
	})
	t.Run("a later snapshot cannot replace a missing first one", func(t *testing.T) {
		f, _ := newFileFixture(t)
		const say = "Windows could not show what is in the Recycle Bin, so nothing was emptied."
		f.pc.BinInfo = func() (int, int64, error) { return 1, 100, nil }
		f.pc.binSnapCtx = func(context.Context) (string, error) { return "", errPCTimeout }
		code, out := pcFileReq(t, f, map[string]any{"act": "bin_info"})
		if code != 200 || out["done"] != false || out["say"] != say || out["snapshot"] != nil {
			t.Errorf("missing first snapshot: code %d: %v", code, out)
		}
		f.pc.binSnapCtx = func(context.Context) (string, error) { return strings.Repeat("b", 64), nil }
		f.pc.EmptyBin = func(string) error { t.Fatal("emptied without the original snapshot"); return nil }
		code, out = pcFileReq(t, f, map[string]any{"act": "empty_bin", "items": 1, "bytes": 100})
		if code != 409 || out["done"] != false || out["error"] != say {
			t.Fatalf("missing approval snapshot: code %d: %v", code, out)
		}
	})
	t.Run("empty_bin refuses a changed or unreadable snapshot", func(t *testing.T) {
		const snap = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
		for _, c := range []struct {
			name  string
			read  func() (string, error)
			asked string
		}{
			{"changed", func() (string, error) { return strings.Repeat("b", 64), nil }, snap},
			{"unreadable", func() (string, error) { return "", errors.New("nope") }, snap},
			{"no reader", nil, snap},
		} {
			f, _ := newFileFixture(t)
			emptyCalls := 0
			f.pc.BinInfo = func() (int, int64, error) { return 2, 99, nil }
			f.pc.BinSnapshot = c.read
			f.pc.EmptyBin = func(string) error { emptyCalls++; return nil }
			code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin",
				"items": 2, "bytes": 99, "snapshot": c.asked})
			if code != 409 || out["done"] != false || out["error"] != pcBinChanged || emptyCalls != 0 {
				t.Fatalf("%s: code %d calls %d: %v", c.name, code, emptyCalls, out)
			}
		}
	})
	t.Run("matching snapshot empties and passes it on", func(t *testing.T) {
		f, _ := newFileFixture(t)
		items, bytes := 2, int64(99)
		const snap = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
		var got string
		f.pc.BinInfo = func() (int, int64, error) { return items, bytes, nil }
		f.pc.BinSnapshot = func() (string, error) { return snap, nil }
		f.pc.EmptyBin = func(want string) error {
			got = want
			items, bytes = 0, 0
			return nil
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "empty_bin",
			"items": 2, "bytes": 99, "snapshot": snap})
		if code != 200 || out["done"] != true || got != snap {
			t.Fatalf("code %d got %q: %v", code, got, out)
		}
		f2, _ := newFileFixture(t)
		items, bytes = 2, 99
		f2.pc.BinInfo = func() (int, int64, error) { return items, bytes, nil }
		f2.pc.EmptyBin = func(string) error { return errPCBinChanged }
		code, out = pcFileReq(t, f2, map[string]any{"act": "empty_bin"})
		if code != 409 || out["error"] != pcBinChanged || out["done"] != false {
			t.Fatalf("recheck changed: code %d: %v", code, out)
		}
	})
	t.Run("recheck right before emptying", func(t *testing.T) {
		if err := pcCheckBinSnapshot("abc", func() (string, error) { return "abc", nil }); err != nil {
			t.Fatalf("same snapshot: %v", err)
		}
		if err := pcCheckBinSnapshot("abc", func() (string, error) { return "def", nil }); !errors.Is(err, errPCBinChanged) {
			t.Fatalf("changed snapshot: %v", err)
		}
		if err := pcCheckBinSnapshot("abc", func() (string, error) { return "", errors.New("nope") }); !errors.Is(err, errPCBinChanged) {
			t.Fatalf("unreadable snapshot: %v", err)
		}
		if err := pcCheckBinSnapshot("", func() (string, error) { return "", errors.New("nope") }); err != nil {
			t.Fatalf("no snapshot asked: %v", err)
		}
	})
}

func TestPCFileUncertainAnswer(t *testing.T) {
	for _, act := range []string{"delete_file", "rename_file", "move_file", "empty_bin"} {
		f, _ := newFileFixture(t)
		body := map[string]any{"act": act, "name": "alpha.txt", "folder": "Documents"}
		switch act {
		case "rename_file":
			body["to"] = "beta2"
			f.pc.RenameFile = func(string, string) error { return errPCUncertain }
		case "move_file":
			body["to"] = "Downloads"
			f.pc.MoveFile = func(string, string) error { return errPCUncertain }
		case "delete_file":
			f.pc.Recycle = func(string) error { return errPCUncertain }
		case "empty_bin":
			delete(body, "name")
			delete(body, "folder")
			f.pc.BinCount = func() (int, error) { return 1, nil }
			f.pc.EmptyBin = func(string) error { return errPCUncertain }
		}
		code, out := pcFileReq(t, f, body)
		say, _ := out["say"].(string)
		if code != 500 || out["done"] == true || !strings.Contains(say, "Look whether it did.") {
			t.Fatalf("%s: code %d: %v", act, code, out)
		}
	}
}

func TestPCNestedFolderPaths(t *testing.T) {
	t.Run("both separators, case and outer spaces", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "From Mac", "press test 2.txt"), time.Time{})
		for _, folder := range []string{
			`Downloads\From Mac`,
			"Downloads/From Mac",
			` downloads \ from mac `,
		} {
			code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "press test 2.txt", "folder": folder})
			if code != 200 {
				t.Fatalf("%s: code %d: %v", folder, code, out)
			}
			pcCheckFiles(t, out, `Downloads\From Mac/press test 2.txt`)
		}
	})

	t.Run("three levels and no ending", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "Work", "Reports", "2026", "q1.txt"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "q1", "folder": `Documents/Work\Reports/2026`})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, `Documents\Work\Reports\2026/q1.txt`)
	})

	t.Run("file without ending in a sub-folder", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "From Mac", "press test 2.txt"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "From Mac", "press test 2 notes.docx"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "press test 2", "folder": `Downloads\From Mac`})
		if code != 200 {
			t.Fatalf("code %d: %v", code, out)
		}
		pcCheckFiles(t, out, `Downloads\From Mac/press test 2.txt`)
	})

	t.Run("missing part", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "From Mac", "a.txt"), time.Time{})
		for _, folder := range []string{`Downloads\Nope`, `Downloads\From Mac\Nope`} {
			for _, act := range []string{"find_file", "delete_file", "send_to_mac"} {
				code, out := pcFileReq(t, f, map[string]any{"act": act, "name": "a.txt", "folder": folder})
				if code != 404 {
					t.Errorf("%s %s: code %d: %v", act, folder, code, out)
				}
				if say, _ := out["say"].(string); say == "" {
					t.Errorf("%s %s: no say", act, folder)
				}
			}
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": `Downloads\From Mac\Nope`})
		if code != 400 {
			t.Fatalf("move to missing: code %d: %v", code, out)
		}
	})

	t.Run("dot dot and dot dot escapes", func(t *testing.T) {
		f, calls := newFileFixture(t)
		outside := filepath.Join(f.root, "outside.txt")
		pcMakeFile(t, outside, time.Time{})
		called := false
		f.pc.Recycle = func(string) error { called = true; return nil }
		f.pc.RenameFile = func(string, string) error { called = true; return nil }
		f.pc.MoveFile = func(string, string) error { called = true; return nil }
		for _, folder := range []string{"..", `Downloads\..`, `Downloads\..\..`, `Documents/../Downloads`, `..\..\Windows`} {
			for _, act := range []string{"find_file", "delete_file", "rename_file", "move_file", "send_to_mac"} {
				body := map[string]any{"act": act, "name": "outside.txt", "folder": folder}
				if act == "rename_file" {
					body["to"] = "other"
				}
				if act == "move_file" {
					body["to"] = "Downloads"
				}
				code, out := pcFileReq(t, f, body)
				if code != 400 {
					t.Errorf("%s %s: code %d: %v", act, folder, code, out)
				}
				if out["done"] == true {
					t.Errorf("%s %s: said done: %v", act, folder, out)
				}
			}
		}
		if called {
			t.Fatal("an escaping folder acted")
		}
		if len(calls.logs) != 0 {
			t.Fatalf("a refused folder was logged: %q", calls.logs)
		}
		if _, err := os.Lstat(outside); err != nil {
			t.Fatal("the file outside changed:", err)
		}
	})

	t.Run("link part is refused", func(t *testing.T) {
		f, _ := newFileFixture(t)
		outside := t.TempDir()
		victim := filepath.Join(outside, "victim.txt")
		pcWriteFile(t, victim, "safe")
		if err := os.Symlink(outside, filepath.Join(f.root, "Documents", "linked")); err != nil {
			t.Skip("symlinks are not available:", err)
		}
		if err := os.Symlink(filepath.Join(f.root, "Downloads"), filepath.Join(f.root, "Documents", "inside-link")); err != nil {
			t.Skip("symlinks are not available:", err)
		}
		f.pc.Recycle = func(string) error { t.Fatal("recycled through a link"); return nil }
		for _, folder := range []string{`Documents\linked`, `Documents/inside-link`, "linked"} {
			code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "victim.txt", "folder": folder})
			if code != 403 {
				t.Errorf("find %s: code %d: %v", folder, code, out)
			}
			code, out = pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "victim.txt", "folder": folder})
			if code != 403 {
				t.Errorf("delete %s: code %d: %v", folder, code, out)
			}
		}
		if _, err := os.Lstat(victim); err != nil {
			t.Fatal("the file outside changed:", err)
		}
	})

	t.Run("forbidden name in the middle", func(t *testing.T) {
		f, _ := newFileFixture(t)
		deep := filepath.Join(f.root, "Downloads", "Sunshine", "Deep")
		pcMakeFile(t, filepath.Join(deep, "keep.txt"), time.Time{})
		pcWriteFile(t, filepath.Join(f.root, "Documents", "desktop.ini", "keep.txt"), "x")
		f.pc.Recycle = func(string) error { t.Fatal("recycled under a forbidden folder"); return nil }
		for _, folder := range []string{`Downloads\Sunshine\Deep`, `Downloads\Sunshine`, "Documents/desktop.ini", "Sunshine"} {
			for _, act := range []string{"find_file", "delete_file"} {
				code, out := pcFileReq(t, f, map[string]any{"act": act, "name": "keep.txt", "folder": folder})
				if code != 403 {
					t.Errorf("%s %s: code %d: %v", act, folder, code, out)
				}
				if say, _ := out["say"].(string); say == "" {
					t.Errorf("%s %s: no say", act, folder)
				}
			}
		}
		if _, err := os.Lstat(filepath.Join(deep, "keep.txt")); err != nil {
			t.Fatal("the file under a forbidden folder changed:", err)
		}
		pcMakeFile(t, filepath.Join(f.root, "Documents", "Work", "Sunshine.exe"), time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "Sunshine.exe", "folder": `Documents\Work`})
		if code != 403 {
			t.Fatalf("forbidden file in sub-folder: code %d: %v", code, out)
		}
	})

	t.Run("ambiguous bare name names where and does nothing", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcMakeFile(t, filepath.Join(f.root, "Documents", "From Mac", "a.txt"), time.Time{})
		pcMakeFile(t, filepath.Join(f.root, "Downloads", "From Mac", "a.txt"), time.Time{})
		f.pc.Recycle = func(string) error { t.Fatal("ambiguous folder recycled"); return nil }
		f.pc.RenameFile = func(string, string) error { t.Fatal("ambiguous folder renamed"); return nil }
		f.pc.MoveFile = func(string, string) error { t.Fatal("ambiguous folder moved"); return nil }
		for _, body := range []map[string]any{
			{"act": "find_file", "name": "a.txt", "folder": "From Mac"},
			{"act": "delete_file", "name": "a.txt", "folder": "from mac"},
			{"act": "rename_file", "name": "a.txt", "folder": "From Mac", "to": "b"},
			{"act": "move_file", "name": "a.txt", "folder": "From Mac", "to": "Music"},
			{"act": "send_to_mac", "name": "a.txt", "folder": "From Mac"},
			{"act": "move_file", "name": "alpha.txt", "folder": "Documents", "to": "From Mac"},
		} {
			code, out := pcFileReq(t, f, body)
			if code != 409 {
				t.Errorf("%v %v: code %d: %v", body["act"], body["folder"], code, out)
			}
			say, _ := out["say"].(string)
			if !strings.Contains(say, "Documents") || !strings.Contains(say, "Downloads") || !strings.Contains(strings.ToLower(say), "from mac") {
				t.Errorf("%v %v: say = %q", body["act"], body["folder"], say)
			}
			if out["done"] == true {
				t.Errorf("%v %v: said done: %v", body["act"], body["folder"], out)
			}
			if _, there := out["files"]; there {
				t.Errorf("%v %v: listed files: %v", body["act"], body["folder"], out)
			}
		}
		for _, dir := range []string{"Documents", "Downloads"} {
			if _, err := os.Lstat(filepath.Join(f.root, dir, "From Mac", "a.txt")); err != nil {
				t.Fatalf("%s file changed: %v", dir, err)
			}
		}
	})

	t.Run("bare name found once", func(t *testing.T) {
		f, calls := newFileFixture(t)
		target := filepath.Join(f.root, "Downloads", "From Mac", "press test 2.txt")
		pcMakeFile(t, target, time.Time{})
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "press test 2", "folder": " From Mac "})
		if code != 200 {
			t.Fatalf("find: code %d: %v", code, out)
		}
		pcCheckFiles(t, out, `Downloads\From Mac/press test 2.txt`)
		code, out = pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "press test 2.txt", "folder": "from mac"})
		if code != 200 || out["done"] != true {
			t.Fatalf("send: code %d: %v", code, out)
		}
		if b, err := os.ReadFile(filepath.Join(f.root, "Downloads", "To Mac", "press test 2.txt")); err != nil || string(b) == "" {
			t.Fatalf("sent copy missing: %q %v", b, err)
		}
		f.pc.Recycle = os.RemoveAll
		code, out = pcFileReq(t, f, map[string]any{"act": "delete_file", "name": "press test 2.txt", "folder": "from mac"})
		if code != 200 || out["done"] != true {
			t.Fatalf("delete: code %d: %v", code, out)
		}
		if _, err := os.Lstat(target); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("file still there: %v", err)
		}
		pcCheckStrings(t, "logs", calls.logs, "pc find_file Downloads", "pc send_to_mac Downloads", "pc delete_file Downloads")
	})

	t.Run("rename and move inside sub-folders", func(t *testing.T) {
		f, calls := newFileFixture(t)
		srcDir := filepath.Join(f.root, "Documents", "Work", "2026")
		dstDir := filepath.Join(f.root, "Downloads", "From Mac", "Done")
		pcMakeFile(t, filepath.Join(srcDir, "alpha.txt"), time.Time{})
		if err := os.MkdirAll(dstDir, 0o755); err != nil {
			t.Fatal(err)
		}
		f.pc.RenameFile = os.Rename
		code, out := pcFileReq(t, f, map[string]any{"act": "rename_file", "name": "alpha.txt", "folder": `Documents\Work\2026`, "to": "gamma"})
		if code != 200 || out["say"] != "Renamed alpha.txt to gamma.txt." {
			t.Fatalf("rename: code %d: %v", code, out)
		}
		if _, err := os.Lstat(filepath.Join(srcDir, "gamma.txt")); err != nil {
			t.Fatal("renamed file missing:", err)
		}
		f.pc.MoveFile = os.Rename
		code, out = pcFileReq(t, f, map[string]any{"act": "move_file", "name": "gamma.txt", "folder": "Documents/Work/2026", "to": `Downloads\From Mac\Done`})
		if code != 200 || out["say"] != `Moved gamma.txt to Downloads\From Mac\Done.` {
			t.Fatalf("move: code %d: %v", code, out)
		}
		if _, err := os.Lstat(filepath.Join(dstDir, "gamma.txt")); err != nil {
			t.Fatal("moved file missing:", err)
		}
		pcCheckStrings(t, "logs", calls.logs, "pc rename_file Documents", "pc move_file Documents")
	})

	t.Run("at most eight parts", func(t *testing.T) {
		f, _ := newFileFixture(t)
		code, out := pcFileReq(t, f, map[string]any{"act": "find_file", "name": "x.txt", "folder": `Downloads\a\b\c\d\e\f\g\h`})
		if code != 400 {
			t.Fatalf("nine parts: code %d: %v", code, out)
		}
		deep := filepath.Join(f.root, "Downloads", "a", "b", "c", "d", "e", "f", "g")
		pcMakeFile(t, filepath.Join(deep, "x.txt"), time.Time{})
		code, out = pcFileReq(t, f, map[string]any{"act": "find_file", "name": "x.txt", "folder": `Downloads\a\b\c\d\e\f\g`})
		if code != 200 {
			t.Fatalf("eight parts: code %d: %v", code, out)
		}
		pcCheckFiles(t, out, `Downloads\a\b\c\d\e\f\g/x.txt`)
	})
}
