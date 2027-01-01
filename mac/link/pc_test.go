package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

var pcTestKey = strings.Repeat("aB3-_", 8)

type pcCalls struct {
	asked       []string
	askedPaired []bool
	answer      bool
	apps        []App
	appErr      error
	appScans    int
	games       []Game
	windows     []Window
	openedApps  []App
	shown       []Window
	placed      []Window
	placedWhere []string
	placeState  string
	placeErr    error
	folders     []string
	opens       []string
	gameOpens   []string
	volumes     []int
	mutes       []bool
	darks       []bool
	controls    ControlView
	ctrlErr     error
	ctrlFunc    func() (ControlView, error)
	logs        []string
}

func (c *pcCalls) reset() {
	c.asked = nil
	c.askedPaired = nil
	c.openedApps = nil
	c.shown = nil
	c.placed = nil
	c.placedWhere = nil
	c.folders = nil
	c.opens = nil
	c.gameOpens = nil
	c.volumes = nil
	c.mutes = nil
	c.darks = nil
	c.logs = nil
	c.appScans = 0
}

func (c *pcCalls) quiet() bool {
	return len(c.asked) == 0 && len(c.openedApps) == 0 && len(c.shown) == 0 &&
		len(c.placed) == 0 && len(c.folders) == 0 && len(c.opens) == 0 && len(c.gameOpens) == 0 &&
		len(c.volumes) == 0 && len(c.mutes) == 0 && len(c.darks) == 0
}

type pcFixture struct {
	pc    *PC
	lib   *Library
	h     http.Handler
	dir   string
	root  string
	allow bool
}

func pcWriteFile(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func newPCFixture(t *testing.T, calls *pcCalls) *pcFixture {
	t.Helper()
	if calls.apps == nil && calls.appErr == nil {
		calls.apps = []App{
			{Name: "Steam", id: "steam-app"},
			{Name: "Antcloud Agent", id: "vendor-1"},
			{Name: "Apollo Helper", id: "vendor-2"},
			{Name: "Sunshine Host", id: "vendor-3"},
			{Name: "VMAuth Service", id: "vendor-4"},
		}
	}
	if calls.windows == nil {
		calls.windows = []Window{
			{Title: "Antcloud Link", handle: 99},
			{Title: "Steam", handle: 42},
			{Title: "Vega Pilot", handle: 43},
			{Title: "Apollo", handle: 98},
			{Title: "Sunshine", handle: 97},
			{Title: "VMAuth", handle: 96},
		}
	}
	if calls.games == nil {
		calls.games = []Game{{ID: "steam:730", Name: "Counter-Strike 2", open: "steam://rungameid/730"}}
	}
	dir, root := t.TempDir(), t.TempDir()
	pcWriteFile(t, filepath.Join(root, "Documents", "beta.txt"), "b")
	pcWriteFile(t, filepath.Join(root, "Documents", "alpha.txt"), "a")
	if err := os.MkdirAll(filepath.Join(root, "Documents", "sub"), 0o755); err != nil {
		t.Fatal(err)
	}
	f := &pcFixture{dir: dir, root: root, allow: true}
	p := &PC{
		later: func(f func()) { f() },
		Ask: func(name string, alreadyPaired bool) bool {
			calls.asked = append(calls.asked, name)
			calls.askedPaired = append(calls.askedPaired, alreadyPaired)
			return calls.answer
		},
		Apps: func() ([]App, error) {
			calls.appScans++
			if calls.appErr != nil {
				return nil, calls.appErr
			}
			return append([]App(nil), calls.apps...), nil
		},
		OpenApp: func(a App) error {
			calls.openedApps = append(calls.openedApps, a)
			return nil
		},
		Windows: func() []Window { return append([]Window(nil), calls.windows...) },
		Show: func(w Window) error {
			calls.shown = append(calls.shown, w)
			return nil
		},
		Place: func(w Window, where string) (string, error) {
			calls.placed = append(calls.placed, w)
			calls.placedWhere = append(calls.placedWhere, where)
			if calls.placeErr != nil {
				return "", calls.placeErr
			}
			if calls.placeState != "" {
				return calls.placeState, nil
			}
			return "left", nil
		},
		Folder: func(name string) (string, error) {
			calls.folders = append(calls.folders, name)
			for _, f := range pcFolders {
				if f == name {
					return filepath.Join(root, name), nil
				}
			}
			return "", errors.New("unknown folder")
		},
		Open: func(target string) error {
			calls.opens = append(calls.opens, target)
			return nil
		},
		Volume: func() (int, bool, error) { return 60, false, nil },
		SetVolume: func(v int) error {
			calls.volumes = append(calls.volumes, v)
			return nil
		},
		Mute: func(on bool) error {
			calls.mutes = append(calls.mutes, on)
			return nil
		},
		Dark: func(on bool) error {
			calls.darks = append(calls.darks, on)
			return nil
		},
		Controls: func(context.Context) (ControlView, error) {
			if calls.ctrlFunc != nil {
				return calls.ctrlFunc()
			}
			return calls.controls, calls.ctrlErr
		},
		Dir:  dir,
		Logf: func(format string, args ...any) { calls.logs = append(calls.logs, fmt.Sprintf(format, args...)) },
	}
	f.lib = &Library{
		Find: func() []Game { return append([]Game(nil), calls.games...) },
		Open: func(target string) error {
			calls.gameOpens = append(calls.gameOpens, target)
			return nil
		},
		Logf: func(string, ...any) {},
		PC:   p,
	}
	p.Games = f.lib
	f.pc = p
	f.h = f.lib.Handler(func(net.Addr) bool { return f.allow })
	return f
}

func pcReq(h http.Handler, method, path, key, body string) (int, map[string]any) {
	var r *http.Request
	if body == "" {
		r = httptest.NewRequest(method, "http://127.0.0.1:47812"+path, nil)
	} else {
		r = httptest.NewRequest(method, "http://127.0.0.1:47812"+path, strings.NewReader(body))
	}
	r.Header.Set(gamesHeader, "1")
	if key != "" {
		r.Header.Set(pcKeyHeader, key)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	var out map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &out)
	return w.Code, out
}

func pcBody(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

func pcPairReq(h http.Handler, key, name string) (int, map[string]any) {
	return pcReq(h, "POST", "/pc/pair", "", pcBody(map[string]any{"key": key, "name": name}))
}

func pcStrings(v any) []string {
	arr, _ := v.([]any)
	out := make([]string, 0, len(arr))
	for _, x := range arr {
		s, _ := x.(string)
		out = append(out, s)
	}
	return out
}

func pcCheckStrings(t *testing.T, what string, got []string, want ...string) {
	t.Helper()
	if len(got) != len(want) || strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("%s = %q, want %q", what, got, want)
	}
}

func TestPCLinkChecksProtectPcRoutes(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	const here = "127.0.0.1:47812"
	ask := func(method, path, host, header, key string) int {
		r := httptest.NewRequest(method, "http://"+host+path, strings.NewReader(`{}`))
		if header != "" {
			r.Header.Set(gamesHeader, header)
		}
		if key != "" {
			r.Header.Set(pcKeyHeader, key)
		}
		w := httptest.NewRecorder()
		f.h.ServeHTTP(w, r)
		return w.Code
	}
	for _, c := range []struct {
		name, method, path, host, header, key string
		want                                  int
	}{
		{"about needs header", "GET", "/pc/about", here, "", "", 403},
		{"about wrong host", "GET", "/pc/about", "evil.example:47812", "1", "", 403},
		{"pair needs header", "POST", "/pc/pair", here, "", "", 403},
		{"lists needs header", "GET", "/pc/lists", here, "", pcTestKey, 403},
		{"controls needs header", "GET", "/pc/controls", here, "", pcTestKey, 403},
		{"do needs header", "POST", "/pc/do", here, "", pcTestKey, 403},
		{"lists wrong host", "GET", "/pc/lists", "evil.example:47812", "1", pcTestKey, 403},
		{"controls wrong host", "GET", "/pc/controls", "evil.example:47812", "1", pcTestKey, 403},
		{"options blocked", "OPTIONS", "/pc/do", here, "", pcTestKey, 403},
	} {
		if got := ask(c.method, c.path, c.host, c.header, c.key); got != c.want {
			t.Errorf("%s: %d, want %d", c.name, got, c.want)
		}
	}
	f.allow = false
	for _, c := range []struct{ method, path string }{{"GET", "/pc/about"}, {"GET", "/pc/lists"}, {"GET", "/pc/controls"}, {"POST", "/pc/do"}} {
		if got := ask(c.method, c.path, here, "1", pcTestKey); got != 403 {
			t.Errorf("another user on %s %s: %d, want 403", c.method, c.path, got)
		}
	}
}

func TestPCAboutKeyAndLists(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)

	code, out := pcReq(f.h, "GET", "/pc/about", "", "")
	if code != 200 || out["version"] != float64(2) || out["paired"] != false {
		t.Fatalf("about before pairing: %d %v", code, out)
	}
	pcCheckStrings(t, "can", pcStrings(out["can"]), "files", "fields", "taskbar", "news", "send_to_mac", "outbox")
	if _, ok := out["windows"]; ok {
		t.Fatal("about without key showed windows")
	}
	if _, ok := out["volume"]; ok {
		t.Fatal("about without key showed volume")
	}

	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}

	for _, key := range []string{"", strings.Repeat("z", 40)} {
		code, out = pcReq(f.h, "GET", "/pc/about", key, "")
		if code != 200 || out["paired"] != true {
			t.Fatalf("about key %q: %d %v", key, code, out)
		}
		if _, ok := out["windows"]; ok {
			t.Fatalf("about key %q showed windows", key)
		}
	}

	code, out = pcReq(f.h, "GET", "/pc/about", pcTestKey, "")
	if code != 200 || out["paired"] != true || out["windows"] != "Steam" ||
		out["volume"] != float64(60) || out["muted"] != false || out["place_window"] != true {
		t.Fatalf("about with key: %d %v", code, out)
	}

	for _, c := range []struct{ method, path, key string }{
		{"GET", "/pc/lists", ""},
		{"GET", "/pc/lists", strings.Repeat("z", 40)},
		{"GET", "/pc/controls", ""},
		{"GET", "/pc/controls", strings.Repeat("z", 40)},
		{"GET", "/pc/news", ""},
		{"GET", "/pc/news", strings.Repeat("z", 40)},
		{"POST", "/pc/do", ""},
		{"POST", "/pc/do", strings.Repeat("z", 40)},
	} {
		calls.reset()
		code, _ := pcReq(f.h, c.method, c.path, c.key, pcBody(map[string]any{"act": "mute", "on": true}))
		if code != 401 {
			t.Errorf("%s %s with key %q: %d, want 401", c.method, c.path, c.key, code)
		}
		if !calls.quiet() {
			t.Errorf("%s %s with a bad key did something", c.method, c.path)
		}
	}

	code, out = pcReq(f.h, "GET", "/pc/lists", pcTestKey, "")
	if code != 200 {
		t.Fatalf("lists: %d", code)
	}
	pcCheckStrings(t, "apps", pcStrings(out["apps"]), "Steam")
	pcCheckStrings(t, "games", pcStrings(out["games"]), "Counter-Strike 2")
	pcCheckStrings(t, "windows", pcStrings(out["windows"]), "Steam", "Vega Pilot")
	pcCheckStrings(t, "folders", pcStrings(out["folders"]), pcFolders...)
}

