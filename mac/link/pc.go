package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	pcKeyHeader = "X-Antcloud-Key"

	pcMaxBody    = 4096
	pcMinKey     = 32
	pcMaxKey     = 128
	pcMaxName    = 40
	pcMaxURL     = 2000
	pcMaxList    = 60
	pcMaxSuggest = 5

	// Wrong keys from one caller: after this many in the window, 429 for a minute.
	pcKeyFailMax    = 20
	pcKeyFailWindow = time.Minute
	pcKeyLockout    = time.Minute

	pcPairQuiet = 30 * time.Second
	pcPairWait  = 65 * time.Second // a little shorter than the Mac's 70 seconds
	pcPairGrace = 500 * time.Millisecond
	pcAppCache  = 10 * time.Minute
	pcAppFresh  = 5 * time.Second

	pcControlsMode    = "read-controls" // hidden mode of this program: JSON on stdout
	pcControlsTimeout = 1500 * time.Millisecond
	pcControlsRead    = 1200 * time.Millisecond // then what was read so far is the answer
	pcControlLimit    = 300
	pcControlNameMax  = 80

	pcTaskbarLimit = 60
	pcTaskbarRead  = 450 * time.Millisecond // the taskbar never holds up the front window
	// Short: after a click the icon's name must say what is true now ("Speakers: Muted").
	pcTaskbarCache = 300 * time.Millisecond
)

// pcCan is what this helper can do beyond its first version.
var pcCan = []string{"files", "fields", "taskbar", "news", "send_to_mac", "outbox"}

// The only folders that can be listed or opened.
var pcFolders = []string{"Desktop", "Documents", "Downloads", "Pictures", "Music", "Videos"}

// App is one program from the Start menu. Only its name is shown; the ID is
// kept here so the Mac never chooses what to run.
type App struct {
	Name string
	id   string
}

// Window is one visible top-level window on the PC.
type Window struct {
	Title  string
	handle uintptr
	State  string // full, minimized, left, right, a quarter like top_left, or normal
	Front  bool   // is the window in front
	own    bool   // a window of this helper itself
}

// pcBorders are the invisible edges around a window's visible frame.
type pcBorders struct{ Left, Top, Right, Bottom int32 }

const pcStateTol int32 = 12

// pcPlaceRect is the work area, place and invisible border of a window turned
// into the rectangle Windows needs. The visible frame fills the half or quarter
// exactly; halves of an odd width share the middle pixel line and leave no gap.
func pcPlaceRect(work pcRect, where string, borders pcBorders) (pcRect, bool) {
	w, h := work.right-work.left, work.bottom-work.top
	if w <= 0 || h <= 0 {
		return pcRect{}, false
	}
	midX, midY := work.left+w/2, work.top+h/2
	var r pcRect
	switch where {
	case "left":
		r = pcRect{left: work.left, top: work.top, right: midX, bottom: work.bottom}
	case "right":
		r = pcRect{left: midX, top: work.top, right: work.right, bottom: work.bottom}
	case "top_left":
		r = pcRect{left: work.left, top: work.top, right: midX, bottom: midY}
	case "top_right":
		r = pcRect{left: midX, top: work.top, right: work.right, bottom: midY}
	case "bottom_left":
		r = pcRect{left: work.left, top: midY, right: midX, bottom: work.bottom}
	case "bottom_right":
		r = pcRect{left: midX, top: midY, right: work.right, bottom: work.bottom}
	default:
		return pcRect{}, false
	}
	return pcRect{
		left:   r.left - borders.Left,
		top:    r.top - borders.Top,
		right:  r.right + borders.Right,
		bottom: r.bottom + borders.Bottom,
	}, true
}

// pcWindowState names what a window's visible rectangle is, within 12 pixels.
func pcWindowState(r, work pcRect) string {
	if r.right <= work.left || r.left >= work.right || r.bottom <= work.top || r.top >= work.bottom {
		return "minimized"
	}
	near := func(a, b int32) bool {
		d := a - b
		if d < 0 {
			d = -d
		}
		return d <= pcStateTol
	}
	if near(r.left, work.left) && near(r.top, work.top) && near(r.right, work.right) && near(r.bottom, work.bottom) {
		return "full"
	}
	midX, midY := work.left+(work.right-work.left)/2, work.top+(work.bottom-work.top)/2
	fullHeight := near(r.top, work.top) && near(r.bottom, work.bottom)
	topHalf := near(r.top, work.top) && near(r.bottom, midY)
	bottomHalf := near(r.top, midY) && near(r.bottom, work.bottom)
	side := ""
	switch {
	case near(r.left, work.left) && near(r.right, midX):
		side = "left"
	case near(r.right, work.right) && near(r.left, midX):
		side = "right"
	default:
		return "normal"
	}
	// A quarter is not a half: who asked for the half has to see the difference.
	switch {
	case fullHeight:
		return side
	case topHalf:
		return "top_" + side
	case bottomHalf:
		return "bottom_" + side
	}
	return "normal"
}

// pcStateWords says a window state in a sentence.
func pcStateWords(state string) string {
	switch state {
	case "full":
		return "full screen"
	case "minimized":
		return "minimized"
	case "left":
		return "on the left half"
	case "right":
		return "on the right half"
	case "top_left", "top_right", "bottom_left", "bottom_right":
		return "in the " + strings.Replace(state, "_", " ", 1) + " quarter"
	case "normal":
		return "normal"
	}
	return state
}

var (
	errPCResize    = errors.New("the window cannot be resized")
	errPCMaximize  = errors.New("the window cannot be maximized")
	errPCProtected = errors.New("the window is protected")
)

// ControlView is what Windows reads from the front window before the answer
// is shaped: the title, the primary monitor in physical pixels and the UIA
// elements in it.
type ControlView struct {
	Window string
	Width  int
	Height int
	Items  []RawControl
	// Partial is true when not everything in the window was looked at.
	Partial bool
	Why     string // why there is nothing to see, as one of the pcWhy texts

	// Taskbar is what the taskbar and its open tray overflow show. Key names
	// the taskbar windows and their rectangles, so the same list can be reused.
	Taskbar       []RawControl
	TaskbarKey    string
	TaskbarDone   bool // the taskbar was read; an empty list is a real answer
	TaskbarCached bool // the helper skipped the taskbar because the key matched
}

const (
	pcWhyLocked  = "The PC is locked, or Windows asks for permission. A person has to answer that on the PC."
	pcWhyNothing = "No window is in front."
	pcWhyAdmin   = "The program in front has administrator rights or is protected, so Windows hides most or all of its controls."
)

