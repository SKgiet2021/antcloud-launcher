package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func testFiles(t *testing.T, root string, free uint64) *Files {
	t.Helper()
	return &Files{
		Root: func() (string, error) { return root, nil },
		Free: func(string) (uint64, error) { return free, nil },
		Logf: t.Logf,
	}
}

func putRequest(name, body string) *http.Request {
	r := httptest.NewRequest("PUT", "http://127.0.0.1:47812/files?name="+url.QueryEscape(name), strings.NewReader(body))
	r.Header.Set(gamesHeader, "1")
	return r
}

func serveFiles(f *Files, allow bool, r *http.Request) *httptest.ResponseRecorder {
	h := f.Handler(func(net.Addr) bool { return allow }, gamesPort)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func savedName(t *testing.T, w *httptest.ResponseRecorder) string {
	t.Helper()
	if w.Code != http.StatusCreated {
		t.Fatalf("status %d, body %s", w.Code, w.Body.String())
	}
	var answer struct {
		Name string `json:"name"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &answer); err != nil || answer.Name == "" {
		t.Fatalf("answer %q: %v", w.Body.String(), err)
	}
	return answer.Name
}

func TestSafeFileNamesForWindows(t *testing.T) {
	for _, c := range []struct{ raw, want string }{
		{"photo.jpg", "photo.jpg"},
		{`a<b>c:d"e/f\g|h?i*j.txt`, "a_b_c_d_e_f_g_h_i_j.txt"},
		{"trailing. . ", "trailing"},
		{"...", "file"},
		{"   ", "file"},
		{"CON", "_CON"},
		{"con.txt", "_con.txt"},
		{"COM7.log", "_COM7.log"},
		{"LPT1", "_LPT1"},
		{"COM0", "COM0"},
		{"NOTCON", "NOTCON"},
		{"a\x01b.txt", "a_b.txt"},
		{"../escape.txt", ".._escape.txt"},
		{`..\escape.txt`, ".._escape.txt"},
		{".bashrc", ".bashrc"},
	} {
		if got := safeFileName(c.raw); got != c.want {
			t.Errorf("%q: got %q, want %q", c.raw, got, c.want)
		}
	}
	long := safeFileName(strings.Repeat("x", 300) + ".txt")
	if utf16Len(long) > maxNameUnits || !strings.HasSuffix(long, ".txt") {
		t.Errorf("long name %q is %d units", long, utf16Len(long))
	}
	emoji := safeFileName(strings.Repeat("😀", 200) + ".txt")
	if utf16Len(emoji) > maxNameUnits || !strings.HasSuffix(emoji, ".txt") {
		t.Errorf("emoji name has %d units", utf16Len(emoji))
	}
}

func TestUploadWritesIntoTheFolderAndAddsANumber(t *testing.T) {
	root := t.TempDir()
	f := testFiles(t, root, 1<<30)
	for i, want := range []string{"note.txt", "note (2).txt", "note (3).txt"} {
		body := "body " + string(rune('a'+i))
		got := savedName(t, serveFiles(f, true, putRequest("note.txt", body)))
		if got != want {
			t.Fatalf("upload %d saved %q, want %q", i+1, got, want)
		}
		data, err := os.ReadFile(filepath.Join(root, want))
		if err != nil || string(data) != body {
			t.Fatalf("%s: %q, %v", want, data, err)
		}
	}
	entries, _ := os.ReadDir(root)
	if len(entries) != 3 {
		t.Fatalf("folder has %d entries, want 3", len(entries))
	}
}

func TestUploadStaysInTheFolderAndNeverReplacesALink(t *testing.T) {
	root := t.TempDir()
	outside := filepath.Join(t.TempDir(), "secret.txt")
	if err := os.WriteFile(outside, []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(root, "link.txt")); err != nil {
		t.Skip("symlinks are not available here")
	}
	f := testFiles(t, root, 1<<30)
	got := savedName(t, serveFiles(f, true, putRequest("link.txt", "new")))
	if got != "link (2).txt" {
		t.Fatal(got)
	}
	if data, _ := os.ReadFile(outside); string(data) != "old" {
		t.Fatalf("the file outside the folder changed: %q", data)
	}
	got = savedName(t, serveFiles(f, true, putRequest("../escape.txt", "x")))
	if strings.ContainsAny(got, `/\\`) || filepath.Base(got) != got {
		t.Fatalf("saved name %q escapes the folder", got)
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(root), "escape.txt")); err == nil {
		t.Fatal("a file appeared outside the folder")
	}
}