func TestPCPairQuestions(t *testing.T) {
	t.Run("bad keys", func(t *testing.T) {
		var calls pcCalls
		f := newPCFixture(t, &calls)
		calls.answer = true
		for _, key := range []string{
			"",
			strings.Repeat("a", 31),
			strings.Repeat("a", 129),
			strings.Repeat("a", 32) + "!",
			strings.Repeat("a", 32) + " ",
			strings.Repeat("a", 32) + "\n",
			strings.Repeat("é", 40),
		} {
			code, out := pcPairReq(f.h, key, "Mac")
			if code != 400 {
				t.Errorf("key %q: %d, want 400", key, code)
			}
			if s, _ := out["say"].(string); s == "" {
				t.Errorf("key %q: no message", key)
			}
		}
		over := `{"key":"` + pcTestKey + `","name":"` + strings.Repeat("x", 5000) + `"}`
		if code, _ := pcReq(f.h, "POST", "/pc/pair", "", over); code != 400 {
			t.Errorf("over 4 KB pair: %d, want 400", code)
		}
		if len(calls.asked) != 0 {
			t.Fatalf("asked %d times for bad requests", len(calls.asked))
		}
		if _, err := os.Stat(filepath.Join(f.dir, "pc-key")); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("key file exists before a yes: %v", err)
		}
	})

	t.Run("yes saves only the hash", func(t *testing.T) {
		var calls pcCalls
		f := newPCFixture(t, &calls)
		calls.answer = true
		name := "A\nB\x00" + strings.Repeat("x", 50)
		code, out := pcPairReq(f.h, pcTestKey, name)
		if code != 200 || out["paired"] != true {
			t.Fatalf("pair yes: %d %v", code, out)
		}
		wantName := "AB" + strings.Repeat("x", 38)
		if len(calls.asked) != 1 || calls.asked[0] != wantName {
			t.Fatalf("asked %q, want %q", calls.asked, wantName)
		}
		if len(calls.askedPaired) != 1 || calls.askedPaired[0] {
			t.Fatalf("first question was told already paired: %v", calls.askedPaired)
		}
		path := filepath.Join(f.dir, "pc-key")
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		sum := sha256.Sum256([]byte(pcTestKey))
		if string(raw) != hex.EncodeToString(sum[:]) {
			t.Fatalf("pc-key holds %q", raw)
		}
		if strings.Contains(string(raw), pcTestKey) {
			t.Fatal("pc-key holds the key itself")
		}
		if _, err := os.Stat(path + ".tmp"); !errors.Is(err, os.ErrNotExist) {
			t.Fatal("temporary key file stayed behind")
		}
		if runtime.GOOS != "windows" {
			fi, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			if fi.Mode().Perm() != 0o600 {
				t.Fatalf("pc-key mode %o, want 0600", fi.Mode().Perm())
			}
		}

		second := strings.Repeat("Z9_", 12)
		if code, _ := pcPairReq(f.h, second, "Mac again"); code != 200 {
			t.Fatalf("pair again: %d", code)
		}
		raw, err = os.ReadFile(path)
		sum = sha256.Sum256([]byte(second))
		if err != nil || string(raw) != hex.EncodeToString(sum[:]) {
			t.Fatalf("pc-key after second yes: %q %v", raw, err)
		}
		if len(calls.asked) != 2 {
			t.Fatalf("asked %d times", len(calls.asked))
		}
		if len(calls.askedPaired) != 2 || calls.askedPaired[1] != true {
			t.Fatalf("second question was not told already paired: %v", calls.askedPaired)
		}
	})

	t.Run("no and thirty seconds", func(t *testing.T) {
		var calls pcCalls
		f := newPCFixture(t, &calls)
		now := time.Unix(1700000000, 0)
		f.pc.now = func() time.Time { return now }
		calls.answer = false
		if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 403 {
			t.Fatalf("pair no: %d, want 403", code)
		}
		again := strings.Repeat("Z9_", 12)
		if code, _ := pcPairReq(f.h, again, "Mac"); code != 429 {
			t.Fatalf("pair right after no: %d, want 429", code)
		}
		now = now.Add(29 * time.Second)
		if code, _ := pcPairReq(f.h, again, "Mac"); code != 429 {
			t.Fatalf("pair 29 s after no: %d, want 429", code)
		}
		if len(calls.asked) != 1 {
			t.Fatalf("asked %d times during the quiet period", len(calls.asked))
		}
		now = now.Add(2 * time.Second)
		calls.answer = true
		code, out := pcPairReq(f.h, again, "Mac")
		if code != 200 || out["paired"] != true || len(calls.asked) != 2 {
			t.Fatalf("pair 31 s after no: %d %v, asked %d", code, out, len(calls.asked))
		}
	})

	t.Run("one question at a time", func(t *testing.T) {
		var calls pcCalls
		f := newPCFixture(t, &calls)
		started, release := make(chan struct{}), make(chan struct{})
		var startOnce, releaseOnce sync.Once
		var asks atomic.Int32
		unblock := func() { releaseOnce.Do(func() { close(release) }) }
		defer unblock()
		f.pc.Ask = func(string, bool) bool {
			asks.Add(1)
			startOnce.Do(func() { close(started) })
			<-release
			return true
		}
		first := make(chan int, 1)
		go func() {
			code, _ := pcPairReq(f.h, pcTestKey, "Mac")
			first <- code
		}()
		select {
		case <-started:
		case <-time.After(5 * time.Second):
			t.Fatal("the first question never started")
		}
		code, _ := pcPairReq(f.h, strings.Repeat("Z9_", 12), "Second Mac")
		if code != 409 {
			t.Fatalf("second question: %d, want 409", code)
		}
		if asks.Load() != 1 {
			t.Fatalf("asked %d times, want 1", asks.Load())
		}
		unblock()
		select {
		case got := <-first:
			if got != 200 {
				t.Fatalf("first question: %d, want 200", got)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("the first question did not finish")
		}
	})
}

func TestPCPairQuestionTimeLimit(t *testing.T) {
	t.Run("no answer is a no and frees the slot", func(t *testing.T) {
		var calls pcCalls
		f := newPCFixture(t, &calls)
		now := time.Unix(1700000000, 0)
		f.pc.now = func() time.Time { return now }
		f.pc.pairWait = 40 * time.Millisecond
		release := make(chan struct{})
		started := make(chan struct{})
		var once sync.Once
		f.pc.Ask = func(string, bool) bool {
			once.Do(func() { close(started) })
			<-release
			return true
		}
		defer close(release)
		first := make(chan int, 1)
		go func() {
			code, _ := pcPairReq(f.h, pcTestKey, "Mac")
			first <- code
		}()
		<-started
		if code, _ := pcPairReq(f.h, strings.Repeat("Z9_", 12), "Second"); code != 409 {
			t.Fatalf("second question while the first is open: %d, want 409", code)
		}
		select {
		case code := <-first:
			if code != 403 {
				t.Fatalf("unanswered question: %d, want 403", code)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("the unanswered question never ended")
		}
		if _, err := os.Stat(filepath.Join(f.dir, "pc-key")); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("a key was saved after an unanswered question: %v", err)
		}
		// After the quiet time, the next pairing works.
		now = now.Add(pcPairQuiet + time.Second)
		f.pc.Ask = func(string, bool) bool { return true }
		code, out := pcPairReq(f.h, strings.Repeat("Z9_", 12), "Second")
		if code != 200 || out["paired"] != true {
			t.Fatalf("next pairing: %d %v", code, out)
		}
	})

	t.Run("a cancelled request closes its question", func(t *testing.T) {
		var calls pcCalls
		f := newPCFixture(t, &calls)
		now := time.Unix(1700000000, 0)
		f.pc.now = func() time.Time { return now }
		started := make(chan struct{})
		closed := make(chan struct{})
		f.pc.AskCtx = func(ctx context.Context, _ string, _ bool) bool {
			close(started)
			<-ctx.Done()
			close(closed)
			return false
		}
		ctx, cancel := context.WithCancel(context.Background())
		served := make(chan struct{})
		go func() {
			defer close(served)
			r := httptest.NewRequest("POST", "http://127.0.0.1:47812/pc/pair",
				strings.NewReader(pcBody(map[string]any{"key": pcTestKey, "name": "Mac"}))).WithContext(ctx)
			r.Header.Set(gamesHeader, "1")
			f.h.ServeHTTP(httptest.NewRecorder(), r)
		}()
		select {
		case <-started:
		case <-time.After(3 * time.Second):
			t.Fatal("the question never started")
		}
		cancel()
		select {
		case <-closed:
		case <-time.After(3 * time.Second):
			t.Fatal("the question did not see the cancel")
		}
		select {
		case <-served:
		case <-time.After(3 * time.Second):
			t.Fatal("the cancelled pairing did not finish")
		}
		now = now.Add(pcPairQuiet + time.Second)
		f.pc.AskCtx = nil
		f.pc.Ask = func(string, bool) bool { return true }
		code, out := pcPairReq(f.h, pcTestKey, "Mac")
		if code != 200 || out["paired"] != true {
			t.Fatalf("pairing after a cancelled question: %d %v", code, out)
		}
	})
}

