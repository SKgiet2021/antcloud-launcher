package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
)

const (
	// gamesPort only exists inside the link: on the cloud PC no program and no
	// web page can reach it, only the user's own PC.
	gamesPort   = 47812
	gamesHeader = "X-Antcloud-Link"

	coverWidth = 300
	maxGames   = 400
)

// Game is one entry of the list. The app asks for pictures and starts by ID, so
// nothing outside this list can ever be opened.
type Game struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Source     string `json:"source"`          // steam, epic or shortcut
	Art        string `json:"art,omitempty"`   // changes when the picture does; empty means no picture
	Shape      string `json:"shape,omitempty"` // tall, wide or icon
	LastPlayed int64  `json:"lastPlayed,omitempty"`

	open    string // what Windows is asked to open
	picture func() ([]byte, string, error)
}

// Library answers the app's questions about the games on this PC.
type Library struct {
	Find func() []Game
	Open func(string) error
	Logf func(string, ...any)
	PC   *PC // optional PC actions on the same port

	mu    sync.Mutex
	games map[string]Game
}

func (l *Library) scan() []Game {
	games := l.Find()
	sort.SliceStable(games, func(i, j int) bool {
		if games[i].LastPlayed != games[j].LastPlayed {
			return games[i].LastPlayed > games[j].LastPlayed
		}
		return strings.ToLower(games[i].Name) < strings.ToLower(games[j].Name)
	})
	if len(games) > maxGames {
		games = games[:maxGames]
	}
	known := make(map[string]Game, len(games))
	for _, g := range games {
		known[g.ID] = g
	}
	l.mu.Lock()
	l.games = known
	l.mu.Unlock()
	return games
}

func (l *Library) byID(id string) (Game, bool) {
	l.mu.Lock()
	g, ok := l.games[id]
	l.mu.Unlock()
	if !ok { // after a restart, before anyone asked for the list
		l.scan()
		l.mu.Lock()
		g, ok = l.games[id]
		l.mu.Unlock()
	}
	return g, ok
}