type brokenBody struct {
	data []byte
	err  error
	read bool
}

func (b *brokenBody) Read(p []byte) (int, error) {
	if !b.read {
		b.read = true
		return copy(p, b.data), nil
	}
	return 0, b.err
}

func partialFiles(t *testing.T, root string) []string {
	t.Helper()
	entries, _ := os.ReadDir(root)
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

func TestBrokenUploadIsRemovedAndOldPartsAreCleaned(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, ".antcloud-old.part"), []byte("old part"), 0o600); err != nil {
		t.Fatal(err)
	}
	f := testFiles(t, root, 1<<30)
	r := httptest.NewRequest("PUT", "http://127.0.0.1:47812/files?name=half.bin", nil)
	r.Header.Set(gamesHeader, "1")
	r.Body = io.NopCloser(&brokenBody{data: []byte("half"), err: errors.New("connection closed")})
	r.ContentLength = 100
	w := serveFiles(f, true, r)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("status %d, body %s", w.Code, w.Body.String())
	}
	if names := partialFiles(t, root); len(names) != 0 {
		t.Fatalf("left behind %v", names)
	}
}

func TestNoRoomIsRefusedBeforeWriting(t *testing.T) {
	root := t.TempDir()
	f := testFiles(t, root, 3)
	w := serveFiles(f, true, putRequest("big.bin", "more than three bytes"))
	if w.Code != http.StatusInsufficientStorage {
		t.Fatalf("status %d, body %s", w.Code, w.Body.String())
	}
	if names := partialFiles(t, root); len(names) != 0 {
		t.Fatalf("left behind %v", names)
	}
}

func TestFilesGateAllowsOnlyTheAppOverTheLink(t *testing.T) {
	root := t.TempDir()
	f := testFiles(t, root, 1<<30)
	const here = "127.0.0.1:47812"
	ask := func(allow bool, method, target, host, header string) int {
		r := httptest.NewRequest(method, "http://"+host+target, strings.NewReader("x"))
		if header != "" {
			r.Header.Set(gamesHeader, header)
		}
		w := serveFiles(f, allow, r)
		return w.Code
	}
	for _, c := range []struct {
		allow          bool
		method, target string
		host, header   string
		want           int
	}{
		{true, "PUT", "/files?name=a.txt", here, "1", 201},
		{true, "PUT", "/files?name=a.txt", here, "", 403},
		{true, "PUT", "/files?name=a.txt", "evil.example:47812", "1", 403},
		{true, "GET", "/files", here, "1", 405},
		{true, "PUT", "/other?name=a.txt", here, "1", 404},
		{false, "PUT", "/files?name=b.txt", here, "1", 403},
	} {
		if got := ask(c.allow, c.method, c.target, c.host, c.header); got != c.want {
			t.Errorf("%s %s host %s header %q allow %v: %d, want %d",
				c.method, c.target, c.host, c.header, c.allow, got, c.want)
		}
	}
}

func TestSeveralUploadsOfTheSameNameAllArrive(t *testing.T) {
	root := t.TempDir()
	f := testFiles(t, root, 1<<30)
	const count = 6
	var wg sync.WaitGroup
	results := make([][2]string, count)
	for i := range count {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			body := "content " + string(rune('A'+i))
			w := serveFiles(f, true, putRequest("same.txt", body))
			var answer struct {
				Name string `json:"name"`
			}
			_ = json.Unmarshal(w.Body.Bytes(), &answer)
			results[i] = [2]string{answer.Name, body}
			if w.Code != http.StatusCreated {
				results[i][0] = ""
			}
		}(i)
	}
	wg.Wait()
	seen := map[string]bool{}
	for _, r := range results {
		if r[0] == "" || seen[r[0]] {
			t.Fatalf("bad or reused name %q", r[0])
		}
		seen[r[0]] = true
		if data, err := os.ReadFile(filepath.Join(root, r[0])); err != nil || string(data) != r[1] {
			t.Fatalf("%s: %q, %v", r[0], data, err)
		}
	}
}