func TestPCActs(t *testing.T) {
	for _, c := range []struct {
		name   string
		body   string
		want   int
		say    string
		sayHas []string
		check  func(t *testing.T, c *pcCalls, f *pcFixture)
	}{
		{
			name: "open_app",
			body: pcBody(map[string]any{"act": "open_app", "name": "Steam"}),
			want: 200, say: "Opened Steam.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.openedApps) != 1 || c.openedApps[0] != (App{Name: "Steam", id: "steam-app"}) {
					t.Fatalf("opened apps %+v", c.openedApps)
				}
				pcCheckStrings(t, "logs", c.logs, "pc open_app")
			},
		},
		{
			name: "open_game",
			body: pcBody(map[string]any{"act": "open_game", "name": "Counter-Strike 2"}),
			want: 200, say: "Opened Counter-Strike 2.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				pcCheckStrings(t, "opened games", c.gameOpens, "steam://rungameid/730")
				pcCheckStrings(t, "logs", c.logs, "pc open_game")
			},
		},
		{
			name: "show_window",
			body: pcBody(map[string]any{"act": "show_window", "name": "vega"}),
			want: 200, say: "Showed Vega Pilot.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.shown) != 1 || c.shown[0] != (Window{Title: "Vega Pilot", handle: 43}) {
					t.Fatalf("shown windows %+v", c.shown)
				}
				pcCheckStrings(t, "logs", c.logs, "pc show_window")
			},
		},
		{
			name: "open_folder",
			body: pcBody(map[string]any{"act": "open_folder", "name": "Downloads"}),
			want: 200, say: "Opened Downloads.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				pcCheckStrings(t, "folders asked", c.folders, "Downloads")
				pcCheckStrings(t, "opened paths", c.opens, filepath.Join(f.root, "Downloads"))
				pcCheckStrings(t, "logs", c.logs, "pc open_folder Downloads")
			},
		},
		{
			name: "list_folder",
			body: pcBody(map[string]any{"act": "list_folder", "name": "Documents"}),
			want: 200, say: "Documents: alpha.txt, beta.txt, sub/",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				pcCheckStrings(t, "folders asked", c.folders, "Documents")
				if len(c.opens) != 0 {
					t.Fatalf("list_folder opened %q", c.opens)
				}
				pcCheckStrings(t, "logs", c.logs, "pc list_folder Documents")
			},
		},
		{
			name: "open_setting",
			body: pcBody(map[string]any{"act": "open_setting", "page": "display-advanced"}),
			want: 200, say: "Opened Windows Settings: display-advanced.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				pcCheckStrings(t, "opens", c.opens, "ms-settings:display-advanced")
				pcCheckStrings(t, "logs", c.logs, "pc open_setting display-advanced")
			},
		},
		{
			name: "open_web",
			body: pcBody(map[string]any{"act": "open_web", "url": "https://example.com/a?b=1"}),
			want: 200, say: "Opened the web page.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				pcCheckStrings(t, "opens", c.opens, "https://example.com/a?b=1")
				pcCheckStrings(t, "logs", c.logs, "pc open_web")
			},
		},
		{
			name: "set_volume",
			body: pcBody(map[string]any{"act": "set_volume", "percent": 37}),
			want: 200, say: "Volume set to 37%.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.volumes) != 1 || c.volumes[0] != 37 {
					t.Fatalf("volumes %v", c.volumes)
				}
				pcCheckStrings(t, "logs", c.logs, "pc set_volume")
			},
		},
		{
			name: "volume zero",
			body: pcBody(map[string]any{"act": "set_volume", "percent": 0}),
			want: 200, say: "Volume set to 0%.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.volumes) != 1 || c.volumes[0] != 0 {
					t.Fatalf("volumes %v", c.volumes)
				}
			},
		},
		{
			name: "volume full",
			body: pcBody(map[string]any{"act": "set_volume", "percent": 100}),
			want: 200, say: "Volume set to 100%.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.volumes) != 1 || c.volumes[0] != 100 {
					t.Fatalf("volumes %v", c.volumes)
				}
			},
		},
		{
			name: "mute on",
			body: pcBody(map[string]any{"act": "mute", "on": true}),
			want: 200, say: "Muted.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.mutes) != 1 || c.mutes[0] != true {
					t.Fatalf("mutes %v", c.mutes)
				}
				pcCheckStrings(t, "logs", c.logs, "pc mute")
			},
		},
		{
			name: "mute off",
			body: pcBody(map[string]any{"act": "mute", "on": false}),
			want: 200, say: "Unmuted.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.mutes) != 1 || c.mutes[0] != false {
					t.Fatalf("mutes %v", c.mutes)
				}
			},
		},
		{
			name: "dark on",
			body: pcBody(map[string]any{"act": "dark_mode", "on": true}),
			want: 200, say: "Dark mode is on.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.darks) != 1 || c.darks[0] != true {
					t.Fatalf("darks %v", c.darks)
				}
				pcCheckStrings(t, "logs", c.logs, "pc dark_mode")
			},
		},
		{
			name: "dark off",
			body: pcBody(map[string]any{"act": "dark_mode", "on": false}),
			want: 200, say: "Dark mode is off.",
			check: func(t *testing.T, c *pcCalls, f *pcFixture) {
				if len(c.darks) != 1 || c.darks[0] != false {
					t.Fatalf("darks %v", c.darks)
				}
			},
		},
	} {
		t.Run(c.name, func(t *testing.T) {
			var calls pcCalls
			f := newPCFixture(t, &calls)
			calls.answer = true
			if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
				t.Fatal("pair:", code)
			}
			calls.reset()
			code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, c.body)
			if code != c.want {
				t.Fatalf("code %d, want %d (%v)", code, c.want, out)
			}
			say, _ := out["say"].(string)
			if c.say != "" && say != c.say {
				t.Fatalf("say %q, want %q", say, c.say)
			}
			for _, part := range c.sayHas {
				if !strings.Contains(say, part) {
					t.Fatalf("say %q does not hold %q", say, part)
				}
			}
			c.check(t, &calls, f)
		})
	}
}

func TestPCVendorNames(t *testing.T) {
	for _, name := range []string{"Antcloud Link", "Apollo Helper", "Sunshine Host", "VMAuth", "vmauth service", `C:\Apps\VMAuth\run.exe`} {
		if !pcVendor(name) {
			t.Errorf("%q was not treated as a vendor program", name)
		}
	}
	for _, name := range []string{"Steam", "Vega Pilot", "Notepad"} {
		if pcVendor(name) {
			t.Errorf("%q was treated as a vendor program", name)
		}
	}
}

func TestPCRefusesBadActs(t *testing.T) {
	longURL := "https://example.com/" + strings.Repeat("a", 1981)
	tests := []struct {
		name string
		body string
		want int
	}{
		{"page ..", pcBody(map[string]any{"act": "open_setting", "page": "../x"}), 400},
		{"page colon", pcBody(map[string]any{"act": "open_setting", "page": "a:b"}), 400},
		{"page empty", pcBody(map[string]any{"act": "open_setting", "page": ""}), 400},
		{"page uppercase", pcBody(map[string]any{"act": "open_setting", "page": "Display"}), 400},
		{"page long", pcBody(map[string]any{"act": "open_setting", "page": strings.Repeat("a", 61)}), 400},
		{"file url", pcBody(map[string]any{"act": "open_web", "url": "file:///etc/passwd"}), 400},
		{"javascript url", pcBody(map[string]any{"act": "open_web", "url": "javascript:alert(1)"}), 400},
		{"ftp url", pcBody(map[string]any{"act": "open_web", "url": "ftp://example.com/"}), 400},
		{"url with user and pass", pcBody(map[string]any{"act": "open_web", "url": "https://user:pass@example.com/"}), 400},
		{"url with user", pcBody(map[string]any{"act": "open_web", "url": "https://user@example.com/"}), 400},
		{"url without host", pcBody(map[string]any{"act": "open_web", "url": "http:///path"}), 400},
		{"url too long", pcBody(map[string]any{"act": "open_web", "url": longURL}), 400},
		{"percent over", pcBody(map[string]any{"act": "set_volume", "percent": 101}), 400},
		{"percent under", pcBody(map[string]any{"act": "set_volume", "percent": -1}), 400},
		{"percent missing", pcBody(map[string]any{"act": "set_volume"}), 400},
		{"mute missing", pcBody(map[string]any{"act": "mute"}), 400},
		{"dark missing", pcBody(map[string]any{"act": "dark_mode"}), 400},
		{"unknown folder", pcBody(map[string]any{"act": "open_folder", "name": "Secret"}), 404},
		{"list unknown folder", pcBody(map[string]any{"act": "list_folder", "name": "Secret"}), 404},
		{"unknown act", pcBody(map[string]any{"act": "run_command", "cmd": "calc"}), 400},
		{"empty app name", pcBody(map[string]any{"act": "open_app", "name": ""}), 404},
		{"vendor antcloud app", pcBody(map[string]any{"act": "open_app", "name": "Antcloud Agent"}), 404},
		{"vendor apollo app", pcBody(map[string]any{"act": "open_app", "name": "Apollo Helper"}), 404},
		{"vendor sunshine app", pcBody(map[string]any{"act": "open_app", "name": "Sunshine Host"}), 404},
		{"vendor vmauth app", pcBody(map[string]any{"act": "open_app", "name": "VMAuth Service"}), 404},
		{"vendor antcloud window", pcBody(map[string]any{"act": "show_window", "name": "Antcloud Link"}), 404},
		{"vendor apollo window", pcBody(map[string]any{"act": "show_window", "name": "Apollo"}), 404},
		{"vendor vmauth window", pcBody(map[string]any{"act": "show_window", "name": "VMAuth"}), 404},
		{"place unknown where", pcBody(map[string]any{"act": "place_window", "name": "Vega Pilot", "where": "diagonal"}), 400},
		{"place missing where", pcBody(map[string]any{"act": "place_window", "name": "Vega Pilot"}), 400},
		{"place unknown window", pcBody(map[string]any{"act": "place_window", "name": "Nope", "where": "left"}), 404},
		{"place vendor antcloud", pcBody(map[string]any{"act": "place_window", "name": "Antcloud Link", "where": "left"}), 404},
		{"place vendor apollo", pcBody(map[string]any{"act": "place_window", "name": "Apollo", "where": "left"}), 404},
		{"place vendor sunshine", pcBody(map[string]any{"act": "place_window", "name": "Sunshine", "where": "left"}), 404},
		{"place vendor vmauth", pcBody(map[string]any{"act": "place_window", "name": "VMAuth", "where": "left"}), 404},
		{"bad json", `{`, 400},
		{"over 4 KB", `{"act":"mute","on":true,"pad":"` + strings.Repeat("x", 5000) + `"}`, 400},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			var calls pcCalls
			f := newPCFixture(t, &calls)
			calls.answer = true
			if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
				t.Fatal("pair:", code)
			}
			calls.reset()
			code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, tc.body)
			if code != tc.want {
				t.Fatalf("code %d, want %d (%v)", code, tc.want, out)
			}
			if say, _ := out["say"].(string); say == "" {
				t.Fatalf("no message in %v", out)
			}
			if !calls.quiet() {
				t.Fatalf("a refused request still acted: %+v", calls)
			}
		})
	}
}