// RawControl is one element from UI Automation, with its rectangle in physical
// pixels. Its Name is only ever safe to show: the control's own name, a
// fallback taken from its help or description text or a readable AutomationId,
// or a separate label for an edit field or combo box; never what stands in a
// field, and empty for a password field.
type RawControl struct {
	Type                     int32
	Name                     string
	FromLabel                bool   // Name came from LabeledBy, not from the field itself
	OwnName                  bool   // Name is safe for the field: its own or a fallback checked against its value
	label                    string // test stand-in for the LabeledBy label's name
	helpText                 string // test stand-in for cached HelpText
	fullDescription          string // test stand-in for cached FullDescription
	legacyName               string // test stand-in for cached LegacyIAccessible Name
	legacyDescription        string // test stand-in for cached LegacyIAccessible Description
	legacyHelp               string // test stand-in for cached LegacyIAccessible Help
	automationId             string // test stand-in for cached AutomationId
	value                    string // test stand-in for the cached ValueValue
	valueOK                  bool   // test stand-in: the cached value could be read
	valuePattern             bool   // test stand-in for IsValuePatternAvailable
	readOnly                 bool   // test stand-in for ValueIsReadOnly
	Left, Top, Right, Bottom float64
	Enabled                  bool
	Offscreen                bool
	Password                 bool
	Toggle                   bool // the toggle pattern is available
	ToggleOn                 bool
	Selection                bool // a selection state is available
	Selected                 bool
}

// PC carries out the small fixed set of actions the Mac may ask for. Every
// Windows call is a field so the tests need no Windows.
type PC struct {
	Ask         func(name string, alreadyPaired bool) bool
	AskCtx      func(ctx context.Context, name string, alreadyPaired bool) bool
	Apps        func() ([]App, error)
	OpenApp     func(App) error
	Windows     func() []Window
	Show        func(Window) error
	Place       func(Window, string) (string, error)
	Version     int // 10 or 11, 0 when unknown
	Folder      func(name string) (string, error)
	Open        func(string) error
	BinCount    func() (int, error)
	BinInfo     func() (int, int64, error)
	BinSnapshot func() (string, error)
	EmptyBin    func(snapshot string) error
	binSnapCtx  func(context.Context) (string, error)
	emptyBinCtx func(context.Context, string) error
	Recycle     func(path string) error
	MoveFile    func(from, to string) error
	RenameFile  func(from, to string) error
	Free        func(string) (uint64, error)
	fileByID    func(job *pcShellJob, from, to, id string) error
	Volume      func() (int, bool, error)
	SetVolume   func(int) error
	Mute        func(bool) error
	Dark        func(bool) error
	Controls    func(context.Context) (ControlView, error)
	Fields      func(context.Context, FieldRequest) (FieldResult, error)
	Games       *Library
	NewsSource  newsSource

	Dir  string
	Logf func(string, ...any)

	mu           sync.Mutex
	pairing      bool
	lastNo       time.Time
	keyLoaded    bool
	keyHash      string // SHA-256 of the paired key, as hex
	keyTries     map[string]*pcKeyTries
	appCache     []App
	appAt        time.Time
	appsMu       sync.Mutex
	now          func() time.Time // tests can move the clock
	later        func(func())     // tests do it at once
	controlsWait time.Duration    // tests can shorten the 1500 ms limit
	fieldsWait   time.Duration    // tests can shorten the 4 s limit
	pairWait     time.Duration    // tests can shorten the pairing question

	// One read of the controls at a time. It runs in a helper copy of this
	// program that is killed when the time is up, so nothing stays behind.
	controlsBusy bool

	taskbarKey   string
	taskbarItems []RawControl
	taskbarAt    time.Time

	newsMu      sync.Mutex
	newsWatcher *newsFeed
	measurement measureGate
}

// pcKeyTries remembers one caller's wrong keys.
type pcKeyTries struct {
	fails []time.Time
	until time.Time
}

func newPC(dir string, logf func(string, ...any), library *Library) *PC {
	return &PC{
		AskCtx:      askPC,
		Apps:        pcApps,
		OpenApp:     openPCApp,
		Windows:     pcWindowsDetailed,
		Show:        showPCWindow,
		Place:       placePCWindow,
		Version:     pcVersion(),
		Folder:      pcFolder,
		Open:        pcOpen,
		BinInfo:     pcBinInfo,
		binSnapCtx:  pcBinSnapshot,
		emptyBinCtx: pcEmptyBin,
		Recycle:     pcRecycle,
		MoveFile:    pcMoveFile,
		RenameFile:  pcRenameFile,
		Free:        outboxDiskFree,
		fileByID:    pcFileByID,
		Volume:      pcVolume,
		SetVolume:   pcSetVolume,
		Mute:        pcMute,
		Dark:        pcDark,
		Controls:    controlsFromHelper,
		Fields:      fieldsFromHelper,
		Games:       library,
		NewsSource:  pcNewsSource(),
		Dir:         dir,
		Logf:        logf,
		later:       func(f func()) { go f() },
	}
}

func (p *PC) nowTime() time.Time {
	if p.now != nil {
		return p.now()
	}
	return time.Now()
}

func (p *PC) logAct(act, name string) {
	if p.Logf == nil {
		return
	}
	if name != "" {
		p.Logf("pc %s %s", act, name)
		return
	}
	p.Logf("pc %s", act)
}

// routes adds the PC answers to the games listener. The same header, Host and
// user checks wrap them in Library.Handler.
func (p *PC) routes(mux *http.ServeMux) {
	mux.HandleFunc("GET /pc/about", p.about)
	mux.HandleFunc("POST /pc/pair", p.pair)
	mux.HandleFunc("GET /pc/lists", p.withKey(p.lists))
	mux.HandleFunc("GET /pc/controls", p.withKey(p.controls))
	mux.HandleFunc("GET /pc/news", p.withKey(p.news))
	mux.HandleFunc("POST /pc/do", p.withKey(p.do))
	mux.HandleFunc("POST /pc/measure", p.withKey(p.measurement.start))
}

func pcWrite(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func pcSay(w http.ResponseWriter, code int, say string) {
	pcWrite(w, code, map[string]any{"say": say})
}

func pcDoneError(w http.ResponseWriter, code int, msg string) {
	pcWrite(w, code, map[string]any{"error": msg, "done": false})
}

// readBody refuses anything over 4 KB and ignores the Content-Type.
func pcReadBody(w http.ResponseWriter, r *http.Request) ([]byte, bool) {
	return pcReadBodyLimit(w, r, pcMaxBody)
}

func pcReadBodyLimit(w http.ResponseWriter, r *http.Request, max int64) ([]byte, bool) {
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, max))
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			pcSay(w, http.StatusBadRequest, "The request is too large.")
		} else {
			pcSay(w, http.StatusBadRequest, "The request could not be read.")
		}
		return nil, false
	}
	return body, true
}

func (p *PC) withKey(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		paired, ok, limited := p.keyCheck(pcSource(r), r.Header.Get(pcKeyHeader))
		if !paired {
			pcSay(w, http.StatusUnauthorized, "A paired key is needed.")
			return
		}
		if !ok {
			if limited {
				pcSay(w, http.StatusTooManyRequests, "Too many wrong keys; try again in a minute.")
				return
			}
			pcSay(w, http.StatusUnauthorized, "A paired key is needed.")
			return
		}
		next(w, r)
	}
}