func TestFilesAndDownloadsThroughTheLink(t *testing.T) {
	controlURL := startServer(t, true)
	port := testPort(gamesPort)
	root := t.TempDir()
	files := &Files{
		Root: func() (string, error) { return root, nil },
		Free: func(string) (uint64, error) { return 1 << 30, nil },
		Logf: t.Logf,
	}
	downloads := &Downloads{
		Steam:     func() (string, error) { return "", nil },
		Epic:      func() (string, error) { return "", nil },
		LastInput: func() (time.Duration, error) { return 2 * time.Minute, nil },
		Logf:      t.Logf,
	}
	host := &Link{Mode: modeHost, Dir: t.TempDir(), LocalAddr: cloudAddr, ControlURL: controlURL,
		GamesPort: port, Files: files, Downloads: downloads, Logf: t.Logf}
	runLink(t, host)
	pc := &Link{Mode: modeClient, Dir: t.TempDir(), LocalAddr: pcAddr, ControlURL: controlURL,
		TCP: []int{port}, Logf: t.Logf}
	runLink(t, pc)
	waitState(t, pc, stateConnected, 30*time.Second)

	ask := func(method, target, body string) (int, string, error) {
		r, _ := http.NewRequest(method, "http://"+addr(pcAddr, port)+target, strings.NewReader(body))
		r.Header.Set(gamesHeader, "1")
		c := http.Client{Timeout: 10 * time.Second}
		res, err := c.Do(r)
		if err != nil {
			return 0, "", err
		}
		defer res.Body.Close()
		b, err := io.ReadAll(res.Body)
		return res.StatusCode, string(b), err
	}
	var status int
	var body string
	eventually(t, 15*time.Second, "downloads status", func() (err error) {
		status, body, err = ask("GET", "/downloads", "")
		if err != nil {
			return err
		}
		if status != 200 {
			return errors.New(body)
		}
		return nil
	})
	if !strings.Contains(body, `"steam":"none"`) || !strings.Contains(body, `"lastInputSeconds":120`) {
		t.Fatal(body)
	}
	code, text, err := ask("PUT", "/files?name="+url.QueryEscape("from mac.txt"), "hello there")
	if err != nil || code != http.StatusCreated || !strings.Contains(text, `"from mac.txt"`) {
		t.Fatal(code, text, err)
	}
	data, err := os.ReadFile(filepath.Join(root, "from mac.txt"))
	if err != nil || string(data) != "hello there" {
		t.Fatal(string(data), err)
	}
}

// slowFile sends a small file in pieces, with a pause before each, to a server with short limits.
func slowFile(t *testing.T, root string, pieces int, pause, limit time.Duration) (int, error) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	web := gamesHTTPServer(hostHandler(&Link{Files: testFiles(t, root, 1<<30)},
		func(net.Addr) bool { return true }, port))
	web.ReadTimeout, web.WriteTimeout = limit, limit
	go web.Serve(ln)
	defer web.Close()

	body, send := io.Pipe()
	go func() {
		for i := 0; i < pieces; i++ {
			time.Sleep(pause)
			if _, err := send.Write([]byte("piece")); err != nil {
				return
			}
		}
		send.Close()
	}()
	r, _ := http.NewRequest("PUT", "http://"+ln.Addr().String()+"/files?name=slow.bin", body)
	r.Header.Set(gamesHeader, "1")
	r.ContentLength = int64(pieces * len("piece"))
	answer, err := http.DefaultClient.Do(r)
	if err != nil {
		return 0, err
	}
	answer.Body.Close()
	return answer.StatusCode, nil
}