func TestPCPlaceArithmetic(t *testing.T) {
	odd := pcRect{left: 0, top: 0, right: 101, bottom: 41}
	left, ok := pcPlaceRect(odd, "left", pcBorders{})
	if !ok {
		t.Fatal("left not accepted")
	}
	right, ok := pcPlaceRect(odd, "right", pcBorders{})
	if !ok {
		t.Fatal("right not accepted")
	}
	if left.right != right.left {
		t.Fatalf("odd halves leave a gap or overlap: left %+v right %+v", left, right)
	}
	if left.left != odd.left || right.right != odd.right || left.top != odd.top || left.bottom != odd.bottom ||
		right.top != odd.top || right.bottom != odd.bottom {
		t.Fatalf("halves do not fill the work area: %+v %+v", left, right)
	}
	if got := (left.right - left.left) + (right.right - right.left); got != odd.right-odd.left {
		t.Fatalf("half widths sum to %d, want %d", got, odd.right-odd.left)
	}
	tl, _ := pcPlaceRect(odd, "top_left", pcBorders{})
	tr, _ := pcPlaceRect(odd, "top_right", pcBorders{})
	bl, _ := pcPlaceRect(odd, "bottom_left", pcBorders{})
	br, _ := pcPlaceRect(odd, "bottom_right", pcBorders{})
	if tl.right != tr.left || bl.right != br.left || tl.bottom != bl.top || tr.bottom != br.top {
		t.Fatalf("odd quarters leave a gap or overlap: %+v %+v %+v %+v", tl, tr, bl, br)
	}
	if tl.left != odd.left || tr.right != odd.right || bl.left != odd.left || br.right != odd.right ||
		tl.top != odd.top || bl.bottom != odd.bottom || tr.top != odd.top || br.bottom != odd.bottom {
		t.Fatalf("quarters do not fill the work area: %+v %+v %+v %+v", tl, tr, bl, br)
	}

	// A second monitor, with the taskbar on its left.
	second := pcRect{left: 60, top: 30, right: 1980, bottom: 1080}
	half, ok := pcPlaceRect(second, "left", pcBorders{})
	if !ok || half != (pcRect{left: 60, top: 30, right: 1020, bottom: 1080}) {
		t.Fatalf("left on the second monitor: %+v %v", half, ok)
	}
	quarter, ok := pcPlaceRect(second, "bottom_right", pcBorders{})
	if !ok || quarter != (pcRect{left: 1020, top: 555, right: 1980, bottom: 1080}) {
		t.Fatalf("bottom right on the second monitor: %+v %v", quarter, ok)
	}

	// Invisible borders of 7 pixels on each side.
	borders := pcBorders{Left: 7, Top: 7, Right: 7, Bottom: 7}
	work := pcRect{left: 0, top: 0, right: 1920, bottom: 1080}
	corrected, ok := pcPlaceRect(work, "left", borders)
	if !ok {
		t.Fatal("bordered left not accepted")
	}
	want := pcRect{left: -7, top: -7, right: 967, bottom: 1087}
	if corrected != want {
		t.Fatalf("border correction: %+v, want %+v", corrected, want)
	}
	if _, ok := pcPlaceRect(work, "everywhere", pcBorders{}); ok {
		t.Fatal("unknown place accepted")
	}
}

func TestPCWindowState(t *testing.T) {
	work := pcRect{left: 60, top: 30, right: 1980, bottom: 1080}
	cases := []struct {
		name string
		rect pcRect
		want string
	}{
		{"full", work, "full"},
		{"full within tolerance", pcRect{left: 65, top: 35, right: 1975, bottom: 1075}, "full"},
		{"left half", pcRect{left: 60, top: 30, right: 1020, bottom: 1080}, "left"},
		{"right half", pcRect{left: 1020, top: 30, right: 1980, bottom: 1080}, "right"},
		{"top left", pcRect{left: 60, top: 30, right: 1020, bottom: 555}, "top_left"},
		{"top right", pcRect{left: 1020, top: 30, right: 1980, bottom: 555}, "top_right"},
		{"bottom left", pcRect{left: 60, top: 555, right: 1020, bottom: 1080}, "bottom_left"},
		{"bottom right", pcRect{left: 1020, top: 555, right: 1980, bottom: 1080}, "bottom_right"},
		{"normal", pcRect{left: 300, top: 200, right: 900, bottom: 700}, "normal"},
		{"left off by tolerance", pcRect{left: 60, top: 30, right: 1032, bottom: 1080}, "left"},
		{"left off by more than tolerance", pcRect{left: 60, top: 30, right: 1033, bottom: 1080}, "normal"},
		{"minimized", pcRect{left: -32000, top: -32000, right: -31840, bottom: -31960}, "minimized"},
	}
	for _, c := range cases {
		if got := pcWindowState(c.rect, work); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
	leftScreen := pcRect{left: -1920, top: 0, right: 0, bottom: 1000}
	if got := pcWindowState(pcRect{left: -32000, top: -32000, right: -31840, bottom: -31960}, leftScreen); got != "minimized" {
		t.Errorf("minimized on the left screen: %q", got)
	}
}

func TestPCPlaceWindowCommand(t *testing.T) {
	paired := func(t *testing.T, calls *pcCalls) *pcFixture {
		t.Helper()
		f := newPCFixture(t, calls)
		calls.answer = true
		if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
			t.Fatal("pair:", code)
		}
		calls.reset()
		return f
	}

	t.Run("good reports what Windows read back", func(t *testing.T) {
		var calls pcCalls
		calls.placeState = "right"
		f := paired(t, &calls)
		code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey,
			pcBody(map[string]any{"act": "place_window", "name": "vega", "where": "left"}))
		if code != 200 || out["say"] != "Vega Pilot is now on the right half." || out["state"] != "right" {
			t.Fatalf("place: %d %v", code, out)
		}
		if len(calls.placed) != 1 || calls.placed[0] != (Window{Title: "Vega Pilot", handle: 43}) {
			t.Fatalf("placed windows %+v", calls.placed)
		}
		pcCheckStrings(t, "places", calls.placedWhere, "left")
		pcCheckStrings(t, "logs", calls.logs, "pc place_window")
	})

	t.Run("no window in front is no reason to move another", func(t *testing.T) {
		calls := &pcCalls{windows: []Window{{Title: "Steam", handle: 42}}}
		f := paired(t, calls)
		code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey,
			pcBody(map[string]any{"act": "place_window", "where": "left"}))
		if code != 404 || !calls.quiet() {
			t.Fatalf("nothing in front: %d %v, moved %+v", code, out, calls.placed)
		}
	})

	t.Run("empty name is the window in front", func(t *testing.T) {
		var calls pcCalls
		calls.windows = []Window{{Title: "Vega Pilot", handle: 43}, {Title: "Steam", handle: 42, Front: true}}
		calls.placeState = "left"
		f := paired(t, &calls)
		code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey,
			pcBody(map[string]any{"act": "place_window", "name": "", "where": "left"}))
		if code != 200 || out["say"] != "Steam is now on the left half." || out["state"] != "left" {
			t.Fatalf("place in front: %d %v", code, out)
		}
		if len(calls.placed) != 1 || calls.placed[0].handle != 42 {
			t.Fatalf("placed windows %+v", calls.placed)
		}
		pcCheckStrings(t, "places", calls.placedWhere, "left")
		pcCheckStrings(t, "logs", calls.logs, "pc place_window")
	})

	t.Run("empty name never touches a protected front window", func(t *testing.T) {
		calls := &pcCalls{windows: []Window{
			{Title: "Apollo", handle: 98, Front: true},
			{Title: "Steam", handle: 42},
		}}
		f := paired(t, calls)
		code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey,
			pcBody(map[string]any{"act": "place_window", "where": "left"}))
		if code != 404 {
			t.Fatalf("protected front: %d %v", code, out)
		}
		if say, _ := out["say"].(string); say == "" {
			t.Fatalf("no message in %v", out)
		}
		if !calls.quiet() {
			t.Fatalf("protected front was moved: %+v", calls.placed)
		}
	})

	t.Run("the helper's own window is protected", func(t *testing.T) {
		calls := &pcCalls{windows: []Window{
			{Title: "Notes", handle: 50, own: true, Front: true},
			{Title: "Steam", handle: 42},
		}}
		f := paired(t, calls)
		for _, name := range []string{"Notes", ""} {
			code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey,
				pcBody(map[string]any{"act": "place_window", "name": name, "where": "left"}))
			if code != 404 {
				t.Fatalf("own window %q: %d %v", name, code, out)
			}
			if say, _ := out["say"].(string); say == "" {
				t.Fatalf("no message in %v", out)
			}
		}
		if !calls.quiet() {
			t.Fatalf("own window was moved: %+v", calls.placed)
		}
	})

	t.Run("refusals", func(t *testing.T) {
		for _, c := range []struct {
			name    string
			err     error
			where   string
			want    int
			sayPart string
		}{
			{"cannot resize", errPCResize, "left", 409, "cannot be resized"},
			{"cannot maximize", errPCMaximize, "full", 409, "cannot be maximized"},
			{"protected", errPCProtected, "left", 404, "could not find"},
			{"failed", errors.New("boom"), "left", 500, "could not place"},
		} {
			t.Run(c.name, func(t *testing.T) {
				var calls pcCalls
				calls.placeErr = c.err
				f := paired(t, &calls)
				code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey,
					pcBody(map[string]any{"act": "place_window", "name": "vega", "where": c.where}))
				if code != c.want {
					t.Fatalf("code %d, want %d (%v)", code, c.want, out)
				}
				say, _ := out["say"].(string)
				if say == "" || !strings.Contains(say, c.sayPart) {
					t.Fatalf("say %q, want %q", say, c.sayPart)
				}
				if len(calls.logs) != 0 {
					t.Fatalf("a refusal was logged: %q", calls.logs)
				}
			})
		}
	})
}