func pcSource(r *http.Request) string {
	if host, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		return host
	}
	return r.RemoteAddr
}

// keyState reports whether any key is paired and whether this one is it. Only
// hashes are kept, so a stolen file cannot be used as a key. A wrong length is
// refused before anything is hashed.
func (p *PC) keyState(key string) (paired, ok bool) {
	p.mu.Lock()
	stored := p.storedLocked()
	p.mu.Unlock()
	if stored == "" {
		return false, false
	}
	if key == "" {
		return true, false
	}
	if len(key) < pcMinKey || len(key) > pcMaxKey {
		return true, false
	}
	sum := sha256.Sum256([]byte(key))
	got := hex.EncodeToString(sum[:])
	return true, subtle.ConstantTimeCompare([]byte(got), []byte(stored)) == 1
}

// keyCheck also counts wrong keys per caller. A right key always passes, even
// while another caller's mistakes are being slowed down.
func (p *PC) keyCheck(src, key string) (paired, ok, limited bool) {
	paired, ok = p.keyState(key)
	if !paired || ok {
		return paired, ok, false
	}
	now := p.nowTime()
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.keyTries == nil {
		p.keyTries = map[string]*pcKeyTries{}
	}
	t := p.keyTries[src]
	if t == nil {
		if len(p.keyTries) >= 1000 {
			clear(p.keyTries)
		}
		t = &pcKeyTries{}
		p.keyTries[src] = t
	}
	if now.Before(t.until) {
		return true, false, true
	}
	if !t.until.IsZero() { // the minute is over
		t.fails, t.until = nil, time.Time{}
	}
	cutoff := now.Add(-pcKeyFailWindow)
	keep := t.fails[:0]
	for _, at := range t.fails {
		if at.After(cutoff) {
			keep = append(keep, at)
		}
	}
	t.fails = append(keep, now)
	if len(t.fails) >= pcKeyFailMax {
		t.until = now.Add(pcKeyLockout)
		t.fails = nil
	}
	return true, false, false
}

func (p *PC) storedLocked() string {
	if !p.keyLoaded {
		// A file that is busy for a moment is read again the next time.
		b, err := os.ReadFile(filepath.Join(p.Dir, "pc-key"))
		p.keyLoaded = err == nil || errors.Is(err, os.ErrNotExist)
		if err == nil {
			p.keyHash = strings.TrimSpace(string(b))
		}
	}
	return p.keyHash
}