func TestAFileMayTakeLongerThanTheServersLimits(t *testing.T) {
	root := t.TempDir()
	code, err := slowFile(t, root, 8, 100*time.Millisecond, 250*time.Millisecond)
	if err != nil || code != http.StatusCreated {
		t.Fatalf("status %d, %v", code, err)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "slow.bin")); len(b) != 40 {
		t.Fatalf("saved %d bytes, want 40", len(b))
	}
}

func TestASenderThatStopsInTheMiddleIsCutOff(t *testing.T) {
	before := fileStall
	fileStall = 200 * time.Millisecond
	defer func() { fileStall = before }()
	root := t.TempDir()
	start := time.Now()
	code, err := slowFile(t, root, 2, 1500*time.Millisecond, 5*time.Second)
	if err == nil && code == http.StatusCreated {
		t.Fatal("the file was taken")
	}
	if d := time.Since(start); d > 1400*time.Millisecond {
		t.Fatalf("it took %v", d)
	}
	deadline := time.Now().Add(2 * time.Second)
	for {
		left, _ := os.ReadDir(root)
		if len(left) == 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("left behind: %v", left)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestTheAssistantsPathsAreReachableBesideFilesAndDownloads(t *testing.T) {
	l := &Link{Games: &Library{Logf: t.Logf}, Files: testFiles(t, t.TempDir(), 1<<30)}
	l.Games.PC = newPC(t.TempDir(), t.Logf, l.Games)
	r := httptest.NewRequest("GET", "http://127.0.0.1:47812/pc/about", nil)
	r.Header.Set(gamesHeader, "1")
	w := httptest.NewRecorder()
	hostHandler(l, func(net.Addr) bool { return true }, gamesPort).ServeHTTP(w, r)
	if w.Code == http.StatusNotFound {
		t.Fatal("/pc/about is not reachable")
	}
}

func TestADeliveredFileSurvivesARestartEvenWithAPartName(t *testing.T) {
	root := t.TempDir()
	name := savedName(t, serveFiles(testFiles(t, root, 1000), true, putRequest(".antcloud-notes.part", "keep")))
	savedName(t, serveFiles(testFiles(t, root, 1000), true, putRequest("next.txt", "x")))
	if b, err := os.ReadFile(filepath.Join(root, name)); err != nil || string(b) != "keep" {
		t.Fatalf("%q is gone: %q %v", name, b, err)
	}
}

func TestAFolderThatWorksAgainTakesFilesAgain(t *testing.T) {
	root := filepath.Join(t.TempDir(), "From Mac")
	f := testFiles(t, root, 1000)
	if err := os.WriteFile(root, nil, 0o600); err != nil { // in the way of the folder
		t.Fatal(err)
	}
	if w := serveFiles(f, true, putRequest("a.txt", "x")); w.Code != http.StatusInternalServerError {
		t.Fatalf("status %d", w.Code)
	}
	os.Remove(root)
	savedName(t, serveFiles(f, true, putRequest("a.txt", "x")))
	os.RemoveAll(root)
	savedName(t, serveFiles(f, true, putRequest("a.txt", "x")))
}

func TestAFullDiskIsNamedAtTheLastStepAndTheLogHasNoNames(t *testing.T) {
	var log []string
	f := testFiles(t, t.TempDir(), 1000)
	f.Logf = func(s string, a ...any) { log = append(log, fmt.Sprintf(s, a...)) }
	f.LinkFile = func(from, to string) error {
		return &os.LinkError{Op: "link", Old: from, New: to, Err: syscall.ENOSPC}
	}
	w := serveFiles(f, true, putRequest("Family secret.txt", "x"))
	if w.Code != http.StatusInsufficientStorage || !strings.Contains(w.Body.String(), "noRoom") {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
	broken := putRequest("Family secret.txt", "short")
	broken.ContentLength = 50
	serveFiles(f, true, broken)
	all := strings.Join(log, "\n")
	if len(log) != 2 || strings.Contains(all, "secret") || strings.Contains(all, "part") {
		t.Fatalf("log: %s", all)
	}
}