func TestPCListShowsWindowStates(t *testing.T) {
	calls := &pcCalls{windows: []Window{
		{Title: "Antcloud Link", handle: 99, State: "full", Front: true},
		{Title: "Steam", handle: 42, State: "right"},
		{Title: "Vega Pilot", handle: 43, State: "left", Front: true},
		{Title: "Apollo", handle: 98, State: "full"},
		{Title: "Sunshine", handle: 97, State: "minimized", Front: true},
	}}
	f := newPCFixture(t, calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	code, out := pcReq(f.h, "GET", "/pc/lists", pcTestKey, "")
	if code != 200 {
		t.Fatalf("lists: %d", code)
	}
	pcCheckStrings(t, "windows", pcStrings(out["windows"]), "Steam", "Vega Pilot")
	states, ok := out["window_states"].([]any)
	if !ok || len(states) != 2 {
		t.Fatalf("window_states: %v", out["window_states"])
	}
	first, _ := states[0].(map[string]any)
	if first["title"] != "Steam" || first["state"] != "right" {
		t.Fatalf("first window: %v", first)
	}
	if _, present := first["front"]; present {
		t.Fatalf("first window is marked front: %v", first)
	}
	second, _ := states[1].(map[string]any)
	if second["title"] != "Vega Pilot" || second["state"] != "left" || second["front"] != true {
		t.Fatalf("second window: %v", second)
	}
}

func TestPCListFolderStopsAtSixty(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	for i := 0; i < 70; i++ {
		pcWriteFile(t, filepath.Join(f.root, "Downloads", fmt.Sprintf("f%03d.txt", i)), "x")
	}
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey,
		pcBody(map[string]any{"act": "list_folder", "name": "Downloads"}))
	if code != 200 {
		t.Fatalf("code %d %v", code, out)
	}
	say, _ := out["say"].(string)
	if !strings.Contains(say, "f000.txt") || !strings.Contains(say, "f059.txt") || strings.Contains(say, "f060.txt") {
		t.Fatalf("say %q", say)
	}
	if strings.Count(say, ".txt") != 60 {
		t.Fatalf("say lists %d entries: %q", strings.Count(say, ".txt"), say)
	}
}

func TestPCAYesForNobodyKeepsTheOldMac(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	ctx, cancel := context.WithCancel(context.Background())
	yes := f.pc.Ask
	f.pc.Ask = func(name string, again bool) bool {
		cancel() // the new Mac gives up while the question is open
		return yes(name, again)
	}
	r := httptest.NewRequest("POST", "http://127.0.0.1:47812/pc/pair",
		strings.NewReader(pcBody(map[string]any{"key": strings.Repeat("n", 40), "name": "New"}))).WithContext(ctx)
	r.Header.Set(gamesHeader, "1")
	f.h.ServeHTTP(httptest.NewRecorder(), r)
	if code, _ := pcReq(f.h, "GET", "/pc/lists", pcTestKey, ""); code != 200 {
		t.Fatalf("the old Mac lost its pairing: %d", code)
	}
}

func TestPCAKeyFileThatIsBusyIsReadAgain(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	path := filepath.Join(f.pc.Dir, "pc-key")
	if err := os.MkdirAll(path, 0o700); err != nil { // a folder cannot be read as a file
		t.Fatal(err)
	}
	if code, _ := pcReq(f.h, "GET", "/pc/lists", pcTestKey, ""); code != 401 {
		t.Fatalf("unreadable key: %d, want 401", code)
	}
	os.Remove(path)
	sum := sha256.Sum256([]byte(pcTestKey))
	if err := os.WriteFile(path, []byte(hex.EncodeToString(sum[:])), 0o600); err != nil {
		t.Fatal(err)
	}
	if code, _ := pcReq(f.h, "GET", "/pc/lists", pcTestKey, ""); code != 200 {
		t.Fatalf("readable again: %d, want 200", code)
	}
}

func TestPCFindMatching(t *testing.T) {
	for _, c := range []struct {
		name   string
		wanted string
		names  []string
		idx    int
		cand   []string
	}{
		{"exact beats contains", "steam", []string{"Steam Deck", "Steam"}, 1, nil},
		{"exact ignores case spaces and marks", "Steam 2", []string{"Other", "S-t-e-a-m-2"}, 1, nil},
		{"one contains wins", "deck", []string{"Steam Deck", "Steam"}, 0, nil},
		{"one contains with digits", "CS GO 2", []string{"Other", "csgo2"}, 1, nil},
		{"several contains are candidates", "steam", []string{"Steam Deck", "Other", "Steam Link"}, -1,
			[]string{"Steam Deck", "Steam Link"}},
		{"candidates stop at five", "x", []string{"x1", "x2", "x3", "x4", "x5", "x6", "x7"}, -1,
			[]string{"x1", "x2", "x3", "x4", "x5"}},
		{"empty never matches", "", []string{"", "Steam"}, -1, nil},
		{"punctuation only never matches", "---", []string{"-", "Steam"}, -1, nil},
		{"the very same name wins", "Board-Game", []string{"Board Game", "Board-Game"}, 1, nil},
		{"two that differ only in marks", "boardgame", []string{"Board Game", "Board-Game"}, -1,
			[]string{"Board Game", "Board-Game"}},
		{"two windows of one name", "notepad", []string{"Untitled - Notepad", "Untitled - Notepad"}, 0, nil},
		{"nothing matches", "zzz", []string{"Steam", "Notepad"}, -1, nil},
	} {
		t.Run(c.name, func(t *testing.T) {
			idx, cand := find(c.wanted, c.names)
			if idx != c.idx {
				t.Fatalf("index %d, want %d", idx, c.idx)
			}
			if strings.Join(cand, "|") != strings.Join(c.cand, "|") {
				t.Fatalf("candidates %q, want %q", cand, c.cand)
			}
		})
	}
}

func TestPCAppCache(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.apps = []App{{Name: "Steam", id: "steam-app"}}
	now := time.Unix(1700000000, 0)
	f.pc.now = func() time.Time { return now }
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	calls.reset()

	for i := 0; i < 2; i++ {
		if code, _ := pcReq(f.h, "GET", "/pc/lists", pcTestKey, ""); code != 200 {
			t.Fatalf("lists: %d", code)
		}
	}
	if calls.appScans != 1 {
		t.Fatalf("scanned %d times inside ten minutes", calls.appScans)
	}
	now = now.Add(pcAppCache + time.Second)
	if code, _ := pcReq(f.h, "GET", "/pc/lists", pcTestKey, ""); code != 200 {
		t.Fatalf("lists later: %d", code)
	}
	if calls.appScans != 2 {
		t.Fatalf("scanned %d times after ten minutes", calls.appScans)
	}

	calls.apps = []App{{Name: "Steam", id: "steam-app"}, {Name: "Notepad", id: "notepad-app"}}
	body := pcBody(map[string]any{"act": "open_app", "name": "Notepad"})
	if code, _ := pcReq(f.h, "POST", "/pc/do", pcTestKey, body); code != 404 || calls.appScans != 2 {
		t.Fatalf("fresh cache miss: %d, scans %d", code, calls.appScans)
	}
	now = now.Add(pcAppFresh + time.Second)
	code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, body)
	if code != 200 || out["say"] != "Opened Notepad." || calls.appScans != 3 {
		t.Fatalf("refreshed cache: %d %v, scans %d", code, out, calls.appScans)
	}
	if len(calls.openedApps) != 1 || calls.openedApps[0] != (App{Name: "Notepad", id: "notepad-app"}) {
		t.Fatalf("opened %+v", calls.openedApps)
	}
	none := pcBody(map[string]any{"act": "open_app", "name": "Nope"})
	if code, _ := pcReq(f.h, "POST", "/pc/do", pcTestKey, none); code != 404 || calls.appScans != 3 {
		t.Fatalf("second miss: %d, scans %d", code, calls.appScans)
	}
}

