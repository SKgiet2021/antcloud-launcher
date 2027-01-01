package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func testOutboxFor(root string) *Outbox {
	return &Outbox{
		Root: func() (string, error) { return root, nil },
		Logf: func(string, ...any) {},
	}
}

func outboxRequest(o *Outbox, allow bool, method, target string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, "http://127.0.0.1:47812"+target, nil)
	r.Header.Set(gamesHeader, "1")
	w := httptest.NewRecorder()
	o.Handler(func(net.Addr) bool { return allow }, gamesPort).ServeHTTP(w, r)
	return w
}

func outboxWriteOld(t *testing.T, dir, name, body string, age time.Duration) {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-age)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
}

func outboxListNow(t *testing.T, root string) outboxSnapshot {
	t.Helper()
	w := outboxRequest(testOutboxFor(root), true, "GET", "/outbox")
	if w.Code != http.StatusOK {
		t.Fatalf("list: status %d, body %s", w.Code, w.Body.String())
	}
	var snap outboxSnapshot
	if err := json.Unmarshal(w.Body.Bytes(), &snap); err != nil {
		t.Fatalf("list answer %q: %v", w.Body.String(), err)
	}
	return snap
}

func outboxIDs(snap outboxSnapshot) []string {
	ids := make([]string, len(snap.Files))
	for i, f := range snap.Files {
		ids[i] = f.Name
	}
	return ids
}

func TestOutboxGateAllowsOnlyTheAppOverTheLink(t *testing.T) {
	root := t.TempDir()
	o := testOutboxFor(root)
	const here = "127.0.0.1:47812"
	ask := func(allow bool, method, target, host, header string) int {
		r := httptest.NewRequest(method, "http://"+host+target, nil)
		if header != "" {
			r.Header.Set(gamesHeader, header)
		}
		w := httptest.NewRecorder()
		o.Handler(func(net.Addr) bool { return allow }, gamesPort).ServeHTTP(w, r)
		return w.Code
	}
	for _, c := range []struct {
		allow          bool
		method, target string
		host, header   string
		want           int
	}{
		{true, "GET", "/outbox", here, "1", 200},
		{true, "GET", "/outbox?wait=0", here, "1", 200},
		{true, "GET", "/outbox", here, "", 403},
		{true, "GET", "/outbox", "evil.example:47812", "1", 403},
		{true, "GET", "/outbox/file?id=x", here, "", 403},
		{true, "POST", "/outbox/done?id=x&size=1", here, "", 403},
		{true, "POST", "/outbox", here, "1", 405},
		{true, "GET", "/other", here, "1", 404},
		{false, "GET", "/outbox", here, "1", 403},
	} {
		if got := ask(c.allow, c.method, c.target, c.host, c.header); got != c.want {
			t.Errorf("%s %s host %s header %q allow %v: %d, want %d",
				c.method, c.target, c.host, c.header, c.allow, got, c.want)
		}
	}
}

func TestOutboxKeepsFractionalModificationTime(t *testing.T) {
	root := t.TempDir()
	outboxWriteOld(t, root, "report.txt", "one", time.Minute)
	path := filepath.Join(root, "report.txt")
	at := time.Unix(1700000000, 123456700)
	if err := os.Chtimes(path, at, at); err != nil {
		t.Fatal(err)
	}
	snap := outboxListNow(t, root)
	if len(snap.Files) != 1 || snap.Files[0].Modified != at.UTC().Format(time.RFC3339Nano) {
		t.Fatalf("lost the modification time: %+v", snap.Files)
	}
}