func (p *PC) saveKey(hash string) error {
	if err := os.MkdirAll(p.Dir, 0o700); err != nil {
		return err
	}
	path := filepath.Join(p.Dir, "pc-key")
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(hash), 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func (p *PC) about(w http.ResponseWriter, r *http.Request) {
	paired, ok, limited := p.keyCheck(pcSource(r), r.Header.Get(pcKeyHeader))
	if limited {
		pcSay(w, http.StatusTooManyRequests, "Too many wrong keys; try again in a minute.")
		return
	}
	out := map[string]any{
		"version": 2,
		"paired":  paired,
		"yours":   ok,
		"can":     pcCan,
	}
	if ok {
		// The first list takes Windows seconds: have it ready when it is asked for.
		p.later(func() { _, _ = p.cachedApps() })
		front := ""
		if p.Windows != nil {
			for _, win := range p.Windows() {
				if !pcVendor(win.Title) {
					front = win.Title
					break
				}
			}
		}
		out["windows"] = front
		out["controls"] = true
		out["place_window"] = true
		if p.Volume != nil {
			if v, muted, err := p.Volume(); err == nil {
				out["volume"] = v
				out["muted"] = muted
			}
		}
	}
	pcWrite(w, http.StatusOK, out)
}

func (p *PC) pair(w http.ResponseWriter, r *http.Request) {
	body, ok := pcReadBody(w, r)
	if !ok {
		return
	}
	var req struct {
		Key  string `json:"key"`
		Name string `json:"name"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		pcSay(w, http.StatusBadRequest, "The request is not valid JSON.")
		return
	}
	if !pcValidKey(req.Key) {
		pcSay(w, http.StatusBadRequest, "The key must be 32 to 128 letters, digits, dashes or underscores.")
		return
	}
	name := pcCutName(req.Name)
	if name == "" {
		name = "An app"
	}
	now := p.nowTime()

	p.mu.Lock()
	if p.pairing {
		p.mu.Unlock()
		pcSay(w, http.StatusConflict, "Another question is already open on the PC.")
		return
	}
	if !p.lastNo.IsZero() && now.Sub(p.lastNo) < pcPairQuiet {
		p.mu.Unlock()
		pcSay(w, http.StatusTooManyRequests, "The last request was refused; try again in a moment.")
		return
	}
	alreadyPaired := p.storedLocked() != ""
	p.pairing = true
	p.mu.Unlock()

	wait := pcPairWait
	if p.pairWait > 0 {
		wait = p.pairWait
	}
	ctx, cancel := context.WithTimeout(r.Context(), wait)
	yes := p.askPair(ctx, name, alreadyPaired)
	cancel()

	p.mu.Lock()
	p.pairing = false
	if !yes {
		p.lastNo = p.nowTime()
		p.mu.Unlock()
		pcSay(w, http.StatusForbidden, "The person at the PC said no.")
		return
	}
	if r.Context().Err() != nil { // nobody waits for the yes any more: the Mac paired before stays
		p.mu.Unlock()
		return
	}
	sum := sha256.Sum256([]byte(req.Key))
	hash := hex.EncodeToString(sum[:])
	err := p.saveKey(hash)
	if err != nil {
		p.mu.Unlock()
		pcSay(w, http.StatusInternalServerError, "The key could not be saved.")
		return
	}
	p.keyHash = hash
	p.keyLoaded = true
	p.lastNo = time.Time{}
	p.mu.Unlock()

	p.logAct("pair", "")
	pcWrite(w, http.StatusOK, map[string]any{"paired": true})
}

// askPair waits for the question, but not for ever. No answer is a no, and
// the pairing slot is free once the question has closed.
func (p *PC) askPair(ctx context.Context, name string, alreadyPaired bool) bool {
	if p.AskCtx == nil && p.Ask == nil {
		return false
	}
	done := make(chan bool, 1)
	go func() {
		yes := false
		if p.AskCtx != nil {
			yes = p.AskCtx(ctx, name, alreadyPaired)
		} else {
			yes = p.Ask(name, alreadyPaired)
		}
		done <- yes
	}()
	select {
	case yes := <-done:
		return yes
	case <-ctx.Done():
		// A real question closes itself when the context ends. Give it a
		// moment to do so before the slot is let go.
		grace := time.NewTimer(pcPairGrace)
		defer grace.Stop()
		select {
		case yes := <-done:
			return yes
		case <-grace.C:
			return false
		}
	}
}

// pcPairText is the yes/no question shown on the PC. When a Mac is already
// paired it says so, and that this one takes its place.
func pcPairText(name string, alreadyPaired bool) string {
	text := name + " on your Mac wants to open apps, windows, folders, websites and settings pages on this PC, and to change volume and dark mode.\n\n"
	if alreadyPaired {
		text += "A Mac is already paired with this PC. If you allow this one, it takes that Mac's place and the old key stops working.\n\n"
	}
	return text + "It can also see the titles of open windows, the names of the files in your folders, and the names of the buttons, fields and list entries in the window in front. It can fill in boxes, choose from lists and set ticks in the window in front, and never in a password box. It can search your six folders, rename or move a file between them, send a copy of a file to your Mac, move a file to the Recycle Bin, and empty the Recycle Bin for good.\n\nIt cannot run commands or open a path you type. Allow it?"
}

func pcValidKey(k string) bool {
	if len(k) < pcMinKey || len(k) > pcMaxKey {
		return false
	}
	for i := 0; i < len(k); i++ {
		c := k[i]
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

// pcCutName keeps printable characters only and stops at 40.
func pcCutName(s string) string { return pcCutNameN(s, pcMaxName) }

func pcCutNameN(s string, max int) string {
	var b []rune
	for _, r := range s {
		if !unicode.IsPrint(r) {
			continue
		}
		b = append(b, r)
		if len(b) == max {
			break
		}
	}
	return string(b)
}

// UI Automation control type ids (UIAutomationClient.h).
const (
	uiaButton      = 50000
	uiaCheckBox    = 50002
	uiaComboBox    = 50003
	uiaEdit        = 50004
	uiaHyperlink   = 50005
	uiaListItem    = 50007
	uiaMenuItem    = 50011
	uiaRadioButton = 50013
	uiaSlider      = 50015
	uiaTabItem     = 50019
	uiaTreeItem    = 50024
	uiaSplitButton = 50031
)

func pcControlKind(raw RawControl) (string, bool) {
	if raw.Password { // whatever else the program calls it
		return "password", true
	}
	switch raw.Type {
	case uiaButton:
		if raw.Toggle {
			return "switch", true
		}
		return "button", true
	case uiaCheckBox:
		return "checkbox", true
	case uiaRadioButton:
		return "radio", true
	case uiaSlider:
		return "slider", true
	case uiaTabItem:
		return "tab", true
	case uiaMenuItem:
		return "menu item", true
	case uiaListItem:
		return "list item", true
	case uiaTreeItem:
		return "tree item", true
	case uiaHyperlink:
		return "link", true
	case uiaEdit:
		return "edit", true
	case uiaComboBox:
		return "combo box", true
	case uiaSplitButton:
		return "split button", true
	}
	return "", false
}

// pcControlNameFor is the name /controls shows for a control, and the name
// field acts compare against.
func pcControlNameFor(raw RawControl, kind string) string {
	if raw.Password {
		return ""
	}
	if (kind == "edit" || kind == "combo box") && !raw.FromLabel && !raw.OwnName {
		return ""
	}
	return pcCutNameN(raw.Name, pcControlNameMax)
}

type pcScreen struct {
	Width  int `json:"width"`
	Height int `json:"height"`
}

type pcControlEntry struct {
	ID      int     `json:"id"`
	Kind    string  `json:"kind"`
	Name    string  `json:"name"`
	X       float64 `json:"x"`
	Y       float64 `json:"y"`
	W       float64 `json:"w"`
	H       float64 `json:"h"`
	On      *bool   `json:"on,omitempty"`
	Enabled bool    `json:"enabled"`
}

type pcControlsAnswer struct {
	Window   string           `json:"window"`
	Screen   pcScreen         `json:"screen"`
	Controls []pcControlEntry `json:"controls"`
	Partial  bool             `json:"partial,omitempty"` // there may be more than these
	Say      string           `json:"say,omitempty"`     // why there is nothing to press
	Taskbar  []pcControlEntry `json:"taskbar,omitempty"`
}

// pcFraction turns a length in physical pixels into a 0..1 fraction of the
// primary monitor, rounded to four decimal places.
func pcFraction(v float64) float64 {
	if v < 0 {
		v = 0
	}
	if v > 1 {
		v = 1
	}
	return math.Round(v*10000) / 10000
}

// pcBuildControls is the pure part of GET /pc/controls: filter, sort, scale
// and limit. Windows hands over raw rectangles in physical pixels.
func pcBuildControls(view ControlView) pcControlsAnswer {
	ans := pcControlsAnswer{
		Window:   view.Window,
		Screen:   pcScreen{Width: view.Width, Height: view.Height},
		Controls: []pcControlEntry{},
		Partial:  view.Partial,
		Say:      view.Why,
	}
	if pcVendor(view.Window) {
		ans.Window, ans.Partial = "", false
		return ans
	}
	if view.Width <= 0 || view.Height <= 0 {
		return ans
	}
	monW, monH := float64(view.Width), float64(view.Height)
	type placed struct {
		entry    pcControlEntry
		cy, cx   float64
		original int
	}
	found := make([]placed, 0, len(view.Items))
	elsewhere := 0
	for i, raw := range view.Items {
		kind, ok := pcControlKind(raw)
		if !ok || raw.Offscreen {
			continue
		}
		if raw.Right <= raw.Left || raw.Bottom <= raw.Top {
			continue
		}
		cx := (raw.Left + raw.Right) / 2
		cy := (raw.Top + raw.Bottom) / 2
		// The middle is what gets pressed: it must be on the main screen, whose
		// top left corner is 0, 0. Other screens lie beyond it on any side.
		if cx < 0 || cy < 0 || cx >= monW || cy >= monH {
			elsewhere++
			continue
		}
		e := pcControlEntry{
			Kind:    kind,
			Name:    pcControlNameFor(raw, kind),
			X:       pcFraction(cx / monW),
			Y:       pcFraction(cy / monH),
			W:       pcFraction((raw.Right - raw.Left) / monW),
			H:       pcFraction((raw.Bottom - raw.Top) / monH),
			Enabled: raw.Enabled,
		}
		if raw.Toggle {
			on := raw.ToggleOn
			e.On = &on
		} else if raw.Selection {
			on := raw.Selected
			e.On = &on
		}
		found = append(found, placed{entry: e, cy: cy, cx: cx, original: i})
	}
	if len(found) == 0 && elsewhere > 0 && ans.Say == "" {
		ans.Say = "The window in front is not on the main screen."
	}
	sort.SliceStable(found, func(i, j int) bool {
		if found[i].cy != found[j].cy {
			return found[i].cy < found[j].cy
		}
		if found[i].cx != found[j].cx {
			return found[i].cx < found[j].cx
		}
		return found[i].original < found[j].original
	})
	for i := range found {
		if len(ans.Controls) == pcControlLimit {
			ans.Partial = true
			break
		}
		e := found[i].entry
		e.ID = len(ans.Controls) + 1
		ans.Controls = append(ans.Controls, e)
	}
	ans.Taskbar = pcBuildTaskbar(view, len(ans.Controls))
	return ans
}

// pcTaskbarKinds are the control kinds asked for and kept on the taskbar:
// things one can press, not fields.
var pcTaskbarKinds = []int32{uiaButton, uiaCheckBox, uiaRadioButton, uiaSlider, uiaTabItem,
	uiaMenuItem, uiaListItem, uiaTreeItem, uiaHyperlink, uiaSplitButton}

func pcTaskbarKind(kind string) bool {
	switch kind {
	case "button", "switch", "checkbox", "radio", "slider", "tab", "menu item",
		"list item", "tree item", "link", "split button":
		return true
	}
	return false
}

// pcBuildTaskbar shapes the taskbar controls like the front window's and
// numbers them on after those, so no id appears twice.
func pcBuildTaskbar(view ControlView, base int) []pcControlEntry {
	if len(view.Taskbar) == 0 || view.Width <= 0 || view.Height <= 0 {
		return nil
	}
	monW, monH := float64(view.Width), float64(view.Height)
	type placed struct {
		entry    pcControlEntry
		cy, cx   float64
		original int
	}
	found := make([]placed, 0, len(view.Taskbar))
	for i, raw := range view.Taskbar {
		kind, ok := pcControlKind(raw)
		if !ok || !pcTaskbarKind(kind) || raw.Offscreen || pcVendor(raw.Name) {
			continue
		}
		if raw.Right <= raw.Left || raw.Bottom <= raw.Top {
			continue
		}
		cx := (raw.Left + raw.Right) / 2
		cy := (raw.Top + raw.Bottom) / 2
		if cx < 0 || cy < 0 || cx >= monW || cy >= monH {
			continue
		}
		e := pcControlEntry{
			Kind:    kind,
			Name:    pcControlNameFor(raw, kind),
			X:       pcFraction(cx / monW),
			Y:       pcFraction(cy / monH),
			W:       pcFraction((raw.Right - raw.Left) / monW),
			H:       pcFraction((raw.Bottom - raw.Top) / monH),
			Enabled: raw.Enabled,
		}
		if raw.Toggle {
			on := raw.ToggleOn
			e.On = &on
		} else if raw.Selection {
			on := raw.Selected
			e.On = &on
		}
		found = append(found, placed{entry: e, cy: cy, cx: cx, original: i})
	}
	sort.SliceStable(found, func(i, j int) bool {
		if found[i].cy != found[j].cy {
			return found[i].cy < found[j].cy
		}
		if found[i].cx != found[j].cx {
			return found[i].cx < found[j].cx
		}
		return found[i].original < found[j].original
	})
	if len(found) > pcTaskbarLimit {
		found = found[:pcTaskbarLimit]
	}
	out := make([]pcControlEntry, 0, len(found))
	for i := range found {
		e := found[i].entry
		e.ID = base + i + 1
		out = append(out, e)
	}
	return out
}

// pcTaskbarHintKey carries the cached taskbar key to the helper process.
type pcTaskbarHintKey struct{}

const pcTaskbarHintEnv = "ANTCLOUD_LINK_TASKBAR_KEY"

// pcFullscreenCovers is true when a window's visible frame covers the whole
// main screen, as a game in full-screen mode does.
func pcFullscreenCovers(r pcRect, w, h int) bool {
	const tol int32 = 2
	return r.left <= tol && r.top <= tol && r.right >= int32(w)-tol && r.bottom >= int32(h)-tol
}

func pcIsTaskbarClass(class string) bool {
	switch strings.ToLower(class) {
	case "shell_traywnd", "shell_secondarytraywnd",
		"notifyiconoverflowwindow", "toplevelwindowforoverflowxamlisland":
		return true
	}
	return false
}

func pcIsDesktopClass(class string) bool {
	switch strings.ToLower(class) {
	case "progman", "workerw":
		return true
	}
	return pcIsTaskbarClass(class)
}

// pcControlsResult is what the hidden controls helper prints on stdout.
type pcControlsResult struct {
	View   ControlView `json:"view"`
	Slow   bool        `json:"slow,omitempty"`
	Failed bool        `json:"failed,omitempty"`
}

// runControlsHelper runs this program in its hidden controls mode and returns
// what it printed. Tests on any computer can replace it.
var runControlsHelper = func(ctx context.Context) ([]byte, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	cmd := exec.CommandContext(ctx, exe, "-"+pcControlsMode)
	if key, ok := ctx.Value(pcTaskbarHintKey{}).(string); ok && key != "" {
		cmd.Env = append(os.Environ(), pcTaskbarHintEnv+"="+key)
	}
	hideControlsWindow(cmd)
	return cmd.Output()
}

func controlsFromHelper(ctx context.Context) (ControlView, error) {
	out, err := runControlsHelper(ctx)
	if ctx.Err() != nil {
		return ControlView{}, errPCSlow
	}
	if err != nil && len(out) == 0 {
		return ControlView{}, err
	}
	var res pcControlsResult
	if jerr := json.Unmarshal(out, &res); jerr != nil {
		return ControlView{}, jerr
	}
	if res.Slow {
		return res.View, errPCSlow
	}
	if res.Failed {
		return res.View, errors.New("the read failed")
	}
	return res.View, nil
}

func (p *PC) beginControls() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.controlsBusy {
		return false
	}
	p.controlsBusy = true
	return true
}

func (p *PC) endControls() {
	p.mu.Lock()
	p.controlsBusy = false
	p.mu.Unlock()
}

func (p *PC) controls(w http.ResponseWriter, r *http.Request) {
	fn := p.Controls
	if fn == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not read the controls.")
		return
	}
	if !p.beginControls() {
		pcSay(w, http.StatusConflict, "Another control question is already open on the PC.")
		return
	}
	wait := pcControlsTimeout
	if p.controlsWait > 0 {
		wait = p.controlsWait
	}
	ctx, cancel := context.WithTimeout(r.Context(), wait)
	defer cancel()
	if key, ok := p.taskbarCacheKey(); ok {
		ctx = context.WithValue(ctx, pcTaskbarHintKey{}, key)
	}
	type result struct {
		view ControlView
		err  error
	}
	done := make(chan result, 1)
	go func() {
		var res result
		defer func() {
			// A mistake in here must not take the clipboard down with it.
			if rec := recover(); rec != nil {
				res = result{err: errors.New("the read broke off")}
			}
			done <- res
		}()
		res.view, res.err = fn(ctx)
	}()
	var res result
	select {
	case res = <-done:
	case <-ctx.Done():
		p.endControls()
		pcSay(w, http.StatusGatewayTimeout, "The app did not answer in time.")
		return
	}
	p.endControls()
	if errors.Is(res.err, errPCSlow) || errors.Is(ctx.Err(), context.DeadlineExceeded) {
		pcSay(w, http.StatusGatewayTimeout, "The app did not answer in time.")
		return
	}
	if errors.Is(res.err, errPCMoved) {
		pcSay(w, http.StatusConflict, "Another window came to the front. Ask again.")
		return
	}
	if res.err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not read the controls.")
		return
	}
	view := p.useTaskbarCache(res.view)
	pcWrite(w, http.StatusOK, pcBuildControls(view)) // and not a word of it in the log
}

// taskbarCacheKey gives the taskbar key of a recent good read, if any.
func (p *PC) taskbarCacheKey() (string, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.taskbarKey == "" || len(p.taskbarItems) == 0 || p.nowTime().Sub(p.taskbarAt) >= pcTaskbarCache {
		return "", false
	}
	return p.taskbarKey, true
}

// useTaskbarCache keeps the last good taskbar list for a moment and reuses it
// while the taskbar windows and their rectangles stay the same.
func (p *PC) useTaskbarCache(view ControlView) ControlView {
	if view.TaskbarKey == "" {
		return view
	}
	now := p.nowTime()
	p.mu.Lock()
	defer p.mu.Unlock()
	fresh := p.taskbarKey != "" && len(p.taskbarItems) > 0 && now.Sub(p.taskbarAt) < pcTaskbarCache
	if view.TaskbarCached {
		if fresh && p.taskbarKey == view.TaskbarKey {
			view.Taskbar = append([]RawControl(nil), p.taskbarItems...)
		} else {
			view.Taskbar = nil
		}
		return view
	}
	if fresh && p.taskbarKey == view.TaskbarKey {
		view.Taskbar = append([]RawControl(nil), p.taskbarItems...)
		return view
	}
	if view.TaskbarDone {
		p.taskbarKey = view.TaskbarKey
		p.taskbarItems = append([]RawControl(nil), view.Taskbar...)
		p.taskbarAt = now
	}
	return view
}

// Close stops the window news watcher when the helper closes.
func (p *PC) Close() {
	p.newsMu.Lock()
	f := p.newsWatcher
	p.newsMu.Unlock()
	if f != nil {
		f.Close()
	}
}

// pcWindowEntry is one window in the window_states list. The older windows
// list of titles stays as it was.
type pcWindowEntry struct {
	Title string `json:"title"`
	State string `json:"state"`
	Front bool   `json:"front,omitempty"`
}

func (p *PC) lists(w http.ResponseWriter, r *http.Request) {
	apps := make([]string, 0)
	if list, err := p.cachedApps(); err == nil {
		for _, a := range list {
			apps = append(apps, a.Name)
		}
	}
	windows := make([]string, 0)
	states := make([]pcWindowEntry, 0)
	if p.Windows != nil {
		for _, win := range p.Windows() {
			if pcVendor(win.Title) || win.own {
				continue
			}
			windows = append(windows, win.Title)
			state := win.State
			if state == "" {
				state = "normal"
			}
			states = append(states, pcWindowEntry{Title: win.Title, State: state, Front: win.Front})
		}
	}
	games := make([]string, 0)
	for _, g := range p.allowedGames() {
		games = append(games, g.Name)
	}
	out := map[string]any{
		"apps":          apps,
		"games":         games,
		"windows":       windows,
		"window_states": states,
		"folders":       append([]string{}, pcFolders...),
		"can":           pcCan,
	}
	if p.Version != 0 {
		out["version"] = p.Version
	}
	pcWrite(w, http.StatusOK, out)
}

// cachedApps uses the list for ten minutes; a failed refresh keeps the old one.
func (p *PC) cachedApps() ([]App, error) {
	p.appsMu.Lock()
	defer p.appsMu.Unlock()
	p.mu.Lock()
	old := p.appCache
	fresh := old != nil && p.nowTime().Sub(p.appAt) < pcAppCache
	p.mu.Unlock()
	if fresh {
		return old, nil
	}
	list, err := p.scanApps()
	if err != nil {
		if old != nil {
			return old, nil
		}
		return nil, err
	}
	p.mu.Lock()
	p.appCache, p.appAt = list, p.nowTime()
	p.mu.Unlock()
	return list, nil
}

// refreshApps asks Windows again even if the ten-minute cache is still valid.
func (p *PC) refreshApps() ([]App, error) {
	p.appsMu.Lock()
	defer p.appsMu.Unlock()
	list, err := p.scanApps()
	if err != nil {
		return nil, err
	}
	p.mu.Lock()
	p.appCache, p.appAt = list, p.nowTime()
	p.mu.Unlock()
	return list, nil
}

func (p *PC) scanApps() ([]App, error) {
	if p.Apps == nil {
		return nil, errors.New("no app list")
	}
	raw, err := p.Apps()
	if err != nil {
		return nil, err
	}
	list := make([]App, 0, len(raw))
	for _, a := range raw {
		// Start also lists uninstallers, and a program's ID can name it when its title does not.
		if a.Name != "" && !pcVendor(a.Name+" "+a.id) && !strings.Contains(strings.ToLower(a.Name), "uninstall") {
			list = append(list, a)
		}
	}
	sort.SliceStable(list, func(i, j int) bool {
		return strings.ToLower(list[i].Name) < strings.ToLower(list[j].Name)
	})
	return list, nil
}

func (p *PC) appCacheOld() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.appCache != nil && p.nowTime().Sub(p.appAt) > pcAppFresh
}

// pcVendor hides the programs that keep the PC reachable: the link itself, the
// second display, the streaming host and its auth helper.
func pcVendor(name string) bool {
	n := strings.ToLower(name)
	return strings.Contains(n, "antcloud") || strings.Contains(n, "apollo") ||
		strings.Contains(n, "sunshine") || strings.Contains(n, "vmauth")
}

// letters keeps lower-case letters and digits only, which is the one way names
// are compared.
func letters(s string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(s) {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

// find matches a wanted name against a list. The very same name wins, then one
// with the same letters, then one that contains them. When two different names
// fit equally well it takes neither. On failure it returns up to five names
// that fitted.
func find(wanted string, names []string) (int, []string) {
	w := letters(wanted)
	if w == "" {
		return -1, nil
	}
	for i, n := range names {
		if strings.EqualFold(strings.TrimSpace(n), strings.TrimSpace(wanted)) {
			return i, nil
		}
	}
	var same, hits []int
	for i, n := range names {
		l := letters(n)
		if l == w {
			same = append(same, i)
		}
		if strings.Contains(l, w) {
			hits = append(hits, i)
		}
	}
	if len(same) > 0 {
		hits = same
	}
	if len(hits) > 0 && !slices.ContainsFunc(hits, func(i int) bool {
		return !strings.EqualFold(names[i], names[hits[0]])
	}) {
		return hits[0], nil
	}
	var cand []string
	for _, i := range hits {
		if len(cand) == pcMaxSuggest {
			break
		}
		cand = append(cand, names[i])
	}
	return -1, cand
}

func pcMiss(what string, cand []string) string {
	s := "I could not find that " + what
	if len(cand) > 0 {
		s += "; try " + strings.Join(cand, ", ")
	}
	return s + "."
}

func (p *PC) do(w http.ResponseWriter, r *http.Request) {
	body, ok := pcReadBodyLimit(w, r, pcMaxFieldBody)
	if !ok {
		return
	}
	var req struct {
		Act      string   `json:"act"`
		Name     string   `json:"name"`
		Folder   string   `json:"folder"`
		To       string   `json:"to"`
		ID       string   `json:"id"`
		Kind     string   `json:"kind"`
		Items    *int     `json:"items"`
		Bytes    *int64   `json:"bytes"`
		Snapshot string   `json:"snapshot"`
		Where    string   `json:"where"`
		Page     string   `json:"page"`
		URL      string   `json:"url"`
		Percent  *float64 `json:"percent"`
		On       *bool    `json:"on"`
		X        *float64 `json:"x"`
		Y        *float64 `json:"y"`
		Window   string   `json:"window"`
		Text     string   `json:"text"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		pcSay(w, http.StatusBadRequest, "The request is not valid JSON.")
		return
	}
	// Only a box to fill or an option to pick may carry a long text.
	if req.Act != "fill_field" && req.Act != "pick_option" && len(body) > pcMaxBody {
		pcSay(w, http.StatusBadRequest, "The request is too large.")
		return
	}
	switch req.Act {
	case "open_app":
		p.openApp(w, req.Name)
	case "open_game":
		p.openGame(w, req.Name)
	case "show_window":
		p.showWindow(w, req.Name)
	case "place_window":
		p.placeWindow(w, req.Name, req.Where)
	case "open_folder":
		p.openFolder(w, req.Name)
	case "list_folder":
		p.listFolder(w, req.Name)
	case "find_file":
		p.findFile(w, req.Name, req.Folder)
	case "delete_file":
		p.deleteFile(w, req.Name, req.Folder, req.ID)
	case "rename_file":
		p.renameFile(w, req.Name, req.Folder, req.To, req.ID)
	case "move_file":
		p.moveFile(w, req.Name, req.Folder, req.To, req.ID)
	case "send_to_mac":
		p.sendToMac(w, r.Context(), req.Name, req.Folder, req.ID)
	case "bin_info":
		p.binInfo(w, r.Context())
	case "empty_bin":
		p.emptyBin(w, r.Context(), req.Items, req.Bytes, req.Snapshot)
	case "open_bin":
		p.openBin(w)
	case "open_setting":
		p.openSetting(w, req.Page)
	case "open_web":
		p.openWeb(w, req.URL)
	case "set_volume":
		p.setVolume(w, req.Percent)
	case "mute":
		p.mute(w, req.On)
	case "dark_mode":
		p.darkMode(w, req.On)
	case "fill_field":
		p.fillField(w, r.Context(), req.X, req.Y, req.Window, req.Name, req.Kind, req.Text)
	case "pick_option":
		p.pickOption(w, r.Context(), req.X, req.Y, req.Window, req.Name, req.Kind, req.Text)
	case "set_tick":
		p.setTick(w, r.Context(), req.X, req.Y, req.Window, req.Name, req.Kind, req.On)
	case "press_control":
		p.pressControl(w, r.Context(), req.X, req.Y, req.Window, req.Name, req.Kind)
	default:
		pcSay(w, http.StatusBadRequest, "I do not know that action.")
	}
}

// allowedGames leaves out desktop shortcuts to the programs that keep the PC reachable.
func (p *PC) allowedGames() []Game {
	if p.Games == nil {
		return nil
	}
	var list []Game
	for _, g := range p.Games.scan() {
		if !pcVendor(g.Name+" "+g.open) && !strings.Contains(strings.ToLower(g.Name), "uninstall") {
			list = append(list, g)
		}
	}
	return list
}

func appNames(list []App) []string {
	names := make([]string, len(list))
	for i, a := range list {
		names[i] = a.Name
	}
	return names
}

func (p *PC) openApp(w http.ResponseWriter, name string) {
	list, err := p.cachedApps()
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "I could not read the list of apps.")
		return
	}
	idx, cand := find(name, appNames(list))
	if idx < 0 && p.appCacheOld() {
		if fresh, err := p.refreshApps(); err == nil {
			list = fresh
			idx, cand = find(name, appNames(list))
		}
	}
	if idx < 0 {
		pcSay(w, http.StatusNotFound, pcMiss("app", cand))
		return
	}
	if p.OpenApp == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that app.")
		return
	}
	chosen := list[idx]
	if err := p.OpenApp(chosen); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that app.")
		return
	}
	p.logAct("open_app", "") // a name can be private
	pcSay(w, http.StatusOK, "Opened "+chosen.Name+".")
}