func TestPCLogsContainNoKeysOrURLs(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	if strings.Contains(strings.Join(calls.logs, "\n"), pcTestKey) {
		t.Fatal("the key was logged while pairing")
	}
	calls.reset()
	secret := "https://example.com/hidden-token?token=abc"
	if code, _ := pcReq(f.h, "POST", "/pc/do", pcTestKey,
		pcBody(map[string]any{"act": "open_web", "url": secret})); code != 200 {
		t.Fatalf("open_web: %d", code)
	}
	if code, _ := pcReq(f.h, "POST", "/pc/do", pcTestKey,
		pcBody(map[string]any{"act": "open_app", "name": "Steam"})); code != 200 {
		t.Fatalf("open_app: %d", code)
	}
	logs := strings.Join(calls.logs, "\n")
	for _, bad := range []string{pcTestKey, secret, "example.com", "hidden-token"} {
		if strings.Contains(logs, bad) {
			t.Errorf("logs hold %q: %q", bad, logs)
		}
	}
	if !strings.Contains(logs, "pc open_app") || !strings.Contains(logs, "pc open_web") {
		t.Errorf("logs do not name the acts: %q", logs)
	}
}

func TestPCWebAddressCannotBecomeASecondArgument(t *testing.T) {
	for raw, want := range map[string]string{
		"https://example.com/a?b=1":                       "https://example.com/a?b=1",
		"HTTPS://example.com":                             "https://example.com",
		"https://example.com/?q=lofi beats":               "https://example.com/?q=lofi%20beats",
		`https://example.com/?q=" --load-extension=C:\x"`: "https://example.com/?q=%22%20--load-extension=C:%5Cx%22",
		"https://example.com/caf\u00e9":                   "https://example.com/caf%C3%A9",
		`https://exa"mple.com/`:                           "",
		"https://:80/":                                    "",
		"ms-settings:display":                             "",
		"file:///C:/Windows/System32/cmd.exe":             "",
		`\\server\share`:                                  "",
	} {
		got, ok := webAddress(raw)
		if got != want || ok != (want != "") {
			t.Errorf("%s: %q %v, want %q", raw, got, ok, want)
		}
	}
}

func TestPCLeavesOutWhatRemovesOrKeepsThePCReachable(t *testing.T) {
	calls := &pcCalls{
		apps: []App{{Name: "Steam", id: "a"}, {Name: "Uninstall Steam", id: "b"}, {Name: "Web console", id: `{X}\Sunshine\web.exe`}},
	}
	f := newPCFixture(t, calls)
	f.pc.Apps = func() ([]App, error) { return calls.apps, nil }
	f.pc.Games = &Library{Find: func() []Game {
		return []Game{{ID: "1", Name: "Sunshine", open: "x.lnk"}, {ID: "2", Name: "Portal", open: "y.lnk"}, {ID: "3", Name: "Uninstall Portal", open: "z.lnk"}}
	}}
	list, err := f.pc.cachedApps()
	if err != nil || len(list) != 1 || list[0].Name != "Steam" {
		t.Fatal(list, err)
	}
	if games := f.pc.allowedGames(); len(games) != 1 || games[0].Name != "Portal" {
		t.Fatal(games)
	}
}

func pcTestControls(t *testing.T, out map[string]any) []map[string]any {
	t.Helper()
	arr, ok := out["controls"].([]any)
	if !ok {
		t.Fatalf("controls is not a list: %v", out)
	}
	list := make([]map[string]any, 0, len(arr))
	for _, x := range arr {
		m, ok := x.(map[string]any)
		if !ok {
			t.Fatalf("control is not an object: %v", x)
		}
		list = append(list, m)
	}
	return list
}

func TestPCScreenControlsVendorWindow(t *testing.T) {
	for _, title := range []string{"Antcloud Link", "Apollo", "Sunshine Host", "VMAuth"} {
		view := ControlView{
			Window: title,
			Width:  800,
			Height: 600,
			Items: []RawControl{
				{Type: uiaButton, Name: "Save", Left: 10, Top: 10, Right: 20, Bottom: 20, Enabled: true},
			},
		}
		ans := pcBuildControls(view)
		if ans.Window != "" || len(ans.Controls) != 0 {
			t.Errorf("%s: got window %q with %d controls", title, ans.Window, len(ans.Controls))
		}
		if ans.Screen.Width != 800 || ans.Screen.Height != 600 {
			t.Errorf("%s: screen %+v", title, ans.Screen)
		}
	}
}

func TestPCControlsKindsAndStates(t *testing.T) {
	view := ControlView{
		Window: "Editor",
		Width:  1000,
		Height: 500,
		Items: []RawControl{
			{Type: uiaButton, Name: "Save", Left: 0, Top: 0, Right: 10, Bottom: 10, Enabled: true},
			{Type: uiaButton, Name: "SwitchOn", Toggle: true, ToggleOn: true, Left: 20, Top: 0, Right: 30, Bottom: 10},
			{Type: uiaButton, Name: "SwitchOff", Toggle: true, ToggleOn: false, Left: 40, Top: 0, Right: 50, Bottom: 10},
			{Type: uiaCheckBox, Name: "Checks", Toggle: true, ToggleOn: false, Left: 60, Top: 0, Right: 70, Bottom: 10},
			{Type: uiaRadioButton, Name: "RadioOn", Selection: true, Selected: true, Left: 80, Top: 0, Right: 90, Bottom: 10},
			{Type: uiaListItem, Name: "ListOff", Selection: true, Selected: false, Left: 100, Top: 0, Right: 110, Bottom: 10},
			{Type: uiaTabItem, Name: "TabOn", Selection: true, Selected: true, Left: 120, Top: 0, Right: 130, Bottom: 10},
			{Type: uiaTreeItem, Name: "TreeOn", Selection: true, Selected: true, Left: 140, Top: 0, Right: 150, Bottom: 10},
			{Type: uiaMenuItem, Name: "Board", Left: 160, Top: 0, Right: 170, Bottom: 10},
			{Type: uiaHyperlink, Name: "Help", Left: 180, Top: 0, Right: 190, Bottom: 10},
			{Type: uiaEdit, Name: "User name", FromLabel: true, Left: 200, Top: 0, Right: 210, Bottom: 10},
			{Type: uiaComboBox, Name: "Font", FromLabel: true, Left: 220, Top: 0, Right: 230, Bottom: 10},
			{Type: uiaSplitButton, Name: "More", Left: 240, Top: 0, Right: 250, Bottom: 10},
			{Type: uiaSlider, Name: "Zoom", Left: 260, Top: 0, Right: 270, Bottom: 10},
			{Type: 50006, Name: "Picture", Left: 280, Top: 0, Right: 290, Bottom: 10},
		},
	}
	ans := pcBuildControls(view)
	if len(ans.Controls) != 14 {
		t.Fatalf("got %d controls, want 14: %+v", len(ans.Controls), ans.Controls)
	}
	got := map[string]pcControlEntry{}
	for _, e := range ans.Controls {
		got[e.Name] = e
	}
	wantKind := map[string]string{
		"Save": "button", "SwitchOn": "switch", "SwitchOff": "switch", "Checks": "checkbox",
		"RadioOn": "radio", "ListOff": "list item", "TabOn": "tab", "TreeOn": "tree item",
		"Board": "menu item", "Help": "link", "User name": "edit", "Font": "combo box",
		"More": "split button", "Zoom": "slider",
	}
	for name, kind := range wantKind {
		e, ok := got[name]
		if !ok {
			t.Fatalf("missing %q", name)
		}
		if e.Kind != kind {
			t.Errorf("%s: kind %q, want %q", name, e.Kind, kind)
		}
	}
	hasOn := func(name string, want bool, present bool) {
		t.Helper()
		e := got[name]
		if present {
			if e.On == nil || *e.On != want {
				t.Errorf("%s: on %v, want %v", name, e.On, want)
			}
		} else if e.On != nil {
			t.Errorf("%s: unexpected on %v", name, *e.On)
		}
	}
	hasOn("SwitchOn", true, true)
	hasOn("SwitchOff", false, true)
	hasOn("Checks", false, true)
	hasOn("RadioOn", true, true)
	hasOn("ListOff", false, true)
	hasOn("TabOn", true, true)
	hasOn("TreeOn", true, true)
	hasOn("Board", false, false)
	hasOn("Save", false, false)
	hasOn("User name", false, false)
	if !got["Save"].Enabled || got["SwitchOn"].Enabled {
		t.Errorf("enabled flags wrong: Save %v, SwitchOn %v", got["Save"].Enabled, got["SwitchOn"].Enabled)
	}
}

func TestPCControlsPasswordAndNames(t *testing.T) {
	long := "\n" + strings.Repeat("é", 100)
	view := ControlView{
		Window: "Login",
		Width:  1000,
		Height: 500,
		Items: []RawControl{
			{Type: uiaEdit, Name: long, FromLabel: true, Left: 10, Top: 10, Right: 110, Bottom: 30},
			{Type: uiaEdit, Name: "hunter2", Password: true, Left: 10, Top: 40, Right: 110, Bottom: 60},
			{Type: uiaButton, Name: "Sign in", Enabled: true, Left: 10, Top: 70, Right: 110, Bottom: 90},
		},
	}
	ans := pcBuildControls(view)
	if len(ans.Controls) != 3 {
		t.Fatalf("got %d controls", len(ans.Controls))
	}
	byKind := map[string]pcControlEntry{}
	for _, e := range ans.Controls {
		byKind[e.Kind] = e
	}
	pw, ok := byKind["password"]
	if !ok || pw.Name != "" || pw.On != nil {
		t.Fatalf("password control: %+v (ok %v)", pw, ok)
	}
	ed, ok := byKind["edit"]
	if !ok {
		t.Fatalf("no edit control: %+v", ans.Controls)
	}
	if n := len([]rune(ed.Name)); n != pcControlNameMax {
		t.Errorf("edit name has %d runes, want %d", n, pcControlNameMax)
	}
	if strings.ContainsAny(ed.Name, "\n\x00") {
		t.Errorf("edit name was not cleaned: %q", ed.Name)
	}
}

