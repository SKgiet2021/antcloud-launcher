package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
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
		f.pc.EmptyBin = func() error { emptyCalls++; return nil }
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
		f.pc.EmptyBin = func() error { emptyCalls++; left = 0; return nil }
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
		f.pc.EmptyBin = func() error { return nil }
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
		f.pc.EmptyBin = func() error { return errors.New("nope") }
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
	pcCheckStrings(t, "can", pcStrings(out["can"]), "files", "fields")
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
	f.pc.EmptyBin = func() error { acted++; return nil }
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