func (p *PC) openGame(w http.ResponseWriter, name string) {
	if p.Games == nil || p.Games.Open == nil {
		pcSay(w, http.StatusInternalServerError, "The list of games is not ready.")
		return
	}
	games := p.allowedGames()
	titles := make([]string, len(games))
	for i, g := range games {
		titles[i] = g.Name
	}
	idx, cand := find(name, titles)
	if idx < 0 {
		pcSay(w, http.StatusNotFound, pcMiss("game", cand))
		return
	}
	g := games[idx]
	if err := p.Games.Open(g.open); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that game.")
		return
	}
	p.logAct("open_game", "") // a name can be private
	pcSay(w, http.StatusOK, "Opened "+g.Name+".")
}

func (p *PC) showWindow(w http.ResponseWriter, name string) {
	if p.Windows == nil || p.Show == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not show that window.")
		return
	}
	var list []Window
	var titles []string
	for _, win := range p.Windows() {
		if pcVendor(win.Title) {
			continue
		}
		list = append(list, win)
		titles = append(titles, win.Title)
	}
	idx, cand := find(name, titles)
	if idx < 0 {
		pcSay(w, http.StatusNotFound, pcMiss("window", cand))
		return
	}
	win := list[idx]
	if err := p.Show(win); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not show that window.")
		return
	}
	p.logAct("show_window", "") // a title can hold private words
	pcSay(w, http.StatusOK, "Showed "+win.Title+".")
}