func TestPCControlsNeverHandOutWhatAFieldMayHold(t *testing.T) {
	view := ControlView{
		Window: "Login",
		Width:  1000,
		Height: 500,
		Items: []RawControl{
			{Type: uiaEdit, Name: "typed secret", Left: 10, Top: 10, Right: 110, Bottom: 30},
			{Type: uiaComboBox, Name: "picked secret", Left: 10, Top: 40, Right: 110, Bottom: 60},
			{Type: uiaEdit, Name: "Email", FromLabel: true, Left: 10, Top: 70, Right: 110, Bottom: 90},
			{Type: uiaButton, Name: "Sign in", Left: 10, Top: 100, Right: 110, Bottom: 120},
		},
	}
	ans := pcBuildControls(view)
	if len(ans.Controls) != 4 {
		t.Fatalf("got %d controls: %+v", len(ans.Controls), ans.Controls)
	}
	if ans.Controls[0].Kind != "edit" || ans.Controls[0].Name != "" || ans.Controls[0].W == 0 {
		t.Errorf("edit with typed name: %+v", ans.Controls[0])
	}
	if ans.Controls[1].Kind != "combo box" || ans.Controls[1].Name != "" || ans.Controls[1].W == 0 {
		t.Errorf("combo box with picked name: %+v", ans.Controls[1])
	}
	if ans.Controls[2].Name != "Email" || ans.Controls[2].Kind != "edit" {
		t.Errorf("edit with label: %+v", ans.Controls[2])
	}
	if ans.Controls[3].Name != "Sign in" {
		t.Errorf("button: %+v", ans.Controls[3])
	}
}

func TestPCControlsLeavesOutOffscreenEmptyAndOutside(t *testing.T) {
	view := ControlView{
		Window: "W",
		Width:  1000,
		Height: 500,
		Items: []RawControl{
			{Type: uiaButton, Name: "Offscreen", Offscreen: true, Left: 10, Top: 10, Right: 20, Bottom: 20},
			{Type: uiaButton, Name: "EmptyWidth", Left: 10, Top: 30, Right: 10, Bottom: 40},
			{Type: uiaButton, Name: "EmptyHeight", Left: 20, Top: 30, Right: 30, Bottom: 30},
			{Type: uiaButton, Name: "RightOfScreen", Left: 1100, Top: 10, Right: 1200, Bottom: 20},
			{Type: uiaButton, Name: "AboveScreen", Left: 10, Top: -100, Right: 20, Bottom: -60},
			{Type: uiaButton, Name: "StraddlesLeft", Left: -100, Top: -100, Right: 300, Bottom: 100},
			{Type: uiaButton, Name: "StraddlesRight", Left: -200, Top: 100, Right: 1600, Bottom: 200},
		},
	}
	ans := pcBuildControls(view)
	if len(ans.Controls) != 2 {
		t.Fatalf("got %d controls, want 2: %+v", len(ans.Controls), ans.Controls)
	}
	byName := map[string]pcControlEntry{}
	for _, e := range ans.Controls {
		byName[e.Name] = e
	}
	a := byName["StraddlesLeft"]
	if a.X != 0.1 || a.Y != 0 || a.W != 0.4 || a.H != 0.4 {
		t.Errorf("StraddlesLeft: %+v", a)
	}
	b := byName["StraddlesRight"]
	if b.X != 0.7 || b.Y != 0.3 || b.W != 1 || b.H != 0.2 {
		t.Errorf("StraddlesRight: %+v", b)
	}
}

func TestPCControlsOrderFractionsAndIDs(t *testing.T) {
	view := ControlView{
		Window: "Window",
		Width:  1000,
		Height: 600,
		Items: []RawControl{
			{Type: uiaButton, Name: "BottomLeft", Left: 20, Top: 300, Right: 220, Bottom: 360},
			{Type: uiaButton, Name: "TopRight", Left: 400, Top: 100, Right: 500, Bottom: 140},
			{Type: uiaButton, Name: "TopLeft", Left: 100, Top: 100, Right: 200, Bottom: 140},
			{Type: uiaButton, Name: "BottomRight", Left: 400, Top: 300, Right: 500, Bottom: 340},
		},
	}
	ans := pcBuildControls(view)
	if ans.Window != "Window" || ans.Screen.Width != 1000 || ans.Screen.Height != 600 {
		t.Fatalf("answer header: %+v", ans)
	}
	wantNames := []string{"TopLeft", "TopRight", "BottomRight", "BottomLeft"}
	for i, want := range wantNames {
		if i >= len(ans.Controls) {
			t.Fatalf("only %d controls", len(ans.Controls))
		}
		e := ans.Controls[i]
		if e.ID != i+1 || e.Name != want {
			t.Errorf("control %d: id %d name %q, want %q", i, e.ID, e.Name, want)
		}
	}
	top := ans.Controls[0]
	if top.X != 0.15 || top.Y != 0.2 || top.W != 0.1 || top.H != 0.0667 {
		t.Errorf("TopLeft fractions: x %v y %v w %v h %v", top.X, top.Y, top.W, top.H)
	}
	if ans.Controls[1].X != 0.45 {
		t.Errorf("TopRight x %v", ans.Controls[1].X)
	}
}

func TestPCControlsLimitAndLongNames(t *testing.T) {
	items := make([]RawControl, 0, 350)
	for i := 0; i < 350; i++ {
		name := "Item"
		if i == 0 {
			name = "\n" + strings.Repeat("a", 100)
		}
		items = append(items, RawControl{
			Type: uiaButton, Name: name,
			Left: float64(i * 5), Top: 100, Right: float64(i*5 + 10), Bottom: 120,
		})
	}
	view := ControlView{Window: "Many", Width: 2000, Height: 500, Items: items}
	ans := pcBuildControls(view)
	if len(ans.Controls) != pcControlLimit {
		t.Fatalf("got %d controls, want %d", len(ans.Controls), pcControlLimit)
	}
	if ans.Controls[0].ID != 1 || ans.Controls[pcControlLimit-1].ID != pcControlLimit {
		t.Fatalf("ids: first %d last %d", ans.Controls[0].ID, ans.Controls[pcControlLimit-1].ID)
	}
	if n := len([]rune(ans.Controls[0].Name)); n != pcControlNameMax {
		t.Errorf("first name has %d runes, want %d", n, pcControlNameMax)
	}
	// Left to right: the 300th kept item is i=299, centre x=1500 of 2000.
	last := ans.Controls[pcControlLimit-1]
	if last.X != 0.75 {
		t.Errorf("last kept x %v, want 0.75", last.X)
	}
}

func TestPCControlsJSONOmitsOnWhenUnknown(t *testing.T) {
	ans := pcBuildControls(ControlView{
		Window: "W", Width: 100, Height: 100,
		Items: []RawControl{
			{Type: uiaButton, Name: "Plain", Left: 0, Top: 0, Right: 10, Bottom: 10},
			{Type: uiaCheckBox, Name: "Checked", Toggle: true, ToggleOn: true, Left: 20, Top: 0, Right: 30, Bottom: 10},
		},
	})
	b, err := json.Marshal(ans)
	if err != nil {
		t.Fatal(err)
	}
	text := string(b)
	if !strings.Contains(text, `"controls":[`) || !strings.Contains(text, `"screen":{"width":100,"height":100}`) {
		t.Fatalf("json %s", text)
	}
	if strings.Count(text, `"on":`) != 1 {
		t.Fatalf("json should have one on: %s", text)
	}
}