// Handler serves the list. A web page open on the user's PC can also reach that
// PC's 127.0.0.1, so a header no page can send and the exact address are required.
// An optional port overrides the fixed one, for tests.
func (l *Library) Handler(allow func(net.Addr) bool, ports ...int) http.Handler {
	port := gamesPort
	if len(ports) > 0 {
		port = ports[0]
	}
	mux := http.NewServeMux()
	if l.PC != nil {
		l.PC.routes(mux)
	}
	mux.HandleFunc("GET /games", func(w http.ResponseWriter, r *http.Request) {
		games := l.scan()
		if games == nil {
			games = []Game{}
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"version": 1, "games": games})
	})
	mux.HandleFunc("GET /games/art", func(w http.ResponseWriter, r *http.Request) {
		g, ok := l.byID(r.URL.Query().Get("id"))
		if !ok || g.picture == nil {
			http.NotFound(w, r)
			return
		}
		data, kind, err := g.picture()
		if err != nil {
			l.Logf("picture %s: %s", g.ID, gameReason(err))
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", kind)
		_, _ = w.Write(data)
	})
	mux.HandleFunc("POST /games/open", func(w http.ResponseWriter, r *http.Request) {
		g, ok := l.byID(r.URL.Query().Get("id"))
		if !ok {
			http.NotFound(w, r)
			return
		}
		if err := l.Open(g.open); err != nil {
			l.Logf("open %s: %s", g.ID, gameReason(err))
			http.Error(w, "Windows could not open it", http.StatusInternalServerError)
			return
		}
		l.Logf("opened %s", g.ID)
		w.WriteHeader(http.StatusNoContent)
	})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get(gamesHeader) != "1" || r.Host != "127.0.0.1:"+strconv.Itoa(port) ||
			!allow(textAddr(r.RemoteAddr)) {
			http.Error(w, "not allowed", http.StatusForbidden)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

type textAddr string

func (textAddr) Network() string  { return "tcp" }
func (a textAddr) String() string { return string(a) }

// gameReason is a short cause for the log, never an error that carries a path.
func gameReason(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return "not found"
	case errors.Is(err, os.ErrPermission):
		return "not allowed"
	case errors.Is(err, image.ErrFormat):
		return "not a picture"
	}
	return "failed"
}

// steamGames reads the lists Steam keeps in plain files.
func steamGames(steam string) []Game {
	if steam == "" {
		return nil
	}
	folders := []string{steam}
	if v, err := readVDF(filepath.Join(steam, "steamapps", "libraryfolders.vdf")); err == nil {
		for _, entry := range v.child("libraryfolders").kids {
			if p := entry.child("path").text; p != "" {
				folders = append(folders, p)
			}
		}
	}
	var games []Game
	seen := map[string]bool{}
	for _, folder := range folders {
		files, _ := filepath.Glob(filepath.Join(escapeGlob(folder), "steamapps", "appmanifest_*.acf"))
		for _, file := range files {
			v, err := readVDF(file)
			if err != nil {
				continue
			}
			app := v.child("appstate")
			id, name := app.child("appid").text, app.child("name").text
			flags, _ := strconv.Atoi(app.child("stateflags").text)
			if _, err := strconv.ParseUint(id, 10, 64); err != nil || name == "" || seen[id] ||
				flags&4 == 0 || isSteamTool(id, name) {
				continue
			}
			seen[id] = true
			g := Game{ID: "steam:" + id, Name: name, Source: "steam", open: "steam://rungameid/" + id}
			g.LastPlayed, _ = strconv.ParseInt(app.child("lastplayed").text, 10, 64)
			if art, shape := steamArt(steam, id); art != "" {
				g.setFile(art, shape)
			}
			games = append(games, g)
		}
	}
	return games
}

func isSteamTool(id, name string) bool {
	return id == "228980" || strings.HasPrefix(name, "Proton ") || strings.HasPrefix(name, "Steam Linux Runtime")
}

// steamArt looks for the picture Steam shows in its library. Where it is kept
// has changed over the years.
func steamArt(steam, id string) (path, shape string) {
	cache := filepath.Join(steam, "appcache", "librarycache")
	for _, kind := range []struct {
		shape string
		names []string
	}{
		{"tall", []string{"library_600x900.jpg", "library_capsule.jpg"}},
		{"wide", []string{"library_header.jpg", "header.jpg"}},
	} {
		for _, name := range kind.names {
			for _, pattern := range []string{
				filepath.Join(id, name), filepath.Join(id, "*", name), id + "_" + name,
			} {
				if m, _ := filepath.Glob(filepath.Join(escapeGlob(cache), pattern)); len(m) > 0 {
					return m[0], kind.shape
				}
			}
		}
	}
	return "", ""
}

// setFile uses a picture file, made small enough for the list.
func (g *Game) setFile(path, shape string) {
	fi, err := os.Stat(path)
	if err != nil {
		return
	}
	g.Shape = shape
	g.Art = tag(path, strconv.FormatInt(fi.ModTime().Unix(), 10))
	g.picture = func() ([]byte, string, error) {
		f, err := os.Open(path)
		if err != nil {
			return nil, "", err
		}
		defer f.Close()
		img, _, err := image.Decode(f)
		if err != nil {
			return nil, "", err
		}
		var b bytes.Buffer
		err = jpeg.Encode(&b, shrink(img, coverWidth), &jpeg.Options{Quality: 82})
		return b.Bytes(), "image/jpeg", err
	}
}

// epicGames reads the Epic launcher's own list. programData is C:\ProgramData.
func epicGames(programData string) []Game {
	files, _ := filepath.Glob(filepath.Join(escapeGlob(programData),
		"Epic", "EpicGamesLauncher", "Data", "Manifests", "*.item"))
	var games []Game
	seen := map[string]bool{}
	for _, file := range files {
		data, err := os.ReadFile(file)
		if err != nil {
			continue
		}
		var m struct {
			DisplayName, AppName, MainGameAppName string
			CatalogNamespace, CatalogItemId       string
			InstallLocation, LaunchExecutable     string
			AppCategories                         []string
			IsIncomplete                          bool `json:"bIsIncompleteInstall"`
		}
		if json.Unmarshal(data, &m) != nil || m.AppName == "" || m.DisplayName == "" || m.IsIncomplete || seen[m.AppName] {
			continue
		}
		if m.MainGameAppName != "" && m.MainGameAppName != m.AppName { // an add-on
			continue
		}
		if len(m.AppCategories) > 0 && !contains(m.AppCategories, "games") {
			continue
		}
		seen[m.AppName] = true
		app := m.AppName
		if m.CatalogNamespace != "" && m.CatalogItemId != "" {
			app = m.CatalogNamespace + ":" + m.CatalogItemId + ":" + m.AppName
		}
		g := Game{ID: "epic:" + m.AppName, Name: m.DisplayName, Source: "epic",
			open: "com.epicgames.launcher://apps/" + url.QueryEscape(app) + "?action=launch&silent=true"}
		if m.InstallLocation != "" && m.LaunchExecutable != "" {
			g.setIcon(filepath.Join(m.InstallLocation, filepath.FromSlash(m.LaunchExecutable)))
		}
		games = append(games, g)
	}
	return games
}

// shortcuts lists the desktop, which covers every other launcher. Shortcuts to
// games that are already listed are left out.
func shortcuts(desktops []string, listed []Game) []Game {
	var games []Game
	seen := map[string]bool{}
	for _, dir := range desktops {
		entries, _ := os.ReadDir(dir)
		for _, e := range entries {
			ext := strings.ToLower(filepath.Ext(e.Name()))
			name := strings.TrimSuffix(e.Name(), filepath.Ext(e.Name()))
			if e.IsDir() || (ext != ".lnk" && ext != ".url") || seen[strings.ToLower(name)] {
				continue
			}
			path := filepath.Join(dir, e.Name())
			if ext == ".url" && alreadyListed(path, listed) {
				continue
			}
			seen[strings.ToLower(name)] = true
			g := Game{ID: "link:" + tag(strings.ToLower(path)), Name: name, Source: "shortcut", open: path}
			g.setIcon(path)
			games = append(games, g)
		}
	}
	return games
}

func alreadyListed(path string, listed []Game) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	text := strings.ToLower(string(data))
	for _, g := range listed {
		target := strings.ToLower(g.open)
		if app, _, ok := strings.Cut(target, "?"); ok {
			target = app
		}
		at := strings.Index(text, target)
		if at < 0 {
			continue
		}
		// steam://rungameid/10 must not match steam://rungameid/1086940
		rest := text[at+len(target):]
		if rest == "" || rest[0] < '0' || rest[0] > '9' {
			return true
		}
	}
	return false
}

