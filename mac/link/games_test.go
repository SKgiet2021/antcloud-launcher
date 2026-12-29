package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func write(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func cover(t *testing.T, w, h int) string {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for i := range img.Pix {
		img.Pix[i] = 200
	}
	img.Set(0, 0, color.White)
	var b bytes.Buffer
	if err := jpeg.Encode(&b, img, nil); err != nil {
		t.Fatal(err)
	}
	return b.String()
}

func acf(id, name, flags, played string) string {
	return "\"AppState\"\n{\n\t\"appid\"\t\t\"" + id + "\"\n\t\"name\"\t\t\"" + name + "\"\n\t\"StateFlags\"\t\t\"" + flags +
		"\"\n\t\"LastPlayed\"\t\t\"" + played + "\"\n\t\"UserConfig\"\n\t{\n\t\t\"language\"\t\t\"english\"\n\t}\n}\n"
}

func names(games []Game) string {
	var n []string
	for _, g := range games {
		n = append(n, g.ID+"="+g.Name)
	}
	return strings.Join(n, "|")
}

func TestSteamListsInstalledGamesFromEveryDrive(t *testing.T) {
	steam, second := t.TempDir(), t.TempDir()
	write(t, filepath.Join(steam, "steamapps", "libraryfolders.vdf"),
		"\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\""+strings.ReplaceAll(steam, `\`, `\\`)+
			"\"\n\t}\n\t\"1\"\n\t{\n\t\t\"path\"\t\t\""+strings.ReplaceAll(second, `\`, `\\`)+"\"\n\t\t\"apps\" { \"10\" \"5\" }\n\t}\n}\n")
	write(t, filepath.Join(steam, "steamapps", "appmanifest_730.acf"), acf("730", "Counter-Strike 2", "4", "1766400000"))
	write(t, filepath.Join(steam, "steamapps", "appmanifest_570.acf"), acf("570", "Still downloading", "1026", "0"))
	write(t, filepath.Join(steam, "steamapps", "appmanifest_228980.acf"), acf("228980", "Steamworks Common Redistributables", "4", "0"))
	write(t, filepath.Join(steam, "steamapps", "appmanifest_9.acf"), "\"AppState\"\n{\n\t\"appid\"")
	write(t, filepath.Join(steam, "steamapps", "appmanifest_8.acf"), acf("8 & calc", "Bad number", "4", "0"))
	write(t, filepath.Join(second, "steamapps", "appmanifest_1086940.acf"), acf("1086940", `Baldur's Gate \"3\"`, "6", "1766500000"))
	write(t, filepath.Join(steam, "appcache", "librarycache", "730", "library_600x900.jpg"), cover(t, 600, 900))
	write(t, filepath.Join(steam, "appcache", "librarycache", "1086940", "ab12", "library_header.jpg"), cover(t, 460, 215))

	l := &Library{Find: func() []Game { return steamGames(steam) }}
	games := l.scan()
	if got := names(games); got != `steam:1086940=Baldur's Gate "3"|steam:730=Counter-Strike 2` {
		t.Fatal(got)
	}
	if games[0].Shape != "wide" || games[1].Shape != "tall" || games[1].open != "steam://rungameid/730" {
		t.Fatalf("%+v", games)
	}
	data, kind, err := games[1].picture()
	if err != nil || kind != "image/jpeg" {
		t.Fatal(kind, err)
	}
	img, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil || img.Bounds().Dx() != 300 || img.Bounds().Dy() != 450 {
		t.Fatal(img.Bounds(), err)
	}
	if r, _, _, _ := img.At(150, 200).RGBA(); r>>8 < 190 || r>>8 > 210 {
		t.Fatal("the small picture has other colours", r>>8)
	}
}

func TestEpicListsGamesWithoutAddOns(t *testing.T) {
	dir := t.TempDir()
	item := func(file, text string) {
		write(t, filepath.Join(dir, "Epic", "EpicGamesLauncher", "Data", "Manifests", file), text)
	}
	item("a.item", `{"DisplayName":"Fortnite","AppName":"Fortnite","MainGameAppName":"Fortnite","CatalogNamespace":"fn","CatalogItemId":"4fe7","AppCategories":["public","games"]}`)
	item("b.item", `{"DisplayName":"Extra pack","AppName":"Pack","MainGameAppName":"Fortnite","AppCategories":["public","games"]}`)
	item("c.item", `{"DisplayName":"Unreal Engine","AppName":"UE_5","AppCategories":["public","engines"]}`)
	item("d.item", `{"DisplayName":"Half there","AppName":"Half","bIsIncompleteInstall":true}`)
	item("e.item", `broken`)
	games := epicGames(dir)
	if len(games) != 1 || games[0].open != "com.epicgames.launcher://apps/fn%3A4fe7%3AFortnite?action=launch&silent=true" {
		t.Fatalf("%+v", games)
	}
}

func TestShortcutsCoverTheRestWithoutRepeating(t *testing.T) {
	mine, all := t.TempDir(), t.TempDir()
	listed := []Game{{Name: "Dota", open: "steam://rungameid/10"}, {Name: "Fortnite", open: "com.epicgames.launcher://apps/fn%3A4fe7%3AFortnite?action=launch&silent=true"}}
	write(t, filepath.Join(mine, "Dota.url"), "[InternetShortcut]\r\nURL=steam://rungameid/10\r\n")
	write(t, filepath.Join(mine, "Other.url"), "[InternetShortcut]\r\nURL=steam://rungameid/1086940\r\n")
	write(t, filepath.Join(mine, "Fortnite.url"), "[InternetShortcut]\r\nURL=com.epicgames.launcher://apps/fn%3A4fe7%3AFortnite?action=launch&silent=true\r\n")
	write(t, filepath.Join(mine, "Minecraft.lnk"), "x")
	write(t, filepath.Join(all, "Minecraft.lnk"), "x")
	write(t, filepath.Join(all, "notes.txt"), "x")
	var n []string
	for _, g := range shortcuts([]string{mine, all, filepath.Join(all, "missing")}, listed) {
		n = append(n, g.Name)
	}
	if got := strings.Join(n, "|"); got != "Minecraft|Other" {
		t.Fatal(got)
	}
}

func TestBrokenSteamFilesAreRefusedWithoutHanging(t *testing.T) {
	for _, s := range []string{`"a" {`, `}`, `"a" "b`, `{`, `"a" }`, strings.Repeat(`"a" {`, 100), "\"a\\"} {
		if _, err := parseVDF(s); err == nil {
			t.Errorf("%q was accepted", s)
		}
	}
}

func testLibrary(opened *[]string) *Library {
	return &Library{
		Find: func() []Game { return []Game{{ID: "steam:730", Name: "CS", open: "steam://rungameid/730"}} },
		Open: func(s string) error {
			if s != "steam://rungameid/730" {
				return errors.New("not from the list")
			}
			*opened = append(*opened, s)
			return nil
		},
		Logf: func(string, ...any) {},
	}
}

func TestOnlyTheAppOfTheSameUserGetsAnAnswer(t *testing.T) {
	var opened []string
	allowed := true
	h := testLibrary(&opened).Handler(func(net.Addr) bool { return allowed }, gamesPort)
	ask := func(method, path, host, header string) int {
		r := httptest.NewRequest(method, "http://"+host+path, nil)
		if header != "" {
			r.Header.Set(gamesHeader, header)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w.Code
	}
	const here = "127.0.0.1:47812"
	for _, c := range []struct {
		method, path, host, header string
		want                       int
	}{
		{"GET", "/games", here, "1", 200},
		{"GET", "/games", here, "", 403},                  // a web page cannot send the header
		{"GET", "/games", "evil.example:47812", "1", 403}, // a web address that points at this PC
		{"OPTIONS", "/games/open", here, "", 403},         // a browser asking whether it may
		{"GET", "/games/open?id=steam:730", here, "1", 405},
		{"POST", "/games/open?id=steam:999", here, "1", 404},
		{"POST", "/games/open?id=C:/Windows/System32/calc.exe", here, "1", 404},
		{"GET", "/games/art?id=steam:730", here, "1", 404}, // no picture
		{"POST", "/games/open?id=steam:730", here, "1", 204},
	} {
		if got := ask(c.method, c.path, c.host, c.header); got != c.want {
			t.Errorf("%s %s host %s header %q: %d, want %d", c.method, c.path, c.host, c.header, got, c.want)
		}
	}
	allowed = false
	if got := ask("POST", "/games/open?id=steam:730", here, "1"); got != 403 {
		t.Error("another user got", got)
	}
	if len(opened) != 1 {
		t.Error("opened", opened)
	}
}

func TestGameErrorsInTheLogHoldNoPath(t *testing.T) {
	const secretPath = `C:\Users\alice\AppData\Local\Antcloud\cover.jpg`
	var logs []string
	l := &Library{
		Find: func() []Game {
			return []Game{{ID: "steam:1", Name: "One", open: secretPath, picture: func() ([]byte, string, error) {
				return nil, "", &os.PathError{Op: "open", Path: secretPath, Err: os.ErrPermission}
			}}}
		},
		Open: func(string) error {
			return &os.PathError{Op: "open", Path: secretPath, Err: os.ErrNotExist}
		},
		Logf: func(format string, args ...any) { logs = append(logs, fmt.Sprintf(format, args...)) },
	}
	h := l.Handler(func(net.Addr) bool { return true })
	ask := func(method, path string) int {
		r := httptest.NewRequest(method, "http://127.0.0.1:47812"+path, nil)
		r.Header.Set(gamesHeader, "1")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w.Code
	}
	if code := ask("GET", "/games/art?id=steam:1"); code != 404 {
		t.Fatalf("art: %d, want 404", code)
	}
	if code := ask("POST", "/games/open?id=steam:1"); code != 500 {
		t.Fatalf("open: %d, want 500", code)
	}
	all := strings.Join(logs, "\n")
	for _, bad := range []string{"Users", "alice", "AppData", "cover.jpg", `\`} {
		if strings.Contains(all, bad) {
			t.Errorf("log holds %q: %q", bad, all)
		}
	}
	if !strings.Contains(all, "picture steam:1: not allowed") || !strings.Contains(all, "open steam:1: not found") {
		t.Errorf("log does not hold the id and a short reason: %q", all)
	}
}

func TestGamesHostMustUseTheConfiguredPort(t *testing.T) {
	var opened []string
	port := gamesPort + 1234
	h := testLibrary(&opened).Handler(func(net.Addr) bool { return true }, port)
	for _, c := range []struct {
		host string
		want int
	}{
		{addr(pcAddr, port), 200},
		{addr(pcAddr, gamesPort), 403},
	} {
		r := httptest.NewRequest("GET", "http://"+c.host+"/games", nil)
		r.Header.Set(gamesHeader, "1")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != c.want {
			t.Errorf("host %s: %d, want %d", c.host, w.Code, c.want)
		}
	}
}

// The whole way: the app's request goes through the link to the cloud PC.
func TestGamesThroughTheLink(t *testing.T) {
	url := startServer(t, true)
	port := testPort(gamesPort)
	var opened []string
	run := func(mode string, tcp []int, games *Library) *Link {
		addr := cloudAddr
		if mode == modeClient {
			addr = pcAddr
		}
		l := &Link{Mode: mode, Dir: t.TempDir(), LocalAddr: addr, ControlURL: url, TCP: tcp, Games: games, GamesPort: port, Logf: t.Logf}
		runLink(t, l)
		return l
	}
	run(modeHost, nil, testLibrary(&opened))
	pc := run(modeClient, []int{port}, nil)
	waitState(t, pc, stateConnected, 30*time.Second)

	ask := func(method, path string) (int, string, error) {
		r, _ := http.NewRequest(method, "http://"+addr(pcAddr, port)+path, nil)
		r.Header.Set(gamesHeader, "1")
		c := http.Client{Timeout: 5 * time.Second}
		res, err := c.Do(r)
		if err != nil {
			return 0, "", err
		}
		defer res.Body.Close()
		b, err := io.ReadAll(res.Body)
		return res.StatusCode, string(b), err
	}
	var body string
	eventually(t, 15*time.Second, "list", func() (err error) { _, body, err = ask("GET", "/games"); return })
	var list struct {
		Version int
		Games   []Game
	}
	if json.Unmarshal([]byte(body), &list) != nil || list.Version != 1 || names(list.Games) != "steam:730=CS" || strings.Contains(body, "rungameid") {
		t.Fatal(body)
	}
	if code, _, err := ask("POST", "/games/open?id=steam:730"); code != 204 || err != nil || len(opened) != 1 {
		t.Fatal(code, err, opened)
	}
}