func TestOutboxListOldestFirstAndSkipsFoldersAndJunk(t *testing.T) {
	root := t.TempDir()
	outboxWriteOld(t, root, "b.txt", "b", 20*time.Second)
	outboxWriteOld(t, root, "a.txt", "a", 30*time.Second)
	outboxWriteOld(t, root, "notes.part.txt", "keep", 15*time.Second)
	outboxWriteOld(t, root, "tmp.txt", "keep too", 10*time.Second)
	if err := os.MkdirAll(filepath.Join(root, "Sub1"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "Sub2", "Deeper"), 0o700); err != nil {
		t.Fatal(err)
	}
	// The folder for what was sent is ours: it is no folder that could not be sent.
	if err := os.MkdirAll(filepath.Join(root, "Sent"), 0o700); err != nil {
		t.Fatal(err)
	}
	outboxWriteOld(t, root, "Sub1/inner.txt", "not sent", 30*time.Second)
	for _, junk := range []string{
		".antcloud-abc.part", "x.part", "y.crdownload", "z.tmp",
		".antcloud-old", "desktop.ini", "Thumbs.db",
	} {
		outboxWriteOld(t, root, junk, "junk", 30*time.Second)
	}
	if err := os.WriteFile(filepath.Join(root, "fresh.txt"), []byte("fresh"), 0o600); err != nil {
		t.Fatal(err)
	}
	snap := outboxListNow(t, root)
	if snap.Folder != "To Mac" || snap.Token == "" || snap.Skipped != 2 {
		t.Fatalf("answer %+v", snap)
	}
	got := outboxIDs(snap)
	want := []string{"a.txt", "b.txt", "notes.part.txt", "tmp.txt"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("files = %q, want %q", got, want)
	}
	for _, f := range snap.Files {
		if strings.Contains(f.ID, root) || strings.ContainsAny(f.ID, `/\`) {
			t.Fatalf("id carries a path: %q", f.ID)
		}
		if _, err := time.Parse(time.RFC3339, f.Modified); err != nil {
			t.Fatalf("modified %q: %v", f.Modified, err)
		}
	}
	if snap.Files[0].Modified == "" {
		t.Fatal("no modified time")
	}
	if _, err := os.Stat(filepath.Join(root, ".antcloud-abc.part")); err != nil {
		t.Fatalf("an abandoned part was removed: %v", err)
	}

	// The fresh file is listed once its size and time stayed put for 2 seconds.
	time.Sleep(2100 * time.Millisecond)
	snap = outboxListNow(t, root)
	got = outboxIDs(snap)
	if len(got) != 5 || got[4] != "fresh.txt" {
		t.Fatalf("files after settling = %q", got)
	}
}

func TestOutboxWaitWakesOnANewFileAndTimesOutWithTheSameToken(t *testing.T) {
	root := t.TempDir()
	o := testOutboxFor(root)
	first := outboxListNow(t, root)
	if first.Token == "" || len(first.Files) != 0 {
		t.Fatalf("empty list: %+v", first)
	}

	// A wait with a token that matches the folder answers after about a second
	// with the same token while nothing changes.
	start := time.Now()
	w := outboxRequest(o, true, "GET", "/outbox?wait=1&since="+first.Token)
	if w.Code != http.StatusOK {
		t.Fatalf("timeout wait: %d %s", w.Code, w.Body.String())
	}
	var same outboxSnapshot
	if err := json.Unmarshal(w.Body.Bytes(), &same); err != nil {
		t.Fatal(err)
	}
	if same.Token != first.Token || len(same.Files) != 0 {
		t.Fatalf("timeout wait answered %+v", same)
	}
	if d := time.Since(start); d > 3*time.Second {
		t.Fatalf("one second wait took %v", d)
	}

	done := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		done <- outboxRequest(o, true, "GET", "/outbox?wait=8&since="+first.Token)
	}()
	time.Sleep(150 * time.Millisecond)
	if err := os.WriteFile(filepath.Join(root, "report.pdf"), []byte("new"), 0o600); err != nil {
		t.Fatal(err)
	}
	select {
	case w = <-done:
	case <-time.After(7 * time.Second):
		t.Fatal("the waiter did not wake up")
	}
	if w.Code != http.StatusOK {
		t.Fatalf("wait answer: %d %s", w.Code, w.Body.String())
	}
	var woke outboxSnapshot
	if err := json.Unmarshal(w.Body.Bytes(), &woke); err != nil {
		t.Fatal(err)
	}
	if woke.Token == first.Token || len(woke.Files) != 1 || woke.Files[0].Name != "report.pdf" {
		t.Fatalf("wait answer %+v", woke)
	}
}

func TestOutboxFileBytesRangeChangedAndGone(t *testing.T) {
	root := t.TempDir()
	outboxWriteOld(t, root, "report.pdf", "hello world", 10*time.Second)
	snap := outboxListNow(t, root)
	if len(snap.Files) != 1 {
		t.Fatalf("files %+v", snap.Files)
	}
	id := snap.Files[0].ID

	w := outboxRequest(testOutboxFor(root), true, "GET", "/outbox/file?id="+id)
	if w.Code != 200 || w.Body.String() != "hello world" ||
		w.Header().Get("Content-Type") != "application/octet-stream" ||
		w.Header().Get("Content-Length") != "11" {
		t.Fatalf("file: %d %q %v", w.Code, w.Body.String(), w.Header())
	}

	r := httptest.NewRequest("GET", "http://127.0.0.1:47812/outbox/file?id="+id, nil)
	r.Header.Set(gamesHeader, "1")
	r.Header.Set("Range", "bytes=6-")
	w = httptest.NewRecorder()
	testOutboxFor(root).Handler(func(net.Addr) bool { return true }, gamesPort).ServeHTTP(w, r)
	if w.Code != http.StatusPartialContent || w.Body.String() != "world" ||
		w.Header().Get("Content-Range") != "bytes 6-10/11" ||
		w.Header().Get("Content-Length") != "5" {
		t.Fatalf("range: %d %q %v", w.Code, w.Body.String(), w.Header())
	}

	r = httptest.NewRequest("GET", "http://127.0.0.1:47812/outbox/file?id="+id, nil)
	r.Header.Set(gamesHeader, "1")
	r.Header.Set("Range", "bytes=99-")
	w = httptest.NewRecorder()
	testOutboxFor(root).Handler(func(net.Addr) bool { return true }, gamesPort).ServeHTTP(w, r)
	if w.Code != http.StatusRequestedRangeNotSatisfiable {
		t.Fatalf("bad range: %d", w.Code)
	}

	if err := os.WriteFile(filepath.Join(root, "report.pdf"), []byte("hello brave world"), 0o600); err != nil {
		t.Fatal(err)
	}
	w = outboxRequest(testOutboxFor(root), true, "GET", "/outbox/file?id="+id)
	if w.Code != http.StatusConflict || !strings.Contains(w.Body.String(), `"changed"`) {
		t.Fatalf("changed file: %d %s", w.Code, w.Body.String())
	}
	ghost := outboxRef{name: "ghost.txt", size: 1, mod: 1, fileID: ""}.id()
	w = outboxRequest(testOutboxFor(root), true, "GET", "/outbox/file?id="+ghost)
	if w.Code != http.StatusNotFound || !strings.Contains(w.Body.String(), `"gone"`) {
		t.Fatalf("unknown file: %d %s", w.Code, w.Body.String())
	}
	if err := os.Remove(filepath.Join(root, "report.pdf")); err != nil {
		t.Fatal(err)
	}
	w = outboxRequest(testOutboxFor(root), true, "GET", "/outbox/file?id="+id)
	if w.Code != http.StatusNotFound {
		t.Fatalf("removed file: %d %s", w.Code, w.Body.String())
	}
}

func TestOutboxLongNameCanBeReadAndArchivedTwice(t *testing.T) {
	root := t.TempDir()
	name := strings.Repeat("a", 251) + ".txt"
	for _, body := range []string{"one", "two"} {
		outboxWriteOld(t, root, name, body, time.Minute)
		snap := outboxListNow(t, root)
		if len(snap.Files) != 1 {
			t.Fatalf("files: %+v", snap.Files)
		}
		id := snap.Files[0].ID
		o := testOutboxFor(root)
		w := outboxRequest(o, true, "GET", "/outbox/file?id="+id)
		if w.Code != 200 || w.Body.String() != body {
			t.Fatalf("read: %d %s", w.Code, w.Body.String())
		}
		w = outboxRequest(o, true, "POST", "/outbox/done?id="+id+"&size=3")
		if w.Code != 200 {
			t.Fatalf("archive: %d %s", w.Code, w.Body.String())
		}
	}
	second := strings.Repeat("a", 247) + " (2).txt"
	for file, want := range map[string]string{name: "one", second: "two"} {
		if b, err := os.ReadFile(filepath.Join(root, outboxSentName, file)); err != nil || string(b) != want {
			t.Fatalf("archive: %q %v", b, err)
		}
	}
}

func TestOutboxDoneMovesToSentAndAddsANumber(t *testing.T) {
	root := t.TempDir()
	outboxWriteOld(t, root, "note.txt", "one", 10*time.Second)
	snap := outboxListNow(t, root)
	id := snap.Files[0].ID

	w := outboxRequest(testOutboxFor(root), true, "POST", "/outbox/done?id="+id+"&size=2")
	if w.Code != http.StatusConflict {
		t.Fatalf("wrong size: %d %s", w.Code, w.Body.String())
	}
	w = outboxRequest(testOutboxFor(root), true, "POST", "/outbox/done?id="+id+"&size=3")
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"name":"note.txt"`) {
		t.Fatalf("done: %d %s", w.Code, w.Body.String())
	}
	if _, err := os.Lstat(filepath.Join(root, "note.txt")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("original still there: %v", err)
	}
	if b, err := os.ReadFile(filepath.Join(root, "Sent", "note.txt")); err != nil || string(b) != "one" {
		t.Fatalf("Sent note: %q %v", b, err)
	}
	w = outboxRequest(testOutboxFor(root), true, "POST", "/outbox/done?id="+id+"&size=3")
	if w.Code != http.StatusNotFound {
		t.Fatalf("done twice: %d %s", w.Code, w.Body.String())
	}

	outboxWriteOld(t, root, "note.txt", "two!", 10*time.Second)
	snap = outboxListNow(t, root)
	id2 := snap.Files[0].ID
	w = outboxRequest(testOutboxFor(root), true, "POST", "/outbox/done?id="+id2+"&size=4")
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"name":"note (2).txt"`) {
		t.Fatalf("second done: %d %s", w.Code, w.Body.String())
	}
	if b, _ := os.ReadFile(filepath.Join(root, "Sent", "note.txt")); string(b) != "one" {
		t.Fatalf("Sent note was replaced: %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "Sent", "note (2).txt")); string(b) != "two!" {
		t.Fatalf("Sent second: %q", b)
	}

	outboxWriteOld(t, root, "note.txt", "three", 10*time.Second)
	snap = outboxListNow(t, root)
	id3 := snap.Files[0].ID
	if err := os.WriteFile(filepath.Join(root, "note.txt"), []byte("changed"), 0o600); err != nil {
		t.Fatal(err)
	}
	w = outboxRequest(testOutboxFor(root), true, "POST", "/outbox/done?id="+id3+"&size=5")
	if w.Code != http.StatusConflict {
		t.Fatalf("changed before done: %d %s", w.Code, w.Body.String())
	}
	if b, _ := os.ReadFile(filepath.Join(root, "note.txt")); string(b) != "changed" {
		t.Fatalf("changed file moved: %q", b)
	}
}

func TestOutboxNeverFollowsLinksAndNeverDeletes(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	outboxWriteOld(t, outside, "secret.txt", "old", 10*time.Second)
	if err := os.Symlink(filepath.Join(outside, "secret.txt"), filepath.Join(root, "link.txt")); err != nil {
		t.Skip("symlinks are not available here")
	}
	if err := os.Symlink(outside, filepath.Join(root, "DirLink")); err != nil {
		t.Fatal(err)
	}
	snap := outboxListNow(t, root)
	if len(snap.Files) != 0 {
		t.Fatalf("links were listed: %+v", snap.Files)
	}
	info, _ := os.Lstat(filepath.Join(root, "link.txt"))
	linkID := outboxRef{name: "link.txt", size: info.Size(), mod: info.ModTime().UnixNano()}.id()
	for _, req := range []struct{ method, target string }{
		{"GET", "/outbox/file?id=" + linkID},
		{"POST", fmt.Sprintf("/outbox/done?id=%s&size=%d", linkID, info.Size())},
	} {
		w := outboxRequest(testOutboxFor(root), true, req.method, req.target)
		if w.Code != http.StatusNotFound {
			t.Fatalf("%s link: %d %s", req.method, w.Code, w.Body.String())
		}
	}
	if b, _ := os.ReadFile(filepath.Join(outside, "secret.txt")); string(b) != "old" {
		t.Fatalf("outside file changed: %q", b)
	}

	// A folder that is itself a link is refused whole.
	realDir := t.TempDir()
	outboxWriteOld(t, realDir, "inside.txt", "x", 10*time.Second)
	alias := filepath.Join(t.TempDir(), "To Mac")
	if err := os.Symlink(realDir, alias); err != nil {
		t.Fatal(err)
	}
	w := outboxRequest(testOutboxFor(alias), true, "GET", "/outbox")
	if w.Code == http.StatusOK {
		t.Fatalf("a linked folder answered %d %s", w.Code, w.Body.String())
	}

	// Sent may not be a link either; the file stays where it was.
	root2 := t.TempDir()
	outboxWriteOld(t, root2, "keep.txt", "keep", 10*time.Second)
	snap = outboxListNow(t, root2)
	sentOutside := t.TempDir()
	if err := os.Symlink(sentOutside, filepath.Join(root2, "Sent")); err != nil {
		t.Fatal(err)
	}
	w = outboxRequest(testOutboxFor(root2), true, "POST", "/outbox/done?id="+snap.Files[0].ID+"&size=4")
	if w.Code == http.StatusOK {
		t.Fatalf("done through a linked Sent answered %d", w.Code)
	}
	if b, _ := os.ReadFile(filepath.Join(root2, "keep.txt")); string(b) != "keep" {
		t.Fatalf("file lost: %q", b)
	}
	if entries, _ := os.ReadDir(sentOutside); len(entries) != 0 {
		t.Fatalf("something appeared through the link: %v", entries)
	}
}

func TestOutboxMakesTheFolderAtStartAndWhenMissing(t *testing.T) {
	root := filepath.Join(t.TempDir(), "To Mac")
	if err := os.MkdirAll(root, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(root); err != nil {
		t.Fatal(err)
	}
	// newOutbox has no Windows folder here; its start call is the same helper.
	if _, err := outboxEnsureDir(root); err != nil {
		t.Fatal(err)
	}
	entries, err := os.ReadDir(root)
	if err != nil || len(entries) != 0 {
		t.Fatalf("new folder has %v, %v", entries, err)
	}
	if err := os.Remove(root); err != nil {
		t.Fatal(err)
	}
	o := testOutboxFor(root)
	w := outboxRequest(o, true, "GET", "/outbox?wait=0")
	if w.Code != http.StatusOK {
		t.Fatalf("list: %d %s", w.Code, w.Body.String())
	}
	var snap outboxSnapshot
	_ = json.Unmarshal(w.Body.Bytes(), &snap)
	if err := os.Remove(root); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		r := httptest.NewRequest("GET", "http://127.0.0.1:47812/outbox?wait=5&since="+snap.Token, nil).WithContext(ctx)
		r.Header.Set(gamesHeader, "1")
		w := httptest.NewRecorder()
		o.Handler(func(net.Addr) bool { return true }, gamesPort).ServeHTTP(w, r)
	}()
	deadline := time.Now().Add(3 * time.Second)
	for {
		if info, err := os.Lstat(root); err == nil && info.IsDir() {
			break
		}
		if time.Now().After(deadline) {
			cancel()
			t.Fatal("the folder was not made again while waiting")
		}
		time.Sleep(20 * time.Millisecond)
	}
	select {
	case <-done:
		t.Fatal("the waiter answered although the token did not change")
	case <-time.After(150 * time.Millisecond):
	}
	cancel()
	<-done
}

func TestOutboxAtMostTwoHundredOldestFirst(t *testing.T) {
	root := t.TempDir()
	base := time.Now().Add(-time.Hour)
	for i := 0; i < 205; i++ {
		name := fmt.Sprintf("f%03d.txt", i)
		path := filepath.Join(root, name)
		if err := os.WriteFile(path, []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
		tm := base.Add(time.Duration(i) * time.Second)
		if err := os.Chtimes(path, tm, tm); err != nil {
			t.Fatal(err)
		}
	}
	snap := outboxListNow(t, root)
	if len(snap.Files) != 200 {
		t.Fatalf("got %d files, want 200", len(snap.Files))
	}
	if snap.Files[0].Name != "f000.txt" || snap.Files[199].Name != "f199.txt" {
		t.Fatalf("order: first %s last %s", snap.Files[0].Name, snap.Files[199].Name)
	}
}

func TestOutboxErrorsNeverLogNames(t *testing.T) {
	root := t.TempDir()
	outboxWriteOld(t, root, "Private report.pdf", "x", 10*time.Second)
	var logs []string
	o := &Outbox{
		Root:     func() (string, error) { return root, nil },
		Logf:     func(s string, a ...any) { logs = append(logs, fmt.Sprintf(s, a...)) },
		LinkFile: func(string, string) error { return &os.LinkError{Op: "link", Old: "a", New: "b", Err: syscall.ENOSPC} },
	}
	w := outboxRequest(o, true, "GET", "/outbox")
	if w.Code != 200 {
		t.Fatalf("list: %d %s", w.Code, w.Body.String())
	}
	var snap outboxSnapshot
	_ = json.Unmarshal(w.Body.Bytes(), &snap)
	if len(snap.Files) != 1 {
		t.Fatalf("files %+v", snap.Files)
	}
	w = outboxRequest(o, true, "POST", "/outbox/done?id="+snap.Files[0].ID+"&size=1")
	if w.Code != http.StatusInternalServerError {
		t.Fatalf("done: %d %s", w.Code, w.Body.String())
	}
	all := strings.Join(logs, "\n")
	if len(logs) == 0 || strings.Contains(all, "Private") || strings.Contains(all, "report") {
		t.Fatalf("log: %q", all)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "Private report.pdf")); string(b) != "x" {
		t.Fatalf("file lost: %q", b)
	}
}

func TestPCSendToMacCopiesAndAnswers(t *testing.T) {
	f, calls := newFileFixture(t)
	code, out := pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "alpha.txt", "folder": "Documents"})
	if code != 200 || out["say"] != "Sent alpha.txt to the Mac." || out["done"] != true {
		t.Fatalf("code %d: %v", code, out)
	}
	toMac := filepath.Join(f.root, "Downloads", "To Mac")
	if b, err := os.ReadFile(filepath.Join(toMac, "alpha.txt")); err != nil || string(b) != "a" {
		t.Fatalf("copy missing or changed: %q %v", b, err)
	}
	if b, err := os.ReadFile(filepath.Join(f.root, "Documents", "alpha.txt")); err != nil || string(b) != "a" {
		t.Fatalf("original changed: %q %v", b, err)
	}
	pcCheckStrings(t, "logs", calls.logs, "pc send_to_mac Documents")

	code, out = pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "alpha.txt", "folder": "Documents"})
	if code != 200 || out["say"] != "Sent alpha (2).txt to the Mac." {
		t.Fatalf("second copy: code %d: %v", code, out)
	}
	if b, _ := os.ReadFile(filepath.Join(toMac, "alpha.txt")); string(b) != "a" {
		t.Fatalf("first copy replaced: %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(toMac, "alpha (2).txt")); string(b) != "a" {
		t.Fatalf("second copy: %q", b)
	}
}

func TestPCSendToMacRefusalsAndLimits(t *testing.T) {
	t.Run("folder and bad requests", func(t *testing.T) {
		f, _ := newFileFixture(t)
		for _, c := range []struct {
			body map[string]any
			want int
		}{
			{map[string]any{"act": "send_to_mac", "name": "sub", "folder": "Documents"}, 400},
			{map[string]any{"act": "send_to_mac", "name": "../x", "folder": "Documents"}, 400},
			{map[string]any{"act": "send_to_mac", "name": "alpha.txt"}, 400},
			{map[string]any{"act": "send_to_mac", "name": "alpha.txt", "folder": "Secret"}, 404},
			{map[string]any{"act": "send_to_mac", "name": "ghost.txt", "folder": "Documents"}, 404},
		} {
			code, out := pcFileReq(t, f, c.body)
			if code != c.want {
				t.Errorf("%v: code %d, want %d (%v)", c.body, code, c.want, out)
			}
			if say, _ := out["say"].(string); say == "" {
				t.Errorf("%v: no say", c.body)
			}
		}
	})
	t.Run("forbidden and links", func(t *testing.T) {
		f, _ := newFileFixture(t)
		pcWriteFile(t, filepath.Join(f.root, "Documents", "desktop.ini"), "x")
		if code, _ := pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "desktop.ini", "folder": "Documents"}); code != 403 {
			t.Fatalf("desktop.ini: %d", code)
		}
		outside := filepath.Join(t.TempDir(), "secret.txt")
		if err := os.WriteFile(outside, []byte("secret"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(outside, filepath.Join(f.root, "Documents", "link.txt")); err != nil {
			t.Skip("symlinks are not available here")
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "link.txt", "folder": "Documents"})
		if code != 403 || !strings.Contains(out["say"].(string), "link") {
			t.Fatalf("link: %d %v", code, out)
		}
		if b, _ := os.ReadFile(outside); string(b) != "secret" {
			t.Fatalf("outside changed: %q", b)
		}
	})
	t.Run("stale id", func(t *testing.T) {
		f, _ := newFileFixture(t)
		path := filepath.Join(f.root, "Documents", "alpha.txt")
		id, err := pcFileID(path)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("changed"), 0o600); err != nil {
			t.Fatal(err)
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "alpha.txt", "folder": "Documents", "id": id})
		if code != 409 || out["done"] != false || out["error"] != "alpha.txt"+pcFileChanged {
			t.Fatalf("stale id: %d %v", code, out)
		}
		if _, err := os.Stat(filepath.Join(f.root, "Downloads", "To Mac", "alpha.txt")); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("the changed file was sent: %v", err)
		}
	})
	t.Run("bigger than 20 GB", func(t *testing.T) {
		f, _ := newFileFixture(t)
		path := filepath.Join(f.root, "Documents", "huge.bin")
		pcWriteFile(t, path, "")
		if err := os.Truncate(path, outboxSendLimit+1); err != nil {
			t.Skip("no sparse files here")
		}
		code, out := pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "huge.bin", "folder": "Documents"})
		if code != 413 || !strings.Contains(out["say"].(string), "bigger than 20 GB") {
			t.Fatalf("huge file: %d %v", code, out)
		}
	})
	t.Run("nearly full disk", func(t *testing.T) {
		f, _ := newFileFixture(t)
		f.pc.Free = func(string) (uint64, error) { return 100, nil }
		code, out := pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": "alpha.txt", "folder": "Documents"})
		if code != http.StatusInsufficientStorage || !strings.Contains(out["say"].(string), "not enough room") {
			t.Fatalf("no room: %d %v", code, out)
		}
		entries, _ := os.ReadDir(filepath.Join(f.root, "Downloads", "To Mac"))
		if len(entries) != 0 {
			t.Fatalf("left behind %v", entries)
		}
	})
}

func TestPCSendStopsWhenTheMacCancels(t *testing.T) {
	f, _ := newFileFixture(t)
	path := filepath.Join(f.root, "Documents", "large.bin")
	pcWriteFile(t, path, "")
	if err := os.Truncate(path, 5<<20); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	checks := 0
	f.pc.Free = func(string) (uint64, error) {
		checks++
		if checks == 2 { // first disk check during the copy
			cancel()
		}
		return ^uint64(0), nil
	}
	body := pcBody(map[string]any{"act": "send_to_mac", "name": "large.bin", "folder": "Documents"})
	req := httptest.NewRequest("POST", "/pc/do", strings.NewReader(body)).WithContext(ctx)
	w := httptest.NewRecorder()
	f.pc.do(w, req)
	entries, err := os.ReadDir(filepath.Join(f.root, "Downloads", outboxFolderName))
	if checks != 2 || err != nil || len(entries) != 0 || strings.Contains(w.Body.String(), `"done":true`) {
		t.Fatalf("checks %d, folder %v %v, answer %s", checks, entries, err, w.Body.String())
	}
}

func TestPCSendToMacOnlyQueuesFilesTheMacCanGet(t *testing.T) {
	f, _ := newFileFixture(t)
	for _, name := range []string{"video.CRDownload", "copy.part", "Thumbs.db", "Sent", "Sent"} {
		outboxWriteOld(t, filepath.Join(f.root, "Documents"), name, "x", time.Minute)
		code, out := pcFileReq(t, f, map[string]any{"act": "send_to_mac", "name": name, "folder": "Documents"})
		if name == "Sent" {
			if code != 200 {
				t.Fatalf("send %s: %d %v", name, code, out)
			}
		} else if code != http.StatusForbidden || out["done"] == true {
			t.Fatalf("ignored file %s: %d %v", name, code, out)
		}
	}
	root := filepath.Join(f.root, "Downloads", outboxFolderName)
	if got := outboxIDs(outboxListNow(t, root)); len(got) != 2 || got[0] != "Sent (2)" || got[1] != "Sent (3)" {
		t.Fatalf("offered %q", got)
	}
	if err := os.Mkdir(filepath.Join(root, outboxSentName), 0o700); err != nil {
		t.Fatal(err)
	}
}

func TestOutboxNeverOffersAFileCalledSent(t *testing.T) {
	root := t.TempDir()
	outboxWriteOld(t, root, "Sent", "x", 30*time.Second)
	outboxWriteOld(t, root, "ok.txt", "x", 30*time.Second)
	if got := outboxIDs(outboxListNow(t, root)); len(got) != 1 || got[0] != "ok.txt" {
		t.Fatalf("files = %q", got)
	}
}