func (g *Game) setIcon(path string) {
	fi, err := os.Stat(path)
	if err != nil {
		return
	}
	g.Shape = "icon"
	g.Art = tag(path, strconv.FormatInt(fi.ModTime().Unix(), 10))
	g.picture = func() ([]byte, string, error) {
		data, err := fileIcon(path)
		return data, "image/png", err
	}
}

func tag(parts ...string) string {
	h := sha256.Sum256([]byte(strings.Join(parts, "\x00")))
	return hex.EncodeToString(h[:8])
}

func contains(list []string, want string) bool {
	for _, s := range list {
		if s == want {
			return true
		}
	}
	return false
}

// escapeGlob keeps a folder name like "Games [old]" from being read as a pattern.
// Windows has no escape character, so such a letter matches any letter instead.
func escapeGlob(path string) string { return strings.ReplaceAll(path, "[", "?") }

// shrink averages the pixels of a picture down to the given width.
func shrink(src image.Image, width int) image.Image {
	b := src.Bounds()
	if b.Dx() <= width || b.Dy() == 0 {
		return src
	}
	height := max(1, b.Dy()*width/b.Dx())
	dst := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := range height {
		y0, y1 := b.Min.Y+y*b.Dy()/height, b.Min.Y+(y+1)*b.Dy()/height
		for x := range width {
			x0, x1 := b.Min.X+x*b.Dx()/width, b.Min.X+(x+1)*b.Dx()/width
			var r, g, bl, n uint32
			for sy := y0; sy < y1; sy++ {
				for sx := x0; sx < x1; sx++ {
					pr, pg, pb, _ := src.At(sx, sy).RGBA()
					r, g, bl, n = r+pr>>8, g+pg>>8, bl+pb>>8, n+1
				}
			}
			if n > 0 {
				dst.SetRGBA(x, y, color.RGBA{uint8(r / n), uint8(g / n), uint8(bl / n), 255})
			}
		}
	}
	return dst
}

// vdf is one node of Steam's own text format: a name with either text or children.
type vdf struct {
	name, text string
	kids       []*vdf
}

var noVDF = &vdf{}

func (v *vdf) child(name string) *vdf {
	for _, k := range v.kids {
		if k.name == name {
			return k
		}
	}
	return noVDF
}

func readVDF(path string) (*vdf, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return parseVDF(string(data))
}

func parseVDF(s string) (*vdf, error) {
	root := &vdf{}
	stack := []*vdf{root}
	name, haveName := "", false
	for i := 0; i < len(s); i++ {
		top := stack[len(stack)-1]
		switch c := s[i]; {
		case c == '"':
			var b strings.Builder
			for i++; i < len(s) && s[i] != '"'; i++ {
				if s[i] == '\\' && i+1 < len(s) {
					i++
					switch s[i] {
					case 'n':
						b.WriteByte('\n')
						continue
					case 't':
						b.WriteByte('\t')
						continue
					}
				}
				b.WriteByte(s[i])
			}
			if i >= len(s) {
				return nil, errors.New("text without an end")
			}
			if haveName {
				top.kids = append(top.kids, &vdf{name: name, text: b.String()})
				haveName = false
			} else {
				name, haveName = strings.ToLower(b.String()), true
			}
		case c == '{':
			if !haveName || len(stack) > 50 {
				return nil, errors.New("unexpected {")
			}
			k := &vdf{name: name}
			top.kids = append(top.kids, k)
			stack = append(stack, k)
			haveName = false
		case c == '}':
			if len(stack) == 1 || haveName {
				return nil, errors.New("unexpected }")
			}
			stack = stack[:len(stack)-1]
		case c == '/' && i+1 < len(s) && s[i+1] == '/':
			for i < len(s) && s[i] != '\n' {
				i++
			}
		}
	}
	if len(stack) != 1 {
		return nil, errors.New("missing }")
	}
	return root, nil
}