// placeWindow moves a window and answers with the state Windows reports
// afterwards, not with what was asked for.
func (p *PC) placeWindow(w http.ResponseWriter, name, where string) {
	switch where {
	case "left", "right", "top_left", "top_right", "bottom_left", "bottom_right", "full", "normal", "minimize":
	default:
		pcSay(w, http.StatusBadRequest, "That is not a place I know.")
		return
	}
	if p.Windows == nil || p.Place == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not place that window.")
		return
	}
	all := p.Windows()
	list := make([]Window, 0, len(all))
	titles := make([]string, 0, len(all))
	for _, win := range all {
		if pcVendor(win.Title) || win.own {
			continue
		}
		list = append(list, win)
		titles = append(titles, win.Title)
	}
	var win Window
	if name == "" {
		frontFound := false
		for _, cand := range all {
			if !cand.Front {
				continue
			}
			frontFound = true
			if pcVendor(cand.Title) || cand.own {
				pcSay(w, http.StatusNotFound, pcMiss("window", nil))
				return
			}
			win = cand
			break
		}
		if !frontFound { // never another one in its place
			pcSay(w, http.StatusNotFound, "No window that can be moved is in front.")
			return
		}
	} else {
		idx, cand := find(name, titles)
		if idx < 0 {
			pcSay(w, http.StatusNotFound, pcMiss("window", cand))
			return
		}
		win = list[idx]
	}
	state, err := p.Place(win, where)
	if err != nil {
		switch {
		case errors.Is(err, errPCProtected):
			pcSay(w, http.StatusNotFound, pcMiss("window", nil))
		case errors.Is(err, errPCResize):
			pcSay(w, http.StatusConflict, "That window cannot be resized, so it was not moved.")
		case errors.Is(err, errPCMaximize):
			pcSay(w, http.StatusConflict, "That window cannot be maximized, so it was not moved.")
		default:
			pcSay(w, http.StatusInternalServerError, "Windows could not place that window.")
		}
		return
	}
	if state == "" {
		state = "normal"
	}
	p.logAct("place_window", "") // a title can hold private words
	pcWrite(w, http.StatusOK, map[string]any{
		"say":   win.Title + " is now " + pcStateWords(state) + ".",
		"state": state,
	})
}