func TestPCControlsNeedsKeyAndLogs(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.controls = ControlView{
		Window: "Editor", Width: 100, Height: 100,
		Items: []RawControl{
			{Type: uiaButton, Name: "Secret Button", Left: 10, Top: 10, Right: 20, Bottom: 20, Enabled: true},
		},
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 401 {
		t.Fatalf("controls without a paired key: %d, want 401", code)
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", strings.Repeat("z", 40), ""); code != 401 {
		t.Fatalf("controls with a wrong key: %d, want 401", code)
	}
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	code, out := pcReq(f.h, "GET", "/pc/about", pcTestKey, "")
	if code != 200 || out["controls"] != true {
		t.Fatalf("about with key: %d %v", code, out)
	}
	calls.reset()
	code, out = pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 200 {
		t.Fatalf("controls: %d %v", code, out)
	}
	if out["window"] != "Editor" {
		t.Fatalf("window %v", out["window"])
	}
	list := pcTestControls(t, out)
	if len(list) != 1 || list[0]["name"] != "Secret Button" || list[0]["kind"] != "button" ||
		list[0]["id"] != float64(1) || list[0]["enabled"] != true {
		t.Fatalf("controls %v", list)
	}
	pcCheckStrings(t, "logs", calls.logs)
}

func TestPCControlsTimeLimitAndOneAtATime(t *testing.T) {
	if pcControlsTimeout != 1500*time.Millisecond {
		t.Fatalf("time limit %v, want 1.5 s", pcControlsTimeout)
	}
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	started := make(chan struct{})
	var made atomic.Int32
	f.pc.Controls = func(ctx context.Context) (ControlView, error) {
		if made.Add(1) == 1 {
			close(started)
			<-ctx.Done()
			return ControlView{}, ctx.Err()
		}
		return ControlView{
			Window: "Slow", Width: 100, Height: 100,
			Items: []RawControl{{Type: uiaButton, Name: "One", Left: 10, Top: 10, Right: 20, Bottom: 20}},
		}, nil
	}
	f.pc.controlsWait = 500 * time.Millisecond

	first := make(chan int, 1)
	go func() {
		code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
		first <- code
	}()
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("the slow read never started")
	}
	code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 409 {
		t.Fatalf("second read while busy: %d, want 409 (%v)", code, out)
	}
	if say, _ := out["say"].(string); say == "" {
		t.Fatalf("409 has no message: %v", out)
	}
	if made.Load() != 1 {
		t.Fatalf("started %d reads while one was running", made.Load())
	}
	select {
	case got := <-first:
		if got != 504 {
			t.Fatalf("slow controls: %d, want 504", got)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the slow read did not time out")
	}
	code, out = pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 200 {
		t.Fatalf("after the timeout: %d, want 200 (%v)", code, out)
	}
	if made.Load() != 2 {
		t.Fatalf("reads started: %d, want 2", made.Load())
	}
	if list := pcTestControls(t, out); len(list) != 1 || list[0]["name"] != "One" {
		t.Fatalf("after timeout: %v", out)
	}
}

func TestPCControlsReadErrorIsPlain(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	f.pc.Controls = func(context.Context) (ControlView, error) { return ControlView{}, errors.New("boom") }
	code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 500 {
		t.Fatalf("error read: %d, want 500 (%v)", code, out)
	}
	if say, _ := out["say"].(string); say == "" {
		t.Fatalf("500 has no message: %v", out)
	}
	// The slot must be free again after an error.
	f.pc.Controls = func(context.Context) (ControlView, error) {
		return ControlView{Window: "W", Width: 100, Height: 100}, nil
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 200 {
		t.Fatalf("after error: %d, want 200", code)
	}
}

// A mistake while reading must not end the helper, which carries the clipboard too.
func TestPCControlsSurvivesAPanicAndASlowApp(t *testing.T) {
	calls := pcCalls{answer: true}
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	f.pc.Controls = func(context.Context) (ControlView, error) { panic("boom") }
	if code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 500 || out["say"] == "" {
		t.Fatal(code, out)
	}
	f.pc.Controls = func(context.Context) (ControlView, error) {
		return ControlView{}, &uiaError{"find controls", uiaTimeout}
	}
	if code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 504 {
		t.Fatal(code, out)
	}
	f.pc.Controls = func(context.Context) (ControlView, error) {
		return ControlView{Window: "W", Width: 100, Height: 100, Partial: true}, nil
	}
	if code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 200 || out["partial"] != true {
		t.Fatal(code, out)
	}
}

func TestPCControlsOnSeveralScreens(t *testing.T) {
	at := func(name string, left, top, right, bottom float64) RawControl {
		return RawControl{Type: uiaButton, Name: name, Left: left, Top: top, Right: right, Bottom: bottom}
	}
	// The main screen is 2560 x 1440; one screen is left of it, one on the right.
	view := ControlView{Window: "Wide", Width: 2560, Height: 1440, Items: []RawControl{
		at("left screen", -1000, 100, -900, 140),
		at("right screen", 2600, 100, 2700, 140),
		at("half off, middle on", -40, 700, 60, 740),
		at("half off, middle off", -60, 800, 40, 840),
		at("last pixel", 2558, 1438, 2560, 1440),
		at("just outside", 2558, 1439, 2562, 1441),
	}}
	ans := pcBuildControls(view)
	var names []string
	for _, c := range ans.Controls {
		names = append(names, c.Name)
		if c.X < 0 || c.X >= 1.00001 || c.Y < 0 || c.Y >= 1.00001 {
			t.Errorf("%+v", c)
		}
	}
	pcCheckStrings(t, "on the main screen", names, "half off, middle on", "last pixel")
	if c := ans.Controls[0]; c.X != 0.0039 || c.Y != 0.5 || c.W != 0.0391 || c.H != 0.0278 {
		t.Errorf("place of the first: %+v", c)
	}
	if ans.Say != "" {
		t.Error(ans.Say)
	}
	view.Items = view.Items[:2]
	if ans = pcBuildControls(view); len(ans.Controls) != 0 || ans.Say == "" {
		t.Errorf("a window on another screen: %+v", ans)
	}
}

func TestPCControlsSaysWhyThereIsNothing(t *testing.T) {
	calls := pcCalls{answer: true}
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	for _, why := range []string{pcWhyLocked, pcWhyNothing, pcWhyAdmin} {
		calls.controls = ControlView{Width: 100, Height: 100, Why: why}
		code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
		if code != 200 || out["say"] != why || len(pcTestControls(t, out)) != 0 {
			t.Error(code, out)
		}
	}
	calls.controls = ControlView{Window: "Editor", Width: 100, Height: 100}
	if _, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); out["say"] != nil || out["partial"] != nil {
		t.Error("nothing to say:", out)
	}
}

// A read that does not come back in time is killed and frees the slot; there
// is no count of stuck reads that switches it off until a restart.
func TestPCControlsTimeoutFreesTheSlot(t *testing.T) {
	calls := pcCalls{answer: true}
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	f.pc.controlsWait = 30 * time.Millisecond
	release := make(chan struct{})
	defer close(release)
	var made atomic.Int32
	f.pc.Controls = func(context.Context) (ControlView, error) {
		if made.Add(1) == 1 {
			<-release
		}
		return ControlView{Window: "W", Width: 100, Height: 100}, nil
	}
	ask := func() int { code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); return code }
	if code := ask(); code != 504 {
		t.Fatalf("stuck read: %d, want 504", code)
	}
	if code := ask(); code != 200 {
		t.Fatalf("read right after the timeout: %d, want 200", code)
	}
	if made.Load() != 2 {
		t.Fatalf("reads started: %d, want 2", made.Load())
	}
}

func TestPCPairTextSaysWhenAlreadyPaired(t *testing.T) {
	first := pcPairText("Vega Pilot", false)
	if strings.Contains(first, "already paired") || strings.Contains(first, "takes") {
		t.Errorf("first question mentions a pairing: %q", first)
	}
	second := pcPairText("Vega Pilot", true)
	if !strings.Contains(second, "already paired") || !strings.Contains(second, "takes that Mac's place") ||
		!strings.Contains(second, "old key stops working") {
		t.Errorf("replacement is not said clearly: %q", second)
	}
}

func pcKeyReq(h http.Handler, path, key, src string) int {
	r := httptest.NewRequest("GET", "http://127.0.0.1:47812"+path, nil)
	r.RemoteAddr = src
	r.Header.Set(gamesHeader, "1")
	if key != "" {
		r.Header.Set(pcKeyHeader, key)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w.Code
}

func TestPCKeysLengthAndWrongKeyThrottle(t *testing.T) {
	var calls pcCalls
	calls.answer = true
	f := newPCFixture(t, &calls)
	now := time.Unix(1700000000, 0)
	f.pc.now = func() time.Time { return now }
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	other := strings.Repeat("Z9_", 12)
	for _, key := range []string{
		strings.Repeat("a", pcMinKey-1),
		strings.Repeat("a", pcMaxKey+1),
		strings.Repeat("a", 1<<20),
	} {
		if code := pcKeyReq(f.h, "/pc/lists", key, "10.0.0.9:1234"); code != 401 {
			t.Errorf("bad length key: %d, want 401", code)
		}
	}
	const a, b = "10.0.0.1:1111", "10.0.0.2:2222"
	for i := 0; i < pcKeyFailMax; i++ {
		if code := pcKeyReq(f.h, "/pc/lists", other, a); code != 401 {
			t.Fatalf("wrong key %d from A: %d, want 401", i+1, code)
		}
	}
	if code := pcKeyReq(f.h, "/pc/lists", other, a); code != 429 {
		t.Fatalf("wrong key after %d from A: %d, want 429", pcKeyFailMax, code)
	}
	// A right key passes even from the throttled caller and from another one.
	if code := pcKeyReq(f.h, "/pc/lists", pcTestKey, a); code != 200 {
		t.Errorf("right key from A while throttled: %d, want 200", code)
	}
	if code := pcKeyReq(f.h, "/pc/lists", pcTestKey, b); code != 200 {
		t.Errorf("right key from B: %d, want 200", code)
	}
	if code := pcKeyReq(f.h, "/pc/lists", other, b); code != 401 {
		t.Errorf("wrong key from B: %d, want 401", code)
	}
	now = now.Add(pcKeyLockout - time.Second)
	if code := pcKeyReq(f.h, "/pc/lists", other, a); code != 429 {
		t.Errorf("wrong key 1 s before the minute ends: %d, want 429", code)
	}
	now = now.Add(2 * time.Second)
	if code := pcKeyReq(f.h, "/pc/lists", other, a); code != 401 {
		t.Errorf("wrong key after the minute: %d, want 401", code)
	}
}

func TestPCControlsFromHelperProcess(t *testing.T) {
	old := runControlsHelper
	t.Cleanup(func() { runControlsHelper = old })
	var calls pcCalls
	calls.answer = true
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	f.pc.Controls = controlsFromHelper
	f.pc.controlsWait = 100 * time.Millisecond
	view := ControlView{
		Window: "Editor", Width: 200, Height: 100,
		Items: []RawControl{{Type: uiaButton, Name: "Save", Left: 10, Top: 10, Right: 20, Bottom: 20}},
	}
	answer := func(res pcControlsResult) ([]byte, error) {
		b, _ := json.Marshal(res)
		return b, nil
	}
	runControlsHelper = func(context.Context) ([]byte, error) {
		return answer(pcControlsResult{View: view})
	}
	code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 200 || out["window"] != "Editor" || len(pcTestControls(t, out)) != 1 {
		t.Fatalf("helper answer: %d %v", code, out)
	}
	runControlsHelper = func(context.Context) ([]byte, error) {
		return answer(pcControlsResult{Failed: true})
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 500 {
		t.Errorf("helper failed: %d, want 500", code)
	}
	runControlsHelper = func(context.Context) ([]byte, error) {
		return answer(pcControlsResult{Slow: true})
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 504 {
		t.Errorf("helper slow: %d, want 504", code)
	}
	runControlsHelper = func(context.Context) ([]byte, error) {
		return nil, errors.New("exit status 1")
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 500 {
		t.Errorf("helper crashed: %d, want 500", code)
	}
	runControlsHelper = func(context.Context) ([]byte, error) { return []byte("{"), nil }
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 500 {
		t.Errorf("helper printed garbage: %d, want 500", code)
	}
	gone := make(chan struct{})
	runControlsHelper = func(ctx context.Context) ([]byte, error) {
		defer close(gone)
		<-ctx.Done()
		return nil, ctx.Err()
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 504 {
		t.Errorf("helper hung: %d, want 504", code)
	}
	<-gone
	runControlsHelper = func(context.Context) ([]byte, error) {
		return answer(pcControlsResult{View: view})
	}
	if code, _ := pcReq(f.h, "GET", "/pc/controls", pcTestKey, ""); code != 200 {
		t.Errorf("after killed helper: %d, want 200", code)
	}
}