func pcFolderName(name string) (string, []string) {
	idx, cand := find(name, pcFolders)
	if idx < 0 {
		return "", cand
	}
	return pcFolders[idx], nil
}

func (p *PC) openFolder(w http.ResponseWriter, name string) {
	folder, cand := pcFolderName(name)
	if folder == "" {
		pcSay(w, http.StatusNotFound, pcMiss("folder", cand))
		return
	}
	if p.Folder == nil || p.Open == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that folder.")
		return
	}
	path, err := p.Folder(folder)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	if err := p.Open(path); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that folder.")
		return
	}
	p.logAct("open_folder", folder)
	pcSay(w, http.StatusOK, "Opened "+folder+".")
}

func (p *PC) listFolder(w http.ResponseWriter, name string) {
	folder, cand := pcFolderName(name)
	if folder == "" {
		pcSay(w, http.StatusNotFound, pcMiss("folder", cand))
		return
	}
	if p.Folder == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	path, err := p.Folder(folder)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	entries, err := os.ReadDir(path)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "I could not read that folder.")
		return
	}
	var items []string
	for _, e := range entries {
		if len(items) == pcMaxList {
			break
		}
		n := e.Name()
		if e.IsDir() {
			n += "/"
		}
		items = append(items, n)
	}
	say := folder + " is empty."
	if len(items) > 0 {
		say = folder + ": " + strings.Join(items, ", ")
	}
	if left := len(entries) - len(items); left > 0 {
		say += fmt.Sprintf(", and %d more not shown", left)
	}
	p.logAct("list_folder", folder)
	pcSay(w, http.StatusOK, say)
}

func pcValidPage(page string) bool {
	if len(page) < 1 || len(page) > 60 {
		return false
	}
	for i := 0; i < len(page); i++ {
		c := page[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

func (p *PC) openSetting(w http.ResponseWriter, page string) {
	if !pcValidPage(page) {
		pcSay(w, http.StatusBadRequest, "That settings page name is not allowed.")
		return
	}
	if p.Open == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that settings page.")
		return
	}
	if err := p.Open("ms-settings:" + page); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that settings page.")
		return
	}
	p.logAct("open_setting", page)
	pcSay(w, http.StatusOK, "Opened Windows Settings: "+page+".")
}

// webAddress returns the address in a form that cannot become a second argument
// of the browser's command line: no quote, space or backslash is left in it.
func webAddress(raw string) (string, bool) {
	if raw == "" || utf8.RuneCountInString(raw) > pcMaxURL {
		return "", false
	}
	var b strings.Builder
	for _, c := range []byte(raw) {
		if c <= ' ' || c >= 0x7f || strings.IndexByte("\"'<>\\^`{|}", c) >= 0 {
			fmt.Fprintf(&b, "%%%02X", c)
		} else {
			b.WriteByte(c)
		}
	}
	u, err := url.Parse(b.String())
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.User != nil {
		return "", false
	}
	return u.String(), true
}

func (p *PC) openWeb(w http.ResponseWriter, raw string) {
	address, ok := webAddress(raw)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That is not a web address I can open.")
		return
	}
	if p.Open == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that web address.")
		return
	}
	if err := p.Open(address); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open that web address.")
		return
	}
	p.logAct("open_web", "")
	pcSay(w, http.StatusOK, "Opened the web page.")
}

func (p *PC) setVolume(w http.ResponseWriter, percent *float64) {
	if percent == nil || math.IsNaN(*percent) || math.IsInf(*percent, 0) || *percent < 0 || *percent > 100 {
		pcSay(w, http.StatusBadRequest, "Volume must be between 0 and 100.")
		return
	}
	v := int(math.Round(*percent))
	if v < 0 {
		v = 0
	}
	if v > 100 {
		v = 100
	}
	if p.SetVolume == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not set the volume.")
		return
	}
	if err := p.SetVolume(v); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not set the volume.")
		return
	}
	p.logAct("set_volume", "")
	pcSay(w, http.StatusOK, "Volume set to "+strconv.Itoa(v)+"%.")
}

func (p *PC) mute(w http.ResponseWriter, on *bool) {
	if on == nil {
		pcSay(w, http.StatusBadRequest, "Say whether to mute or not.")
		return
	}
	if p.Mute == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not change the sound.")
		return
	}
	if err := p.Mute(*on); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not change the sound.")
		return
	}
	p.logAct("mute", "")
	if *on {
		pcSay(w, http.StatusOK, "Muted.")
		return
	}
	pcSay(w, http.StatusOK, "Unmuted.")
}

func (p *PC) darkMode(w http.ResponseWriter, on *bool) {
	if on == nil {
		pcSay(w, http.StatusBadRequest, "Say whether dark mode should be on or off.")
		return
	}
	if p.Dark == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not change dark mode.")
		return
	}
	if err := p.Dark(*on); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not change dark mode.")
		return
	}
	p.logAct("dark_mode", "")
	if *on {
		pcSay(w, http.StatusOK, "Dark mode is on.")
		return
	}
	pcSay(w, http.StatusOK, "Dark mode is off.")
}
