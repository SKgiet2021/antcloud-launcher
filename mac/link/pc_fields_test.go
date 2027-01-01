package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"strings"
	"sync"
	"testing"
	"time"
	"unsafe"
)

// fakeAct is the live behaviour of one control in the existing fakeUIA.
type fakeAct struct {
	name            string
	owner           *fakeAct
	value           string
	valuePattern    bool
	readOnly        bool
	currentPassword *bool
	invokable       bool
	expandable      bool
	expandState     int32
	selectableList  bool
	selectionItem   bool
	selected        bool
	invoked         bool
	toggle          bool
	toggleState     int32
	toggleCalls     int
	threeState      bool
	stuck           bool
	scrollItem      bool
	scrolled        bool
	itemContainer   bool
	patternErr      uint32
	virtual         []string
	children        []RawControl
	setTransform    func(string) string
	invokeCalls     int
	selectCalls     int
	expandCalls     int
	collapseCalls   int
	pressErr        uint32
	pressStarted    chan struct{}
	pressRelease    chan struct{}
	pressOnce       sync.Once
	patternReleased chan struct{}
	releaseOnce     sync.Once
}

type fakeFieldOS struct {
	*fakeUIA
	width, height int
	fg            uintptr
	title         string
	pops          []uintptr
	pid, self     uint32
	isLocked      bool
	isLockScreen  bool
	isAbove       bool
	isHung        bool
	panicPopups   bool
	version       int
	uiaErr        error
	helperMode    bool
}

func newFakeFieldOS(t *testing.T, acts map[string]*fakeAct, items ...RawControl) *fakeFieldOS {
	t.Helper()
	f := newFakeUIA(t, items...)
	if acts == nil {
		acts = map[string]*fakeAct{}
	}
	f.acts = acts
	return &fakeFieldOS{fakeUIA: f, width: 1000, height: 500, fg: 1, title: "Save As", pid: 10, self: 20, version: 2}
}

// pressThreaded runs the press call in the session's goroutine, as the fake OS
// has no COM thread to keep. helperMode switches to the helper's own path.
func (o *fakeFieldOS) pressThreaded() bool { return !o.helperMode }

func pressSlotName(pattern string, slot int) string {
	switch pattern {
	case "invoke":
		if slot == invokeInvoke {
			return "Invoke"
		}
	case "selection item":
		if slot == selectionItemSelect {
			return "Select"
		}
	case "expand":
		if slot == expandExpand {
			return "Expand"
		}
		if slot == expandCollapse {
			return "Collapse"
		}
	case "toggle":
		if slot == toggleToggle {
			return "Toggle"
		}
	}
	return ""
}

// waitPress holds a press call until the test lets it go, or returns the
// error the test asked for.
func (o *fakeFieldOS) waitPress(a *fakeAct, name string) uint32 {
	o.fakeUIA.asked = append(o.fakeUIA.asked, name)
	o.fakeUIA.calls++
	if o.fakeUIA.calls == o.fakeUIA.failAt {
		if o.fakeUIA.empty {
			return 0
		}
		return o.fakeUIA.failWith
	}
	if a.pressErr != 0 {
		return a.pressErr
	}
	if a.pressStarted != nil {
		a.pressOnce.Do(func() { close(a.pressStarted) })
		<-a.pressRelease
	}
	return 0
}

func (o *fakeFieldOS) call(object unsafe.Pointer, slot int, args ...uiaArg) uint32 {
	ob := o.fakeUIA.objects[object]
	if ob != nil && ob.kind == "pattern" && slot == comRelease {
		a := ob.act
		hr := o.fakeUIA.call(object, slot, args...)
		if a != nil && a.patternReleased != nil {
			a.releaseOnce.Do(func() { close(a.patternReleased) })
		}
		return hr
	}
	if ob != nil && ob.kind == "pattern" {
		if name := pressSlotName(ob.pattern, slot); name != "" && ob.act != nil {
			a := ob.act
			switch name {
			case "Invoke":
				a.invokeCalls++
			case "Select":
				a.selectCalls++
			case "Expand":
				a.expandCalls++
			case "Collapse":
				a.collapseCalls++
			}
			if a.pressErr != 0 || a.pressStarted != nil {
				if name == "Toggle" {
					a.toggleCalls++
				}
				return o.waitPress(a, name)
			}
		}
	}
	return o.fakeUIA.call(object, slot, args...)
}

func (o *fakeFieldOS) mainScreen() (int, int, bool) {
	return o.width, o.height, o.width > 0 && o.height > 0
}
func (o *fakeFieldOS) foreground() uintptr { return o.fg }
func (o *fakeFieldOS) windowTitle(h uintptr) string {
	if h == o.fg {
		return o.title
	}
	return ""
}
func (o *fakeFieldOS) popups(uintptr) []uintptr {
	if o.panicPopups {
		panic("boom")
	}
	return o.pops
}
func (o *fakeFieldOS) windowPid(uintptr) uint32 { return o.pid }
func (o *fakeFieldOS) selfPid() uint32          { return o.self }
func (o *fakeFieldOS) locked() bool             { return o.isLocked }
func (o *fakeFieldOS) lockScreen(uintptr) bool  { return o.isLockScreen }
func (o *fakeFieldOS) above(uintptr) bool       { return o.isAbove }
func (o *fakeFieldOS) hung(uintptr) bool        { return o.isHung }
func (o *fakeFieldOS) newAutomation() (unsafe.Pointer, bool, error) {
	if o.uiaErr != nil {
		return nil, false, o.uiaErr
	}
	return o.make(&fakeObject{kind: "uia", version: o.version}), o.version == 2, nil
}

func (o *fakeFieldOS) clean(t *testing.T) {
	t.Helper()
	for _, ob := range o.objects {
		if ob.refs != 0 {
			t.Errorf("%s has %d references left", ob.kind, ob.refs)
		}
	}
	for _, n := range o.texts {
		if n != 0 {
			t.Errorf("a text was not freed")
		}
	}
	if o.variants != 0 {
		t.Errorf("%d values not cleared", o.variants)
	}
}

func runFakeField(t *testing.T, o *fakeFieldOS, req FieldRequest) (FieldResult, error) {
	t.Helper()
	res, err := runFieldAction(o, req, time.Now().Add(time.Second))
	o.clean(t)
	return res, err
}

func wantRefused(t *testing.T, res FieldResult, err error, code int, say string) {
	t.Helper()
	if err != nil {
		t.Fatalf("error %v", err)
	}
	if res.Done || res.Status != code {
		t.Fatalf("got done %v status %d, want refused %d: %+v", res.Done, res.Status, code, res)
	}
	if say != "" && res.Say != say {
		t.Fatalf("say %q, want %q", res.Say, say)
	}
	if res.Say == "" {
		t.Fatalf("refusal without a message: %+v", res)
	}
}

func fieldRect(raw RawControl) (float64, float64) {
	return (raw.Left + raw.Right) / 2000, (raw.Top + raw.Bottom) / 1000
}

func editAt(name string, l, t, r, b float64) RawControl {
	return RawControl{Type: uiaEdit, Name: name, label: name, Left: l, Top: t, Right: r, Bottom: b, Enabled: true}
}

func TestPCFieldNameRule(t *testing.T) {
	cases := []struct {
		name, value string
		want        bool
	}{
		{"Email", "typed secret", true},
		{"Email", "email", false},
		{"Email", "EMAIL", false},
		{"  Email  ", "EMAIL", false},
		{"User name field", "User name", false},
		{"name", "E-mail name", false},
		{"File name:", "", true},
		{"File name:", "   ", true},
		{"Save", "a", true},
		{"", "value", false},
		{"   ", "value", false},
		{"A", "a", false},
		{"x", "x", false},
		{"Country", "Germany", true},
		{"Digit 7", "7", false},
		{"Digit 17", "7", true},
		{"Item 12", "12", false},
		{"Item 12", "2", true},
		{"Email address", "email", false},
		{"Code: 1", "1", false},
	}
	for _, c := range cases {
		if got := pcFieldNameAllowed(c.name, c.value); got != c.want {
			t.Errorf("name %q value %q: got %v want %v", c.name, c.value, got, c.want)
		}
	}
}

func TestPCFieldNamesShareAndStayOutOfJSON(t *testing.T) {
	// An Edit with no name in the same place as a ComboBox with a safe own name.
	f := newFakeUIA(t,
		RawControl{Type: uiaEdit, Name: "inner", Left: 10, Top: 10, Right: 200, Bottom: 40},
		RawControl{Type: uiaComboBox, Name: "Country", valuePattern: true, value: "Germany", valueOK: true,
			Left: 10, Top: 10, Right: 200, Bottom: 40},
		// An Edit label gives its name to a ComboBox in the same place.
		RawControl{Type: uiaEdit, Name: "typed", label: "File name:", Left: 10, Top: 50, Right: 200, Bottom: 80},
		RawControl{Type: uiaComboBox, Name: "combo2", valuePattern: true, value: "Test", valueOK: true,
			Left: 10, Top: 50, Right: 200, Bottom: 80},
		// A password field never shares in a name.
		RawControl{Type: uiaEdit, Name: "pw", Password: true, Left: 10, Top: 90, Right: 200, Bottom: 120},
		RawControl{Type: uiaComboBox, Name: "Secret", valuePattern: true, value: "x", valueOK: true,
			Left: 10, Top: 90, Right: 200, Bottom: 120},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 6 {
		t.Fatalf("%d items %v", len(items), err)
	}
	if items[0].Name != "Country" || !items[0].OwnName || items[1].Name != "Country" || !items[1].OwnName {
		t.Errorf("combo name not shared: %+v / %+v", items[0], items[1])
	}
	if items[2].Name != "File name:" || items[3].Name != "File name:" || !items[3].FromLabel {
		t.Errorf("label not shared: %+v / %+v", items[2], items[3])
	}
	if items[4].Name != "" || items[4].FromLabel || items[4].OwnName {
		t.Errorf("password got a name: %+v", items[4])
	}
	if items[5].Name != "Secret" || !items[5].OwnName {
		t.Errorf("combo near password: %+v", items[5])
	}
	// A safe checked own name is shown; an unchecked one is still hidden.
	view := ControlView{Window: "W", Width: 100, Height: 100, Items: []RawControl{
		{Type: uiaEdit, Name: "Safe", OwnName: true, Left: 1, Top: 1, Right: 20, Bottom: 20},
		{Type: uiaEdit, Name: "Unchecked", Left: 1, Top: 30, Right: 20, Bottom: 50},
		{Type: uiaComboBox, Name: "Shared", FromLabel: true, Left: 1, Top: 60, Right: 20, Bottom: 80},
	}}
	ans := pcBuildControls(view)
	if len(ans.Controls) != 3 || ans.Controls[0].Name != "Safe" || ans.Controls[1].Name != "" || ans.Controls[2].Name != "Shared" {
		t.Errorf("built controls: %+v", ans.Controls)
	}
	// Neither the value nor a fetched field value ever appears in the JSON.
	raw := RawControl{Type: uiaEdit, Name: "Email", valuePattern: true, value: "top secret value", valueOK: true}
	raw2 := RawControl{Type: uiaEdit, Name: "Email"}
	raw2.value = "another secret in memory"
	g := newFakeUIA(t, raw)
	got, _, err := g.run(2, later(), 1)
	if err != nil || len(got) != 1 || got[0].Name != "Email" {
		t.Fatalf("read %+v %v", got, err)
	}
	if strings.Contains(got[0].Name, "top secret") {
		t.Fatal("value became name")
	}
	out, _ := json.Marshal(pcControlsResult{View: ControlView{Window: "W", Items: []RawControl{got[0], raw2}}})
	if strings.Contains(string(out), "top secret") || strings.Contains(string(out), "another secret") {
		t.Fatalf("value was in JSON: %s", out)
	}
}

func TestPCFieldFillRightAndMismatch(t *testing.T) {
	box := editAt("box", 100, 100, 500, 140)
	act := &fakeAct{name: "box", valuePattern: true, value: "old"}
	o := newFakeFieldOS(t, map[string]*fakeAct{"box": act}, box)
	x, y := fieldRect(box)
	res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: "Test"})
	if err != nil || !res.Done || res.Match == nil || !*res.Match {
		t.Fatalf("fill: %+v %v", res, err)
	}
	if act.value != "Test" || o.sets != 1 || o.focus != 1 {
		t.Fatalf("value %q sets %d focus %d", act.value, o.sets, o.focus)
	}
	if strings.Contains(res.Say, "Test") {
		t.Errorf("say has the text: %q", res.Say)
	}

	// Clearing works and compare ignores line ends and trailing spaces.
	act.value = "x"
	res, err = runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: ""})
	if err != nil || !res.Done || res.Match == nil || !*res.Match || act.value != "" {
		t.Fatalf("clear: %+v %v value %q", res, err, act.value)
	}
	act.setTransform = func(s string) string { return strings.ReplaceAll(s, "\n", "\r\n") + "  " }
	res, err = runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: "one\ntwo\n"})
	if err != nil || !res.Done || res.Match == nil || !*res.Match {
		t.Fatalf("normalized: %+v %v value %q", res, err, act.value)
	}
	// A different read back gives done true and match false.
	act.setTransform = func(string) string { return "something else" }
	res, err = runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: "Test"})
	if err != nil || !res.Done || res.Match == nil || *res.Match {
		t.Fatalf("mismatch: %+v %v", res, err)
	}
	if strings.Contains(res.Say, "something else") {
		t.Errorf("say has the value: %q", res.Say)
	}

	t.Run("document control", func(t *testing.T) {
		doc := RawControl{Type: uiaDocumentControl, Name: "doc", label: "Doc", Enabled: true,
			Left: 100, Top: 100, Right: 500, Bottom: 400}
		docAct := &fakeAct{name: "doc", valuePattern: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"doc": docAct}, doc)
		dx, dy := fieldRect(doc)
		res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: dx, Y: dy, Window: "Save As", Text: "note"})
		if err != nil || !res.Done || res.Match == nil || !*res.Match || docAct.value != "note" {
			t.Fatalf("document: %+v %v value %q", res, err, docAct.value)
		}
		// A written document is never replaced as a whole.
		long := strings.Repeat("word ", 100)
		docAct.value = long
		res, err = runFakeField(t, o, FieldRequest{Act: "fill_field", X: dx, Y: dy, Window: "Save As", Text: "note"})
		if err != nil || res.Done || res.Unsupported || res.Say != pcFieldSayDocument || docAct.value != long {
			t.Fatalf("long document: %+v %v", res, err)
		}
	})

	t.Run("table cell", func(t *testing.T) {
		cell := RawControl{Type: uiaDataItem, Name: "cell", Enabled: true, Left: 100, Top: 100, Right: 200, Bottom: 120}
		cellAct := &fakeAct{name: "cell", valuePattern: true, value: "1"}
		o := newFakeFieldOS(t, map[string]*fakeAct{"cell": cellAct}, cell)
		cx, cy := fieldRect(cell)
		res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: cx, Y: cy, Window: "Save As", Text: "42"})
		if err != nil || !res.Done || cellAct.value != "42" {
			t.Fatalf("cell: %+v %v value %q", res, err, cellAct.value)
		}
	})
}

func TestPCFieldFillPicksSmallestAndWindowMatch(t *testing.T) {
	big := editAt("big", 100, 80, 500, 180)
	small := editAt("small", 200, 100, 300, 140)
	bigAct := &fakeAct{name: "big", valuePattern: true}
	smallAct := &fakeAct{name: "small", valuePattern: true}
	o := newFakeFieldOS(t, map[string]*fakeAct{"big": bigAct, "small": smallAct}, big, small)
	// 250, 120 is inside both; the smaller one wins.
	res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: 0.25, Y: 0.24, Window: "Save As", Text: "x"})
	if err != nil || !res.Done || !*res.Match {
		t.Fatalf("smallest: %+v %v", res, err)
	}
	if smallAct.value != "x" || bigAct.value != "" {
		t.Fatalf("small %q big %q", smallAct.value, bigAct.value)
	}
	// Browser titles: the program's part at the end is the same.
	o.title = "Inbox - Gmail - Google Chrome"
	res, err = runFakeField(t, o, FieldRequest{Act: "fill_field", X: 0.25, Y: 0.24, Window: "Other page - Google Chrome", Text: "x"})
	if err != nil || !res.Done {
		t.Fatalf("browser title: %+v %v", res, err)
	}
	// Another program is refused before any UI Automation call.
	o2 := newFakeFieldOS(t, nil, big)
	o2.title = "Other - Notepad"
	res, err = runFakeField(t, o2, FieldRequest{Act: "fill_field", X: 0.25, Y: 0.24, Window: "Save As", Text: "x"})
	wantRefused(t, res, err, 409, pcFieldSayMoved)
	if o2.calls != 0 {
		t.Fatalf("UIA was asked %d times after a moved window", o2.calls)
	}
}

func TestPCFieldFillRefusals(t *testing.T) {
	box := editAt("box", 100, 100, 500, 140)
	x, y := fieldRect(box)
	fill := FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: "Test"}

	t.Run("nothing there", func(t *testing.T) {
		o := newFakeFieldOS(t, map[string]*fakeAct{"box": {name: "box", valuePattern: true}}, box)
		res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: 0.9, Y: 0.9, Window: "Save As", Text: "Test"})
		wantRefused(t, res, err, 404, pcFieldSayFillNothing)
		if o.sets != 0 {
			t.Fatal("something was set")
		}
	})
	t.Run("disabled", func(t *testing.T) {
		off := box
		off.Enabled = false
		o := newFakeFieldOS(t, map[string]*fakeAct{"box": {name: "box", valuePattern: true}}, off)
		res, err := runFakeField(t, o, fill)
		wantRefused(t, res, err, 409, pcFieldSayOff)
		if o.sets != 0 {
			t.Fatal("something was set")
		}
	})
	t.Run("read only cached and live", func(t *testing.T) {
		ro := box
		ro.readOnly = true
		o := newFakeFieldOS(t, map[string]*fakeAct{"box": {name: "box", valuePattern: true}}, ro)
		res, err := runFakeField(t, o, fill)
		wantRefused(t, res, err, 409, pcFieldSayReadOnly)
		if o.sets != 0 {
			t.Fatal("something was set")
		}
		o = newFakeFieldOS(t, map[string]*fakeAct{"box": {name: "box", valuePattern: true, readOnly: true}}, box)
		res, err = runFakeField(t, o, fill)
		wantRefused(t, res, err, 409, pcFieldSayReadOnly)
		if o.sets != 0 {
			t.Fatal("something was set")
		}
	})
	t.Run("unsupported", func(t *testing.T) {
		o := newFakeFieldOS(t, map[string]*fakeAct{"box": {name: "box"}}, box)
		res, err := runFakeField(t, o, fill)
		wantRefused(t, res, err, 409, pcFieldSayFillNo)
		if !res.Unsupported {
			t.Fatal("unsupported is not set")
		}
	})
	t.Run("password never fetched or set", func(t *testing.T) {
		pw := RawControl{Type: uiaEdit, Name: "pw", Password: true, valuePattern: true, value: "hunter2", valueOK: true,
			Left: 100, Top: 100, Right: 500, Bottom: 140, Enabled: true}
		act := &fakeAct{name: "pw", valuePattern: true, value: "hunter2"}
		o := newFakeFieldOS(t, map[string]*fakeAct{"pw": act}, pw)
		px, py := fieldRect(pw)
		res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: px, Y: py, Window: "Save As", Text: "Test"})
		wantRefused(t, res, err, 403, pcFieldSayPassword)
		if o.sets != 0 || o.names != 0 || o.values != 0 {
			t.Fatalf("password: sets %d names %d values %d", o.sets, o.names, o.values)
		}
		for _, name := range o.asked {
			if strings.Contains(name, "Pattern") || strings.Contains(name, "Current") {
				t.Errorf("asked for %s on a password field", name)
			}
		}
		out, _ := json.Marshal(res)
		if strings.Contains(string(out), "hunter2") {
			t.Fatalf("password value in answer: %s", out)
		}
	})
	t.Run("password checked live again", func(t *testing.T) {
		yes := true
		act := &fakeAct{name: "box", valuePattern: true, currentPassword: &yes}
		o := newFakeFieldOS(t, map[string]*fakeAct{"box": act}, box)
		res, err := runFakeField(t, o, fill)
		wantRefused(t, res, err, 403, pcFieldSayPassword)
		if o.sets != 0 {
			t.Fatal("password was set")
		}
		for _, name := range o.asked {
			if name == "GetCurrentPatternAs" || name == "SetValue" {
				t.Errorf("asked for %s after the live password check", name)
			}
		}
	})
}

func TestPCFieldProtectedRefusals(t *testing.T) {
	box := editAt("box", 100, 100, 500, 140)
	x, y := fieldRect(box)
	req := FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: "Test"}
	cases := []struct {
		name string
		set  func(*fakeFieldOS)
		code int
		say  string
		slow bool
	}{
		{"locked desktop", func(o *fakeFieldOS) { o.isLocked = true }, 409, pcWhyLocked, false},
		{"lock screen", func(o *fakeFieldOS) { o.isLockScreen = true }, 409, pcWhyLocked, false},
		{"no foreground", func(o *fakeFieldOS) { o.fg = 0 }, 404, pcWhyNothing, false},
		{"own window", func(o *fakeFieldOS) { o.pid = o.self }, 404, pcWhyNothing, false},
		{"vendor antcloud", func(o *fakeFieldOS) { o.title = "Antcloud Link" }, 403, pcFieldSayProtected, false},
		{"vendor sunshine", func(o *fakeFieldOS) { o.title = "Sunshine Host" }, 403, pcFieldSayProtected, false},
		{"vendor vmauth", func(o *fakeFieldOS) { o.title = "VMAuth" }, 403, pcFieldSayProtected, false},
		{"admin above", func(o *fakeFieldOS) { o.isAbove = true }, 403, pcWhyAdmin, false},
		{"hung", func(o *fakeFieldOS) { o.isHung = true }, 0, "", true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			o := newFakeFieldOS(t, map[string]*fakeAct{"box": {name: "box", valuePattern: true}}, box)
			c.set(o)
			res, err := runFakeField(t, o, req)
			if c.slow {
				if !errors.Is(err, errPCSlow) {
					t.Fatalf("got %+v %v, want slow", res, err)
				}
				return
			}
			wantRefused(t, res, err, c.code, c.say)
			if o.calls != 0 {
				t.Errorf("UIA asked %d times", o.calls)
			}
		})
	}
}

func optionAt(name string, i int) RawControl {
	return RawControl{Type: uiaListItem, Name: name, Enabled: true,
		Left: 100, Top: float64(100 + i*20), Right: 300, Bottom: float64(118 + i*20)}
}

func pickCombo(t *testing.T, act *fakeAct, children []RawControl) *fakeFieldOS {
	t.Helper()
	combo := RawControl{Type: uiaComboBox, Name: "combo", label: "Country", Enabled: true,
		Left: 100, Top: 100, Right: 400, Bottom: 130}
	act.name = "combo"
	act.children = children
	acts := map[string]*fakeAct{"combo": act}
	for _, ch := range children {
		acts[ch.Name] = &fakeAct{name: ch.Name, owner: act, selectionItem: true}
	}
	return newFakeFieldOS(t, acts, combo)
}

func TestPCFieldPickOptionRight(t *testing.T) {
	opts := []RawControl{optionAt("Germany", 0), optionAt("France", 1), optionAt("Ghana", 2)}
	x, y := fieldRect(RawControl{Left: 100, Top: 100, Right: 400, Bottom: 130})
	for _, c := range []struct {
		name, wanted, chosen string
	}{
		{"exact ignoring case", "germany", "Germany"},
		{"unique start", "Ger", "Germany"},
		{"unique part", "many", "Germany"},
	} {
		t.Run(c.name, func(t *testing.T) {
			act := &fakeAct{valuePattern: true, expandable: true, expandState: uiaExpandCollapsed}
			o := pickCombo(t, act, opts)
			o.acts["Germany"].scrollItem = true
			res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: c.wanted})
			if err != nil || !res.Done || res.Match == nil || !*res.Match {
				t.Fatalf("pick: %+v %v", res, err)
			}
			if !o.acts[c.chosen].selected {
				t.Errorf("chosen not selected: %+v", o.acts[c.chosen])
			}
			if act.expandState != uiaExpandCollapsed {
				t.Errorf("list not closed: %d", act.expandState)
			}
			if !strings.Contains(strings.Join(o.asked, " "), "Collapse") {
				t.Errorf("Collapse was not called: %v", o.asked)
			}
		})
	}

	t.Run("already open and invoke with selection pattern", func(t *testing.T) {
		list := RawControl{Type: uiaListControl, Name: "list", label: "List", Enabled: true,
			Left: 100, Top: 100, Right: 400, Bottom: 300}
		act := &fakeAct{name: "list", selectableList: true, expandable: true, expandState: uiaExpandExpanded}
		act.children = opts
		acts := map[string]*fakeAct{"list": act}
		for _, ch := range opts {
			acts[ch.Name] = &fakeAct{name: ch.Name, invokable: true, owner: act}
		}
		o := newFakeFieldOS(t, acts, list)
		lx, ly := fieldRect(list)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: lx, Y: ly, Window: "Save As", Text: "France"})
		if err != nil || !res.Done || res.Match == nil || !*res.Match {
			t.Fatalf("list pick: %+v %v", res, err)
		}
		if !acts["France"].invoked || !acts["France"].selected {
			t.Errorf("France not invoked/selected: %+v", acts["France"])
		}
		if act.expandState != uiaExpandCollapsed {
			t.Errorf("open list not closed: %d", act.expandState)
		}
	})

	t.Run("popup options", func(t *testing.T) {
		combo := RawControl{Type: uiaComboBox, Name: "combo", label: "Country", Enabled: true,
			Left: 100, Top: 100, Right: 400, Bottom: 130}
		act := &fakeAct{name: "combo", expandable: true, expandState: uiaExpandCollapsed}
		acts := map[string]*fakeAct{"combo": act}
		for _, ch := range opts {
			acts[ch.Name] = &fakeAct{name: ch.Name, selectionItem: true}
		}
		o := newFakeFieldOS(t, acts, combo)
		o.pops = []uintptr{2}
		o.windows[2] = opts
		cx, cy := fieldRect(combo)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: cx, Y: cy, Window: "Save As", Text: "Ghana"})
		if err != nil || !res.Done || res.Match == nil || !*res.Match {
			t.Fatalf("popup pick: %+v %v", res, err)
		}
		if !acts["Ghana"].selected {
			t.Error("Ghana was not selected")
		}
	})

	t.Run("virtual option by container", func(t *testing.T) {
		combo := RawControl{Type: uiaComboBox, Name: "combo", label: "Country", Enabled: true,
			Left: 100, Top: 100, Right: 400, Bottom: 130}
		act := &fakeAct{name: "combo", itemContainer: true, virtual: []string{"Germany"}}
		acts := map[string]*fakeAct{
			"combo":   act,
			"Germany": {name: "Germany", selectionItem: true, owner: act},
		}
		o := newFakeFieldOS(t, acts, combo)
		cx, cy := fieldRect(combo)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: cx, Y: cy, Window: "Save As", Text: "Germany"})
		if err != nil || !res.Done || res.Match == nil || !*res.Match {
			t.Fatalf("virtual pick: %+v %v", res, err)
		}
		if !acts["Germany"].selected {
			t.Error("virtual option not selected")
		}
	})
}

func TestPCFieldPickOptionNotFoundAndRefusals(t *testing.T) {
	opts := []RawControl{optionAt("Germany", 0), optionAt("France", 1)}
	x, y := fieldRect(RawControl{Left: 100, Top: 100, Right: 400, Bottom: 130})

	t.Run("not found lists up to forty", func(t *testing.T) {
		many := make([]RawControl, 45)
		for i := range many {
			many[i] = optionAt("Opt "+string(rune('A'+i%26))+string(rune('0'+i/26)), i)
		}
		act := &fakeAct{expandable: true, expandState: uiaExpandCollapsed}
		o := pickCombo(t, act, many)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: "zzz"})
		wantRefused(t, res, err, 404, "")
		if res.Options == nil || len(res.Options) != 40 {
			t.Fatalf("options: %d %v", len(res.Options), res.Options)
		}
		if act.expandState != uiaExpandCollapsed {
			t.Errorf("list stayed open: %d", act.expandState)
		}
	})

	t.Run("ambiguous start is not found", func(t *testing.T) {
		amb := []RawControl{optionAt("Germany", 0), optionAt("Ghana", 1)}
		act := &fakeAct{expandable: true, expandState: uiaExpandCollapsed}
		o := pickCombo(t, act, amb)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: "G"})
		wantRefused(t, res, err, 404, "")
		if len(res.Options) != 2 || res.Options[0] != "Germany" || res.Options[1] != "Ghana" {
			t.Fatalf("options %v", res.Options)
		}
	})

	t.Run("nothing there", func(t *testing.T) {
		act := &fakeAct{expandable: true}
		o := pickCombo(t, act, opts)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: 0.9, Y: 0.9, Window: "Save As", Text: "Germany"})
		wantRefused(t, res, err, 404, pcFieldSayPickNothing)
	})

	t.Run("disabled", func(t *testing.T) {
		combo := RawControl{Type: uiaComboBox, Name: "combo", label: "Country", Left: 100, Top: 100, Right: 400, Bottom: 130}
		o := newFakeFieldOS(t, nil, combo)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: "Germany"})
		wantRefused(t, res, err, 409, pcFieldSayOff)
	})

	t.Run("password never opened", func(t *testing.T) {
		combo := RawControl{Type: uiaComboBox, Name: "pwcombo", label: "Password", Password: true, Enabled: true,
			Left: 100, Top: 100, Right: 400, Bottom: 130}
		act := &fakeAct{name: "pwcombo", expandable: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"pwcombo": act}, combo)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: "Germany"})
		wantRefused(t, res, err, 403, pcFieldSayPassword)
		if o.names != 0 || o.values != 0 {
			t.Fatalf("password list fetched %d names, %d values", o.names, o.values)
		}
		for _, name := range o.asked {
			if name == "GetCurrentPatternAs" || name == "Expand" {
				t.Errorf("asked for %s on a password list", name)
			}
		}
	})

	t.Run("password checked live again", func(t *testing.T) {
		yes := true
		act := &fakeAct{name: "combo", expandable: true, currentPassword: &yes}
		o := pickCombo(t, act, opts)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: "Germany"})
		wantRefused(t, res, err, 403, pcFieldSayPassword)
		for _, name := range o.asked {
			if name == "GetCurrentPatternAs" || name == "Expand" {
				t.Errorf("asked for %s after the live password check", name)
			}
		}
	})

	t.Run("no way to choose", func(t *testing.T) {
		act := &fakeAct{expandable: true, expandState: uiaExpandCollapsed}
		o := pickCombo(t, act, opts)
		for _, ch := range opts {
			o.acts[ch.Name].selectionItem = false
		}
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: "Germany"})
		wantRefused(t, res, err, 409, pcFieldSayPickNo)
		if !res.Unsupported {
			t.Fatal("unsupported is not set")
		}
		if act.expandState != uiaExpandCollapsed {
			t.Errorf("list stayed open: %d", act.expandState)
		}
	})
}

func TestPCFieldSetTick(t *testing.T) {
	check := RawControl{Type: uiaCheckBox, Name: "check", label: "Dark", Toggle: true, Enabled: true,
		Left: 100, Top: 100, Right: 140, Bottom: 140}
	x, y := fieldRect(check)
	cases := []struct {
		name    string
		raw     RawControl
		act     *fakeAct
		on      bool
		match   bool
		toggles int
	}{
		{"check on", check, &fakeAct{name: "check", toggle: true, toggleState: uiaToggleOff}, true, true, 1},
		{"check off", check, &fakeAct{name: "check", toggle: true, toggleState: uiaToggleOn}, false, true, 1},
		{"already on", check, &fakeAct{name: "check", toggle: true, toggleState: uiaToggleOn}, true, true, 0},
		{"three state", check, &fakeAct{name: "check", toggle: true, toggleState: uiaToggleMixed, threeState: true}, true, true, 2},
		{"switch button", RawControl{Type: uiaButton, Name: "switch", label: "Switch", Toggle: true, Enabled: true,
			Left: 100, Top: 100, Right: 140, Bottom: 140}, &fakeAct{name: "switch", toggle: true, toggleState: uiaToggleOff}, true, true, 1},
		{"radio on", RawControl{Type: uiaRadioButton, Name: "radio", label: "Radio", Selection: true, Enabled: true,
			Left: 100, Top: 100, Right: 140, Bottom: 140}, &fakeAct{name: "radio", selectionItem: true}, true, true, 0},
		{"radio off cannot unselect", RawControl{Type: uiaRadioButton, Name: "radio", label: "Radio", Selection: true, Selected: true, Enabled: true,
			Left: 100, Top: 100, Right: 140, Bottom: 140}, &fakeAct{name: "radio", selectionItem: true, selected: true}, false, false, 0},
		{"stuck after three", check, &fakeAct{name: "check", toggle: true, toggleState: uiaToggleOff, stuck: true}, true, false, 3},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			o := newFakeFieldOS(t, map[string]*fakeAct{c.raw.Name: c.act}, c.raw)
			res, err := runFakeField(t, o, FieldRequest{Act: "set_tick", X: x, Y: y, Window: "Save As", On: c.on})
			if err != nil || !res.Done || res.Match == nil || *res.Match != c.match {
				t.Fatalf("tick: %+v %v", res, err)
			}
			if c.act.toggleCalls != c.toggles {
				t.Errorf("toggle calls %d, want %d", c.act.toggleCalls, c.toggles)
			}
			if c.raw.Type == uiaRadioButton && c.on && !c.act.selected {
				t.Error("radio not selected")
			}
		})
	}

	t.Run("refusals", func(t *testing.T) {
		o := newFakeFieldOS(t, map[string]*fakeAct{"check": {name: "check"}}, check)
		res, err := runFakeField(t, o, FieldRequest{Act: "set_tick", X: x, Y: y, Window: "Save As", On: true})
		wantRefused(t, res, err, 409, pcFieldSayTickNo)
		if !res.Unsupported {
			t.Fatal("unsupported not set")
		}
		off := check
		off.Enabled = false
		o = newFakeFieldOS(t, map[string]*fakeAct{"check": {name: "check", toggle: true}}, off)
		res, err = runFakeField(t, o, FieldRequest{Act: "set_tick", X: x, Y: y, Window: "Save As", On: true})
		wantRefused(t, res, err, 409, pcFieldSayOff)
		o = newFakeFieldOS(t, map[string]*fakeAct{"check": {name: "check", toggle: true}}, check)
		res, err = runFakeField(t, o, FieldRequest{Act: "set_tick", X: 0.9, Y: 0.9, Window: "Save As", On: true})
		wantRefused(t, res, err, 404, pcFieldSayTickNothing)
	})
}

func TestPCFieldActionSurvivesPanicAndSlow(t *testing.T) {
	box := editAt("box", 100, 100, 500, 140)
	x, y := fieldRect(box)
	o := newFakeFieldOS(t, map[string]*fakeAct{"box": {name: "box", valuePattern: true}}, box)
	o.panicPopups = true
	res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: "Test"})
	if err == nil || res.Done {
		t.Fatalf("panic gave %+v %v", res, err)
	}
	many := make([]RawControl, 100)
	for i := range many {
		many[i] = editAt("many", 1, 1, 2, 2)
	}
	o2 := newFakeFieldOS(t, nil, many...)
	if _, err := runFieldAction(o2, FieldRequest{Act: "fill_field", X: 0.5, Y: 0.5, Window: "Save As", Text: "Test"}, time.Now().Add(-time.Second)); !errors.Is(err, errPCSlow) {
		t.Fatalf("out of time: %v", err)
	}
	o2.clean(t)
}

func TestPCFieldSmallHelpers(t *testing.T) {
	for _, c := range []struct {
		text string
		want bool
	}{
		{"4111111111111111", true},
		{"4111-1111 1111 1111", true},
		{"4111 1111 1111 1111  ", true},
		{"4222222222222", true},
		{"0000000000000000000", true},
		{"4111111111111112", false},
		{"411111111111", false},
		{"41111111111111111111", false},
		{"my card is 4111 1111 1111 1111", false},
		{"", false},
		{"4111111111111111x", false},
	} {
		if got := pcCardNumber(c.text); got != c.want {
			t.Errorf("card %q: got %v want %v", c.text, got, c.want)
		}
	}
	for _, c := range []struct {
		want, got string
		ok        bool
	}{
		{"Save As", " save as ", true},
		{"Inbox - Gmail - Google Chrome", "Other page - Google Chrome", true},
		{"Doc - Notepad", "Other - Notepad", true},
		{"Page \u2014 Mozilla Firefox", "Other \u2014 Mozilla Firefox", true},
		{"Save As", "Save As - Notepad", false},
		{"", "Save As", false},
		{"Save As", "", false},
		{"Steam", "Steam", true},
		{"Steam", "Store - Steam", true},
	} {
		if got := pcWindowMatches(c.want, c.got); got != c.ok {
			t.Errorf("window %q / %q: got %v want %v", c.want, c.got, got, c.ok)
		}
	}
	if got := pcFieldNormalize("a \r\nb\t\r\n c \r\n  d  "); got != "a\nb\n c\n  d" {
		t.Errorf("normalize %q", got)
	}
	if got := pcFieldNormalize("a\rb"); got != "a\nb" {
		t.Errorf("old Mac line ends %q", got)
	}
	names := []string{"Germany", "German Town", "France"}
	if i := pcPickOptionIndex("germany", names); i != 0 {
		t.Errorf("exact: %d", i)
	}
	if i := pcPickOptionIndex("Ger", names); i != -1 {
		t.Errorf("ambiguous start: %d", i)
	}
	if i := pcPickOptionIndex("Germ", []string{"Germany", "France"}); i != 0 {
		t.Errorf("unique start: %d", i)
	}
	if i := pcPickOptionIndex("many", []string{"Germany", "France"}); i != 0 {
		t.Errorf("unique part: %d", i)
	}
	if i := pcPickOptionIndex("an", names); i != -1 {
		t.Errorf("ambiguous part: %d", i)
	}
	if i := pcPickOptionIndex("  ", names); i != -1 {
		t.Errorf("empty wanted: %d", i)
	}
	many := make([]string, 50)
	for i := range many {
		many[i] = fmt.Sprintf(" Item %02d %s", i, strings.Repeat("x", 90))
	}
	many[1] = " " + many[0] + " "
	opts := pcFieldOptionNames(many)
	if len(opts) != 40 || opts[0] == "" || len([]rune(opts[0])) != pcFieldNameMax || strings.Contains(opts[0], "Item  Item") {
		t.Fatalf("option names: %d %q", len(opts), opts[0])
	}
}

func TestPCFieldHTTPAndLogs(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	var got []FieldRequest
	var answer FieldResult
	var answerErr error
	block := false
	started := make(chan struct{})
	f.pc.Fields = func(ctx context.Context, req FieldRequest) (FieldResult, error) {
		got = append(got, req)
		if block {
			close(started)
			<-ctx.Done()
			return FieldResult{}, ctx.Err()
		}
		return answer, answerErr
	}
	calls.reset()
	const secret = "Secret value 123"
	answer = fieldDone(true, "Filled in the box.")
	code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": secret}))
	if code != 200 || out["done"] != true || out["match"] != true || out["say"] != "Filled in the box." {
		t.Fatalf("fill http: %d %v", code, out)
	}
	if len(got) != 1 || got[0].Act != "fill_field" || got[0].Text != secret || got[0].Window != "Save As" ||
		got[0].X != 0.3 || got[0].Y != 0.24 {
		t.Fatalf("worker request: %+v", got)
	}
	pcCheckStrings(t, "logs", calls.logs, "pc fill_field")
	if strings.Contains(strings.Join(calls.logs, "\n"), secret) || strings.Contains(pcBody(out), secret) {
		t.Fatal("text left the helper")
	}
	// The control's name and kind travel to the worker too.
	got = nil
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "name": "Email", "kind": "edit", "text": "x"}))
	if code != 200 || len(got) != 1 || got[0].Name != "Email" || got[0].Kind != "edit" {
		t.Fatalf("named request: %d %v %+v", code, out, got)
	}
	got = nil

	// Empty text clears; 20000 characters are allowed.
	got = nil
	for _, text := range []string{"", strings.Repeat("a", pcMaxFieldText)} {
		code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
			"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": text}))
		if code != 200 || out["done"] != true {
			t.Fatalf("fill len %d: %d %v", len(text), code, out)
		}
	}
	if len(got) != 2 || got[0].Text != "" || len([]rune(got[1].Text)) != pcMaxFieldText {
		t.Fatalf("long/empty text: %d %d", len(got), len([]rune(got[0].Text)))
	}
	// Too long and card numbers are refused before the worker.
	got = nil
	for _, c := range []struct {
		text string
		code int
	}{
		{strings.Repeat("é", pcMaxFieldText+1), 400},
		{"4111 1111 1111 1111", 403},
		{"4111-1111-1111-1111", 403},
		{"4222222222222", 403},
	} {
		code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
			"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": c.text}))
		if code != c.code || out["done"] != false || out["say"] == "" {
			t.Errorf("fill text %d chars: %d %v", len(c.text), code, out)
		}
	}
	if len(got) != 0 {
		t.Fatalf("refused text reached the worker: %+v", got)
	}

	// Validation: place, window, missing fields for each act.
	for _, body := range []map[string]any{
		{"act": "fill_field", "y": 0.2, "window": "W", "text": "x"},
		{"act": "fill_field", "x": -0.1, "y": 0.2, "window": "W", "text": "x"},
		{"act": "fill_field", "x": 1.1, "y": 0.2, "window": "W", "text": "x"},
		{"act": "fill_field", "x": 0.2, "y": 0.2, "window": "  ", "text": "x"},
		{"act": "pick_option", "x": 0.2, "y": 0.2, "window": "W", "text": ""},
		{"act": "pick_option", "x": 0.2, "y": 0.2, "text": "Germany"},
		{"act": "set_tick", "x": 0.2, "y": 0.2, "window": "W"},
		{"act": "set_tick", "x": 0.2, "window": "W", "on": true},
	} {
		code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(body))
		if code != 400 || out["done"] != false || out["say"] == "" {
			t.Errorf("%v: %d %v", body, code, out)
		}
	}
	// A long non-field request is still over the old 4 KB limit.
	got = nil
	pad := `{"act":"mute","on":true,"pad":"` + strings.Repeat("x", 5000) + `"}`
	if code, _ := pcReq(f.h, "POST", "/pc/do", pcTestKey, pad); code != 400 {
		t.Errorf("large mute: %d, want 400", code)
	}

	// Worker refusals keep done false, their extras and their status.
	answer = FieldResult{Done: false, Status: 403, Say: pcFieldSayPassword}
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": "x"}))
	if code != 403 || out["done"] != false || out["say"] != pcFieldSayPassword {
		t.Fatalf("password refusal: %d %v", code, out)
	}
	answer = fieldUnsupported(pcFieldSayFillNo)
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": "x"}))
	if code != 409 || out["done"] != false || out["unsupported"] != true || out["say"] != pcFieldSayFillNo {
		t.Fatalf("unsupported: %d %v", code, out)
	}
	if _, has := out["options"]; has {
		t.Fatalf("unsupported has options: %v", out)
	}
	answer = fieldAnother(pcFieldSayAnother)
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "name": "Email", "kind": "edit", "text": "x"}))
	if code != 409 || out["done"] != false || out["error"] != pcFieldSayAnother {
		t.Fatalf("another control: %d %v", code, out)
	}
	answer = FieldResult{Done: false, Status: 404, Say: "That option is not in the list.", Options: []string{"A", "B"}}
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "pick_option", "x": 0.3, "y": 0.24, "window": "W", "text": "C"}))
	if code != 404 || out["done"] != false || len(pcStrings(out["options"])) != 2 {
		t.Fatalf("options refusal: %d %v", code, out)
	}
	answer = FieldResult{Done: false, Status: 404, Say: "none", Options: []string{}}
	pcWriteOut := pcBody(answer)
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "pick_option", "x": 0.3, "y": 0.24, "window": "W", "text": "C"}))
	if code != 404 || out["options"] == nil || len(pcStrings(out["options"])) != 0 || strings.Contains(pcWriteOut, "options") == false {
		t.Fatalf("empty options refusal: %d %v", code, out)
	}
	answer = FieldResult{Done: false, Say: "no status"}
	code, _ = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "set_tick", "x": 0.3, "y": 0.24, "window": "W", "on": true}))
	if code != 409 {
		t.Fatalf("status default: %d", code)
	}

	// Errors, panic and timeout.
	for _, c := range []struct {
		err  error
		code int
	}{
		{errPCSlow, 504},
		{errPCMoved, 409},
		{errors.New("boom"), 500},
	} {
		answerErr = c.err
		code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
			"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": "x"}))
		if code != c.code || out["done"] != false || out["say"] == "" {
			t.Errorf("error %v: %d %v", c.err, code, out)
		}
	}
	answerErr = nil
	f.pc.Fields = func(context.Context, FieldRequest) (FieldResult, error) { panic("boom") }
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": "x"}))
	if code != 500 || out["done"] != false || out["say"] == "" {
		t.Fatalf("panic: %d %v", code, out)
	}
	f.pc.Fields = nil
	if code, _ = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": "x"})); code != 500 {
		t.Fatalf("nil fields: %d", code)
	}
	f.pc.fieldsWait = 30 * time.Millisecond
	block = true
	f.pc.Fields = func(ctx context.Context, req FieldRequest) (FieldResult, error) {
		got = append(got, req)
		close(started)
		<-ctx.Done()
		return FieldResult{}, ctx.Err()
	}
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "set_tick", "x": 0.3, "y": 0.24, "window": "W", "on": true}))
	if code != 504 || out["done"] != false || out["say"] == "" {
		t.Fatalf("timeout: %d %v", code, out)
	}
	// The slot is free again after the timeout.
	block = false
	f.pc.Fields = func(context.Context, FieldRequest) (FieldResult, error) {
		return fieldDone(true, "Turned it on."), nil
	}
	if code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "set_tick", "x": 0.3, "y": 0.24, "window": "W", "on": true})); code != 200 || out["match"] != true {
		t.Fatalf("after timeout: %d %v", code, out)
	}
	// One at a time with a controls read.
	if !f.pc.beginControls() {
		t.Fatal("slot already busy")
	}
	if code, _ = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "set_tick", "x": 0.3, "y": 0.24, "window": "W", "on": true})); code != 409 {
		t.Fatalf("busy: %d", code)
	}
	f.pc.endControls()

	code, out = pcReq(f.h, "GET", "/pc/lists", pcTestKey, "")
	if code != 200 {
		t.Fatal("lists:", code)
	}
	pcCheckStrings(t, "can", pcStrings(out["can"]), "files", "fields", "taskbar", "news", "send_to_mac", "outbox")
	for _, text := range []string{pcPairText("Mac", false), pcPairText("Mac", true)} {
		for _, part := range []string{"fill in boxes", "choose from lists", "set ticks", "password box"} {
			if !strings.Contains(text, part) {
				t.Errorf("pair text missing %q", part)
			}
		}
	}
}

func TestPCFieldHelperInputAndAnswer(t *testing.T) {
	req := FieldRequest{Act: "fill_field", X: 0.25, Y: 0.5, Window: "Save As", Text: "top secret text"}
	cmd, err := fieldHelperCmd(context.Background(), "antcloud-link.exe", req)
	if err != nil {
		t.Fatal(err)
	}
	if len(cmd.Args) != 2 || cmd.Args[0] != "antcloud-link.exe" || cmd.Args[1] != "-"+pcFieldsMode {
		t.Fatalf("command line: %v", cmd.Args)
	}
	joined := strings.Join(cmd.Args, " ")
	if strings.Contains(joined, req.Text) || strings.Contains(joined, req.Window) {
		t.Fatalf("content on the command line: %s", joined)
	}
	if cmd.Stdin == nil {
		t.Fatal("no stdin")
	}
	input, err := io.ReadAll(cmd.Stdin)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(input), "top secret text") {
		t.Fatalf("text not on stdin: %s", input)
	}
	back, err := readFieldRequest(strings.NewReader(string(input)))
	if err != nil || back != req {
		t.Fatalf("round trip: %+v %v", back, err)
	}
	if _, err := readFieldRequest(strings.NewReader("{")); err == nil {
		t.Error("bad JSON accepted")
	}
	long := FieldRequest{Act: "fill_field", Text: strings.Repeat("x", pcMaxFieldText+1)}
	data, _ := json.Marshal(long)
	if _, err := readFieldRequest(strings.NewReader(string(data))); err == nil {
		t.Error("too long text accepted")
	}
	if _, err := readFieldRequest(strings.NewReader(strings.Repeat("x", pcMaxFieldBody+1))); err == nil {
		t.Error("huge request accepted")
	}

	old := runFieldsHelper
	t.Cleanup(func() { runFieldsHelper = old })
	answer := func(res pcFieldsResult) ([]byte, error) {
		b, _ := json.Marshal(res)
		return b, nil
	}
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) {
		return answer(pcFieldsResult{Res: fieldDone(true, "Filled in the box.")})
	}
	res, err := fieldsFromHelper(context.Background(), req)
	if err != nil || !res.Done || res.Match == nil || !*res.Match || strings.Contains(res.Say, "top secret") {
		t.Fatalf("helper answer: %+v %v", res, err)
	}
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) {
		return answer(pcFieldsResult{Slow: true})
	}
	if _, err := fieldsFromHelper(context.Background(), req); !errors.Is(err, errPCSlow) {
		t.Errorf("slow helper: %v", err)
	}
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) {
		return answer(pcFieldsResult{Failed: true})
	}
	if _, err := fieldsFromHelper(context.Background(), req); err == nil || errors.Is(err, errPCSlow) {
		t.Errorf("failed helper: %v", err)
	}
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) { return nil, errors.New("exit status 1") }
	if _, err := fieldsFromHelper(context.Background(), req); err == nil {
		t.Error("crashed helper accepted")
	}
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) { return []byte("{"), nil }
	if _, err := fieldsFromHelper(context.Background(), req); err == nil {
		t.Error("garbage accepted")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) { return nil, ctx.Err() }
	if _, err := fieldsFromHelper(ctx, req); !errors.Is(err, errPCSlow) {
		t.Errorf("cancelled helper: %v", err)
	}

	// Through the HTTP route, using the real helper wrapper with a fake child.
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	f.pc.Fields = fieldsFromHelper
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) {
		return answer(pcFieldsResult{Res: fieldDone(true, "Chose that option.")})
	}
	code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "pick_option", "x": 0.3, "y": 0.2, "window": "Save As", "text": "Germany"}))
	if code != 200 || out["done"] != true || out["match"] != true {
		t.Fatalf("helper HTTP: %d %v", code, out)
	}
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) {
		return answer(pcFieldsResult{Slow: true})
	}
	if code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "pick_option", "x": 0.3, "y": 0.2, "window": "Save As", "text": "Germany"})); code != 504 || out["done"] != false {
		t.Fatalf("helper slow HTTP: %d %v", code, out)
	}
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) {
		return answer(pcFieldsResult{Failed: true})
	}
	if code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "pick_option", "x": 0.3, "y": 0.2, "window": "Save As", "text": "Germany"})); code != 500 || out["done"] != false {
		t.Fatalf("helper failed HTTP: %d %v", code, out)
	}
}

func TestPCFieldStopsWhenTheRequestEnds(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	started := make(chan struct{})
	seen := make(chan error, 1)
	f.pc.Fields = func(ctx context.Context, req FieldRequest) (FieldResult, error) {
		close(started)
		select {
		case <-ctx.Done():
			seen <- ctx.Err()
			return FieldResult{}, errPCSlow
		case <-time.After(500 * time.Millisecond):
			seen <- nil
			return fieldDone(true, "Filled in the box."), nil
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	r := httptest.NewRequest("POST", "http://127.0.0.1:47812/pc/do",
		strings.NewReader(pcBody(map[string]any{
			"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": "hello"}))).WithContext(ctx)
	r.Header.Set(gamesHeader, "1")
	r.Header.Set(pcKeyHeader, pcTestKey)
	w := httptest.NewRecorder()
	served := make(chan struct{})
	go func() {
		f.h.ServeHTTP(w, r)
		close(served)
	}()
	<-started
	cancel()
	<-served
	if err := <-seen; !errors.Is(err, context.Canceled) {
		t.Fatalf("the field worker saw %v, want the request's cancel", err)
	}
	if w.Code != http.StatusGatewayTimeout {
		t.Fatalf("code %d, want %d: %s", w.Code, http.StatusGatewayTimeout, w.Body.String())
	}
	var out map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &out)
	if out["done"] == true {
		t.Fatalf("said done after the request ended: %v", out)
	}
	if !f.pc.beginControls() {
		t.Fatal("the field slot was left busy")
	}
	f.pc.endControls()
}

func TestPCFieldOverlappingEdits(t *testing.T) {
	city := editAt("City", 300, 200, 700, 300)
	coupon := editAt("Coupon", 400, 225, 600, 275)
	o := newFakeFieldOS(t, map[string]*fakeAct{
		"City":   {name: "City", valuePattern: true},
		"Coupon": {name: "Coupon", valuePattern: true},
	}, city, coupon)
	o.title = "Profile"
	res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: 0.5, Y: 0.5,
		Window: "Profile", Name: "City", Kind: "edit", Text: "Paris"})
	wantRefused(t, res, err, 409, pcFieldSayAnother)
	if o.sets != 0 || o.focus != 0 {
		t.Fatalf("sets %d focus %d", o.sets, o.focus)
	}
}

func TestPCFieldTargetNameAndKind(t *testing.T) {
	box := editAt("box", 100, 100, 500, 140)
	x, y := fieldRect(box)
	newBox := func() (*fakeFieldOS, *fakeAct) {
		act := &fakeAct{name: "box", valuePattern: true}
		return newFakeFieldOS(t, map[string]*fakeAct{"box": act}, box), act
	}

	t.Run("same name and kind in another page of the same program", func(t *testing.T) {
		o, act := newBox()
		o.title = "Other page - Google Chrome"
		res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y,
			Window: "Inbox - Gmail - Google Chrome", Name: "BOX!", Kind: "edit", Text: "hi"})
		wantRefused(t, res, err, 409, pcFieldSayMoved)
		if act.value != "" || o.sets != 0 || o.focus != 0 {
			t.Fatalf("fill: %+v %v value %q sets %d focus %d", res, err, act.value, o.sets, o.focus)
		}
	})

	t.Run("same full title with name and kind fills", func(t *testing.T) {
		for _, c := range []struct{ want, got string }{
			{"Inbox - Gmail - Google Chrome", "Inbox - Gmail - Google Chrome"},
			{"Inbox - Gmail - Google Chrome", "(3) Inbox - Gmail - Google Chrome"},
			{"Inbox - Gmail - Google Chrome", "*Inbox - Gmail - Google Chrome"},
			{"Inbox - Gmail - Google Chrome", "Inbox - Gmail - Google Chrome *"},
			{"Inbox - Gmail - Google Chrome", "Inbox - Gmail - Google Chrome ●"},
			{"Inbox - Gmail - Microsoft Edge", "Inbox - Gmail and 2 more pages - Microsoft Edge"},
			{"Inbox - Gmail - Personal - Microsoft Edge", "Inbox - Gmail and 2 more pages - Personal - Microsoft Edge"},
			{"Inbox - Gmail - Microsoft Edge", "● Inbox - Gmail and 2 more pages - Microsoft Edge ●"},
		} {
			o, act := newBox()
			o.title = c.got
			res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y,
				Window: c.want, Name: "BOX!", Kind: "edit", Text: "hi"})
			if err != nil || !res.Done || act.value != "hi" {
				t.Fatalf("titles %q / %q: %+v %v value %q", c.want, c.got, res, err, act.value)
			}
		}
	})

	t.Run("another name or kind touches nothing", func(t *testing.T) {
		for _, c := range []struct{ name, kind string }{
			{"Email", "edit"},
			{"box", "checkbox"},
		} {
			o, act := newBox()
			res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y,
				Window: "Save As", Name: c.name, Kind: c.kind, Text: "hi"})
			wantRefused(t, res, err, 409, pcFieldSayAnother)
			if res.Error != pcFieldSayAnother || act.value != "" || o.sets != 0 || o.focus != 0 {
				t.Fatalf("%s/%s: res %+v value %q sets %d focus %d", c.name, c.kind, res, act.value, o.sets, o.focus)
			}
		}
	})

	t.Run("kind only needs the same full title", func(t *testing.T) {
		for _, title := range []string{"Save As", "(3) Save As", "*Save As", "● Save As"} {
			o, act := newBox()
			o.title = title
			res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y,
				Window: "Save As", Kind: "edit", Text: "hi"})
			if err != nil || !res.Done || act.value != "hi" {
				t.Fatalf("title %q: %+v %v value %q", title, res, err, act.value)
			}
		}
		for _, c := range []struct{ want, got string }{
			{"Save As", "Save As - Notepad"},
			{"Inbox - Gmail - Google Chrome", "Other page - Google Chrome"},
		} {
			o, act := newBox()
			o.title = c.got
			res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y,
				Window: c.want, Kind: "edit", Text: "hi"})
			wantRefused(t, res, err, 409, pcFieldSayMoved)
			if act.value != "" || o.sets != 0 {
				t.Fatalf("title %q/%q changed the box", c.want, c.got)
			}
		}
	})
}

func TestPCFieldPickAndTickNameAndKind(t *testing.T) {
	opts := []RawControl{optionAt("Germany", 0), optionAt("France", 1)}
	x, y := fieldRect(RawControl{Left: 100, Top: 100, Right: 400, Bottom: 130})

	t.Run("pick checks name and kind", func(t *testing.T) {
		act := &fakeAct{valuePattern: true, expandable: true, expandState: uiaExpandCollapsed}
		o := pickCombo(t, act, opts)
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y,
			Window: "Save As", Name: "Country", Kind: "combo box", Text: "Germany"})
		if err != nil || !res.Done || !o.acts["Germany"].selected {
			t.Fatalf("pick: %+v %v", res, err)
		}
		for _, c := range []struct{ name, kind string }{
			{"City", "combo box"},
			{"Country", "edit"},
		} {
			act := &fakeAct{valuePattern: true, expandable: true, expandState: uiaExpandCollapsed}
			o := pickCombo(t, act, opts)
			res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y,
				Window: "Save As", Name: c.name, Kind: c.kind, Text: "Germany"})
			wantRefused(t, res, err, 409, pcFieldSayAnother)
			if res.Error != pcFieldSayAnother || act.expandState != uiaExpandCollapsed || o.acts["Germany"].selected {
				t.Fatalf("%s/%s touched the list: %+v", c.name, c.kind, res)
			}
		}
	})

	t.Run("tick checks name and kind", func(t *testing.T) {
		check := RawControl{Type: uiaCheckBox, Name: "check", label: "Dark", Toggle: true, Enabled: true,
			Left: 100, Top: 100, Right: 140, Bottom: 140}
		cx, cy := fieldRect(check)
		act := &fakeAct{name: "check", toggle: true, toggleState: uiaToggleOff}
		o := newFakeFieldOS(t, map[string]*fakeAct{"check": act}, check)
		res, err := runFakeField(t, o, FieldRequest{Act: "set_tick", X: cx, Y: cy,
			Window: "Save As", Name: "check", Kind: "checkbox", On: true})
		if err != nil || !res.Done || act.toggleCalls != 1 {
			t.Fatalf("tick: %+v %v calls %d", res, err, act.toggleCalls)
		}
		for _, c := range []struct{ name, kind string }{
			{"other", "checkbox"},
			{"check", "switch"},
		} {
			act := &fakeAct{name: "check", toggle: true, toggleState: uiaToggleOff}
			o := newFakeFieldOS(t, map[string]*fakeAct{"check": act}, check)
			res, err := runFakeField(t, o, FieldRequest{Act: "set_tick", X: cx, Y: cy,
				Window: "Save As", Name: c.name, Kind: c.kind, On: true})
			wantRefused(t, res, err, 409, pcFieldSayAnother)
			if res.Error != pcFieldSayAnother || act.toggleCalls != 0 {
				t.Fatalf("%s/%s toggled %d: %+v", c.name, c.kind, act.toggleCalls, res)
			}
		}
	})
}

func TestPCFieldPickPlainListWithNameAndKind(t *testing.T) {
	opts := []RawControl{optionAt("Germany", 0), optionAt("France", 1)}
	x, y := fieldRect(RawControl{Left: 100, Top: 100, Right: 400, Bottom: 300})
	newList := func() (*fakeFieldOS, map[string]*fakeAct) {
		list := RawControl{Type: uiaListControl, Name: "list", label: "List", Enabled: true,
			Left: 100, Top: 100, Right: 400, Bottom: 300}
		act := &fakeAct{name: "list", selectableList: true}
		act.children = opts
		acts := map[string]*fakeAct{"list": act}
		for _, ch := range opts {
			acts[ch.Name] = &fakeAct{name: ch.Name, invokable: true, owner: act}
		}
		return newFakeFieldOS(t, acts, list), acts
	}

	for _, c := range []struct{ name, kind string }{
		{"France", "listitem"},
		{"France", "list item"},
		{"France", "list"},
		{"France", "list control"},
		{"list", "list"},
	} {
		t.Run("entry "+c.kind+"/"+c.name, func(t *testing.T) {
			o, acts := newList()
			res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y,
				Window: "Save As", Name: c.name, Kind: c.kind, Text: "France"})
			if err != nil || !res.Done || res.Match == nil || !*res.Match {
				t.Fatalf("pick: %+v %v", res, err)
			}
			if !acts["France"].selected {
				t.Error("France was not selected")
			}
		})
	}

	t.Run("missing entry stays another one now", func(t *testing.T) {
		o, acts := newList()
		res, err := runFakeField(t, o, FieldRequest{Act: "pick_option", X: x, Y: y,
			Window: "Save As", Name: "Spain", Kind: "listitem", Text: "France"})
		wantRefused(t, res, err, 409, pcFieldSayAnother)
		if acts["France"].invoked || acts["France"].selected {
			t.Fatal("the list was changed")
		}
	})
}

func TestPCFieldGoneCarriedThroughHelper(t *testing.T) {
	for _, c := range []struct {
		name string
		err  error
		mark pcFieldsResult
	}{
		{"slow", &uiaError{"find", uiaTimeout}, pcFieldsResult{Slow: true}},
		{"gone", &uiaError{"pattern", uiaElementNotAvailable}, pcFieldsResult{Gone: true}},
		{"failed", errors.New("boom"), pcFieldsResult{Failed: true}},
		{"none", nil, pcFieldsResult{}},
	} {
		t.Run("mark "+c.name, func(t *testing.T) {
			var res pcFieldsResult
			markFieldsResult(&res, c.err)
			if res.Slow != c.mark.Slow || res.Gone != c.mark.Gone || res.Failed != c.mark.Failed {
				t.Fatalf("got %+v, want %+v", res, c.mark)
			}
			back := fieldsResultError(res)
			if c.err == nil {
				if back != nil {
					t.Fatalf("nil error came back as %v", back)
				}
				return
			}
			if errors.Is(c.err, errPCSlow) {
				if !errors.Is(back, errPCSlow) {
					t.Fatalf("got %v, want slow", back)
				}
				return
			}
			if errors.Is(c.err, errPCFieldGone) {
				if !errors.Is(back, errPCFieldGone) {
					t.Fatalf("got %v, want gone", back)
				}
				return
			}
			if back == nil || errors.Is(back, errPCSlow) || errors.Is(back, errPCFieldGone) {
				t.Fatalf("got %v, want a plain failure", back)
			}
		})
	}

	old := runFieldsHelper
	t.Cleanup(func() { runFieldsHelper = old })
	runFieldsHelper = func(context.Context, FieldRequest) ([]byte, error) {
		return []byte(`{"res":{},"gone":true}`), nil
	}
	req := FieldRequest{Act: "fill_field", X: 0.25, Y: 0.5, Window: "Save As", Text: "x"}
	if _, err := fieldsFromHelper(context.Background(), req); !errors.Is(err, errPCFieldGone) {
		t.Fatalf("helper gone: %v", err)
	}

	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	f.pc.Fields = fieldsFromHelper
	code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "fill_field", "x": 0.3, "y": 0.24, "window": "Save As", "text": "x"}))
	if code != 409 || out["done"] != false || out["say"] != pcFieldSayGone {
		t.Fatalf("gone HTTP: %d %v", code, out)
	}
}

func TestPCFieldPatternFailureIsNotUnsupported(t *testing.T) {
	box := editAt("box", 100, 100, 500, 140)
	x, y := fieldRect(box)
	for _, c := range []struct {
		name     string
		code     uint32
		wantErr  bool
		wantUnsu bool
	}{
		{"control vanished", 0x80040201, true, false},
		{"windows refused", 0x80070005, true, false},
		{"windows broke off", 0x80004005, true, false},
		{"really no pattern", 0x80040204, false, true},
	} {
		t.Run(c.name, func(t *testing.T) {
			act := &fakeAct{name: "box", patternErr: c.code}
			o := newFakeFieldOS(t, map[string]*fakeAct{"box": act}, box)
			res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As", Text: "hi"})
			if c.wantErr {
				if err == nil || res.Done || res.Unsupported {
					t.Fatalf("got %+v %v, want an error and no unsupported", res, err)
				}
				if o.sets != 0 || o.focus != 0 {
					t.Fatalf("changed the box after a failed pattern: sets %d focus %d", o.sets, o.focus)
				}
				return
			}
			if err != nil || res.Done || !res.Unsupported || res.Status != 409 || res.Say != pcFieldSayFillNo {
				t.Fatalf("got %+v %v, want unsupported", res, err)
			}
			if !c.wantUnsu {
				t.Fatal("bad table")
			}
		})
	}

	t.Run("tick and pick too", func(t *testing.T) {
		check := RawControl{Type: uiaCheckBox, Name: "check", label: "Dark", Toggle: true, Enabled: true,
			Left: 100, Top: 100, Right: 140, Bottom: 140}
		cx, cy := fieldRect(check)
		o := newFakeFieldOS(t, map[string]*fakeAct{"check": {name: "check", toggle: true, patternErr: 0x80040201}}, check)
		res, err := runFakeField(t, o, FieldRequest{Act: "set_tick", X: cx, Y: cy, Window: "Save As", On: true})
		if err == nil || res.Done || res.Unsupported || o.acts["check"].toggleCalls != 0 {
			t.Fatalf("tick: %+v %v", res, err)
		}
		combo := RawControl{Type: uiaComboBox, Name: "combo", label: "Country", Enabled: true,
			Left: 100, Top: 100, Right: 400, Bottom: 130}
		act := &fakeAct{name: "combo", expandable: true, expandState: uiaExpandCollapsed, patternErr: 0x80040201}
		o2 := newFakeFieldOS(t, map[string]*fakeAct{"combo": act}, combo)
		res, err = runFakeField(t, o2, FieldRequest{Act: "pick_option", X: x, Y: y, Window: "Save As", Text: "Germany"})
		if err == nil || res.Done || res.Unsupported || act.expandState != uiaExpandCollapsed {
			t.Fatalf("pick: %+v %v", res, err)
		}
	})
}

// A choice box with a text box in it: /controls may name either of them.
func TestPCFieldChoiceBoxWithTextBox(t *testing.T) {
	combo := RawControl{Type: uiaComboBox, Name: "combo", label: "Country", Enabled: true,
		Left: 100, Top: 100, Right: 400, Bottom: 130}
	for _, inner := range []RawControl{
		{Type: uiaEdit, Name: "edit", Enabled: true, Left: 100, Top: 100, Right: 400, Bottom: 130},
		{Type: uiaEdit, Name: "edit", Enabled: true, Left: 102, Top: 102, Right: 370, Bottom: 128},
	} {
		x, y := fieldRect(inner)
		for _, want := range []struct {
			name, kind string
			ok         bool
		}{{"Country", "combo box", true}, {"City", "combo box", false}, {"City", "edit", false}} {
			o := newFakeFieldOS(t, map[string]*fakeAct{
				"combo": {name: "combo", valuePattern: true},
				"edit":  {name: "edit", valuePattern: true},
			}, combo, inner)
			res, err := runFakeField(t, o, FieldRequest{Act: "fill_field", X: x, Y: y, Window: "Save As",
				Name: want.name, Kind: want.kind, Text: "France"})
			if err != nil || res.Done != want.ok || (!want.ok && res.Error != pcFieldSayAnother) {
				t.Fatalf("%+v: %+v %v", want, res, err)
			}
		}
	}
}

func pressRaw(typ int32, name string) RawControl {
	return RawControl{Type: typ, Name: name, label: name, Enabled: true,
		Left: 100, Top: 100, Right: 200, Bottom: 140}
}

func pressTotal(a *fakeAct) int {
	return a.invokeCalls + a.selectCalls + a.toggleCalls + a.expandCalls + a.collapseCalls
}

func TestPCFieldPressControlTypesAndPatterns(t *testing.T) {
	cases := []struct {
		name        string
		raw         RawControl
		act         func() *fakeAct
		done        bool
		unsupported bool
		presses     int
	}{
		{"button invoke", pressRaw(uiaButton, "Save"), func() *fakeAct { return &fakeAct{name: "Save", invokable: true} }, true, false, 1},
		{"button toggle", pressRaw(uiaButton, "Switch"), func() *fakeAct { return &fakeAct{name: "Switch", toggle: true, toggleState: uiaToggleOff} }, true, false, 1},
		{"button expand collapsed", pressRaw(uiaButton, "More"), func() *fakeAct { return &fakeAct{name: "More", expandable: true, expandState: uiaExpandCollapsed} }, true, false, 1},
		{"button collapse expanded", pressRaw(uiaButton, "More"), func() *fakeAct { return &fakeAct{name: "More", expandable: true, expandState: uiaExpandExpanded} }, true, false, 1},
		{"button without a pattern", pressRaw(uiaButton, "Legacy"), func() *fakeAct { return &fakeAct{name: "Legacy"} }, false, true, 0},
		{"button unsupported", pressRaw(uiaButton, "Save"), func() *fakeAct { return &fakeAct{name: "Save"} }, false, true, 0},
		{"hyperlink invoke", pressRaw(uiaHyperlink, "Link"), func() *fakeAct { return &fakeAct{name: "Link", invokable: true} }, true, false, 1},
		{"hyperlink toggle", pressRaw(uiaHyperlink, "Link"), func() *fakeAct { return &fakeAct{name: "Link", toggle: true} }, true, false, 1},
		{"hyperlink expand", pressRaw(uiaHyperlink, "Link"), func() *fakeAct { return &fakeAct{name: "Link", expandable: true, expandState: uiaExpandCollapsed} }, true, false, 1},
		{"hyperlink unsupported", pressRaw(uiaHyperlink, "Link"), func() *fakeAct { return &fakeAct{name: "Link"} }, false, true, 0},
		{"tab select", pressRaw(uiaTabItem, "Home"), func() *fakeAct { return &fakeAct{name: "Home", selectionItem: true} }, true, false, 1},
		{"tab already selected", pressRaw(uiaTabItem, "Home"), func() *fakeAct { return &fakeAct{name: "Home", selectionItem: true, selected: true} }, true, false, 0},
		{"tab invoke fallback", pressRaw(uiaTabItem, "Home"), func() *fakeAct { return &fakeAct{name: "Home", invokable: true} }, true, false, 1},
		{"tab unsupported", pressRaw(uiaTabItem, "Home"), func() *fakeAct { return &fakeAct{name: "Home"} }, false, true, 0},
		{"menu invoke", pressRaw(uiaMenuItem, "Copy"), func() *fakeAct { return &fakeAct{name: "Copy", invokable: true} }, true, false, 1},
		{"menu expand", pressRaw(uiaMenuItem, "Copy"), func() *fakeAct { return &fakeAct{name: "Copy", expandable: true, expandState: uiaExpandExpanded} }, true, false, 1},
		{"menu unsupported", pressRaw(uiaMenuItem, "Copy"), func() *fakeAct { return &fakeAct{name: "Copy"} }, false, true, 0},
		{"split invoke", pressRaw(uiaSplitButton, "Share"), func() *fakeAct { return &fakeAct{name: "Share", invokable: true} }, true, false, 1},
		{"split expand", pressRaw(uiaSplitButton, "Share"), func() *fakeAct { return &fakeAct{name: "Share", expandable: true, expandState: uiaExpandExpanded} }, true, false, 1},
		{"split unsupported", pressRaw(uiaSplitButton, "Share"), func() *fakeAct { return &fakeAct{name: "Share"} }, false, true, 0},
		{"button prefers invoke", pressRaw(uiaButton, "Save"), func() *fakeAct {
			return &fakeAct{name: "Save", invokable: true, toggle: true, expandable: true}
		}, true, false, 1},
		{"button prefers toggle", pressRaw(uiaButton, "Switch"), func() *fakeAct {
			return &fakeAct{name: "Switch", toggle: true, expandable: true}
		}, true, false, 1},
		{"button prefers expand", pressRaw(uiaButton, "More"), func() *fakeAct {
			return &fakeAct{name: "More", expandable: true, expandState: uiaExpandCollapsed}
		}, true, false, 1},
		{"tab prefers select", pressRaw(uiaTabItem, "Home"), func() *fakeAct {
			return &fakeAct{name: "Home", selectionItem: true, invokable: true}
		}, true, false, 1},
		{"menu prefers invoke", pressRaw(uiaMenuItem, "Copy"), func() *fakeAct {
			return &fakeAct{name: "Copy", invokable: true, expandable: true}
		}, true, false, 1},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			act := c.act()
			o := newFakeFieldOS(t, map[string]*fakeAct{c.raw.Name: act}, c.raw)
			x, y := fieldRect(c.raw)
			res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
				Window: "Save As", Name: c.raw.Name})
			if err != nil {
				t.Fatalf("error %v", err)
			}
			if res.Done != c.done {
				t.Fatalf("done %v, want %v: %+v", res.Done, c.done, res)
			}
			if c.unsupported {
				if !res.Unsupported || res.Status != 409 || res.Say != pcFieldSayPressNo {
					t.Fatalf("unsupported: %+v", res)
				}
			} else if c.done && (res.Say != pcFieldSayPressed || res.Match == nil || !*res.Match) {
				t.Fatalf("answer: %+v", res)
			}
			if got := pressTotal(act); got != c.presses {
				t.Fatalf("press calls %d, want %d: %+v", got, c.presses, act)
			}
			switch c.name {
			case "button prefers invoke", "hyperlink invoke", "menu invoke", "split invoke", "menu prefers invoke", "tab invoke fallback":
				if act.invokeCalls != 1 {
					t.Fatalf("invoke calls %d", act.invokeCalls)
				}
			case "button prefers toggle", "hyperlink toggle":
				if act.toggleCalls != 1 {
					t.Fatalf("toggle calls %d", act.toggleCalls)
				}
			case "button expand collapsed", "button prefers expand", "hyperlink expand", "menu expand", "split expand":
				if act.expandCalls != 1 {
					t.Fatalf("expand calls %d", act.expandCalls)
				}
			case "button collapse expanded":
				if act.collapseCalls != 1 {
					t.Fatalf("collapse calls %d", act.collapseCalls)
				}
			case "tab select", "tab prefers select":
				if act.selectCalls != 1 || !act.selected {
					t.Fatalf("select calls %d selected %v", act.selectCalls, act.selected)
				}
			}
		})
	}
}

func TestPCFieldPressPrefersNameAndRefuses(t *testing.T) {
	big := RawControl{Type: uiaButton, Name: "OK", label: "OK", Enabled: true, Left: 100, Top: 100, Right: 300, Bottom: 180}
	small := RawControl{Type: uiaButton, Name: "Cancel", label: "Cancel", Enabled: true, Left: 120, Top: 110, Right: 160, Bottom: 150}
	x, y := fieldRect(small)

	t.Run("prefers the wanted name over the smallest", func(t *testing.T) {
		ok := &fakeAct{name: "OK", invokable: true}
		cancel := &fakeAct{name: "Cancel", invokable: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"OK": ok, "Cancel": cancel}, big, small)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "OK", Kind: "button"})
		if err != nil || !res.Done || res.Say != pcFieldSayPressed {
			t.Fatalf("press: %+v %v", res, err)
		}
		if ok.invokeCalls != 1 || cancel.invokeCalls != 0 {
			t.Fatalf("OK %d Cancel %d", ok.invokeCalls, cancel.invokeCalls)
		}
	})

	t.Run("name mismatch presses nothing", func(t *testing.T) {
		ok := &fakeAct{name: "OK", invokable: true}
		cancel := &fakeAct{name: "Cancel", invokable: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"OK": ok, "Cancel": cancel}, big, small)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "Apply"})
		if err != nil || res.Done || res.Error != pcFieldSayAnother {
			t.Fatalf("mismatch: %+v %v", res, err)
		}
		if pressTotal(ok) != 0 || pressTotal(cancel) != 0 {
			t.Fatal("something was pressed")
		}
	})

	t.Run("kind mismatch presses nothing", func(t *testing.T) {
		ok := &fakeAct{name: "OK", invokable: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"OK": ok}, big)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "OK", Kind: "link"})
		if err != nil || res.Done || res.Error != pcFieldSayAnother || ok.invokeCalls != 0 {
			t.Fatalf("kind mismatch: %+v %v calls %d", res, err, ok.invokeCalls)
		}
	})

	t.Run("switched off", func(t *testing.T) {
		off := small
		off.Name, off.label, off.Enabled = "Save", "Save", false
		act := &fakeAct{name: "Save", invokable: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"Save": act}, off)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "Save"})
		wantRefused(t, res, err, 409, pcFieldSayOff)
		if pressTotal(act) != 0 {
			t.Fatal("a switched off control was pressed")
		}
	})

	t.Run("nothing there", func(t *testing.T) {
		act := &fakeAct{name: "OK", invokable: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"OK": act}, big)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: 0.9, Y: 0.9,
			Window: "Save As", Name: "OK"})
		wantRefused(t, res, err, 404, pcFieldSayPressNone)
		if pressTotal(act) != 0 {
			t.Fatal("something was pressed")
		}
	})

	t.Run("wrong window", func(t *testing.T) {
		act := &fakeAct{name: "OK", invokable: true}
		o := newFakeFieldOS(t, map[string]*fakeAct{"OK": act}, big)
		o.title = "Other"
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "OK"})
		wantRefused(t, res, err, 409, pcFieldSayMoved)
		if pressTotal(act) != 0 {
			t.Fatal("something was pressed")
		}
	})
}

func TestPCFieldPressHangsButReportsSent(t *testing.T) {
	raw := pressRaw(uiaButton, "Save")
	started := make(chan struct{})
	release := make(chan struct{})
	released := make(chan struct{})
	act := &fakeAct{name: "Save", invokable: true, toggle: true, expandable: true,
		pressStarted: started, pressRelease: release, patternReleased: released}
	o := newFakeFieldOS(t, map[string]*fakeAct{"Save": act}, raw)
	x, y := fieldRect(raw)
	begin := time.Now()
	res, err := runFieldAction(o, FieldRequest{Act: "press_control", X: x, Y: y,
		Window: "Save As", Name: "Save"}, time.Now().Add(5*time.Second))
	elapsed := time.Since(begin)
	if err != nil || !res.Done || res.Say != pcFieldSayPressSlow || res.Match == nil || *res.Match {
		t.Fatalf("hung press: %+v %v", res, err)
	}
	if elapsed < time.Second || elapsed > 3*time.Second {
		t.Fatalf("answer took %v, want about 1.5s", elapsed)
	}
	select {
	case <-started:
	default:
		t.Fatal("the press call never started")
	}
	if act.invokeCalls != 1 || act.toggleCalls != 0 || act.expandCalls != 0 {
		t.Fatalf("press calls: invoke %d toggle %d expand %d", act.invokeCalls, act.toggleCalls, act.expandCalls)
	}
	close(release)
	select {
	case <-released:
	case <-time.After(time.Second):
		t.Fatal("the pattern was not given back")
	}
	o.clean(t)
}

func TestPCFieldPressErrorNeverPressesAgain(t *testing.T) {
	raw := pressRaw(uiaButton, "Save")
	x, y := fieldRect(raw)

	t.Run("error is not followed by another pattern", func(t *testing.T) {
		act := &fakeAct{name: "Save", invokable: true, toggle: true, expandable: true,
			pressErr: 0x80004005}
		o := newFakeFieldOS(t, map[string]*fakeAct{"Save": act}, raw)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "Save"})
		if err != nil || !res.Done || res.Match == nil || *res.Match {
			t.Fatalf("error result: %+v %v", res, err)
		}
		if act.invokeCalls != 1 || act.toggleCalls != 0 || act.expandCalls != 0 {
			t.Fatalf("calls: invoke %d toggle %d expand %d",
				act.invokeCalls, act.toggleCalls, act.expandCalls)
		}
	})

	t.Run("timeout error means not answered yet", func(t *testing.T) {
		act := &fakeAct{name: "Save", invokable: true, toggle: true, pressErr: uiaTimeout}
		o := newFakeFieldOS(t, map[string]*fakeAct{"Save": act}, raw)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "Save"})
		if err != nil || !res.Done || res.Match == nil || *res.Match || res.Say != pcFieldSayPressSlow ||
			act.invokeCalls != 1 || act.toggleCalls != 0 {
			t.Fatalf("timeout press: %+v %v calls %d/%d", res, err, act.invokeCalls, act.toggleCalls)
		}
	})

	t.Run("tab select error does not try invoke", func(t *testing.T) {
		tab := pressRaw(uiaTabItem, "Home")
		tx, ty := fieldRect(tab)
		act := &fakeAct{name: "Home", selectionItem: true, invokable: true, pressErr: 0x80004005}
		o := newFakeFieldOS(t, map[string]*fakeAct{"Home": act}, tab)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: tx, Y: ty,
			Window: "Save As", Name: "Home"})
		if err != nil || !res.Done || res.Match == nil || *res.Match {
			t.Fatalf("select error: %+v %v", res, err)
		}
		if act.selectCalls != 1 || act.invokeCalls != 0 {
			t.Fatalf("calls: select %d invoke %d", act.selectCalls, act.invokeCalls)
		}
	})

	t.Run("pattern error is an error and does not press", func(t *testing.T) {
		act := &fakeAct{name: "Save", invokable: true, patternErr: uiaElementNotAvailable}
		o := newFakeFieldOS(t, map[string]*fakeAct{"Save": act}, raw)
		res, err := runFakeField(t, o, FieldRequest{Act: "press_control", X: x, Y: y,
			Window: "Save As", Name: "Save"})
		if err == nil || res.Done || res.Unsupported || act.invokeCalls != 0 {
			t.Fatalf("pattern error: %+v %v calls %d", res, err, act.invokeCalls)
		}
	})
}

func TestPCFieldPressWritesSentBeforeCall(t *testing.T) {
	raw := pressRaw(uiaButton, "Save")
	act := &fakeAct{name: "Save", invokable: true}
	o := newFakeFieldOS(t, map[string]*fakeAct{"Save": act}, raw)
	o.helperMode = true
	old := os.Stdout
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	os.Stdout = w
	restored := false
	restore := func() {
		if !restored {
			os.Stdout = old
			restored = true
			w.Close()
		}
	}
	defer restore()
	x, y := fieldRect(raw)
	res, rerr := runFieldAction(o, FieldRequest{Act: "press_control", X: x, Y: y,
		Window: "Save As", Name: "Save"}, time.Now().Add(time.Second))
	restore()
	out, _ := io.ReadAll(r)
	r.Close()
	o.clean(t)
	if rerr != nil || !res.Done || res.Say != pcFieldSayPressed {
		t.Fatalf("helper press: %+v %v", res, rerr)
	}
	if string(out) != string(pcFieldSentLine) {
		t.Fatalf("sent line %q", out)
	}
	if act.invokeCalls != 1 {
		t.Fatalf("invoke calls %d", act.invokeCalls)
	}
}

func TestPCFieldPressHTTP(t *testing.T) {
	var calls pcCalls
	f := newPCFixture(t, &calls)
	calls.answer = true
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	var got []FieldRequest
	f.pc.Fields = func(ctx context.Context, req FieldRequest) (FieldResult, error) {
		got = append(got, req)
		return fieldDone(true, pcFieldSayPressed), nil
	}
	for _, body := range []map[string]any{
		{"act": "press_control", "x": 0.2, "y": 0.2, "window": "W"},
		{"act": "press_control", "x": 0.2, "y": 0.2, "window": "W", "name": "  "},
		{"act": "press_control", "x": 0.2, "y": 0.2, "name": "OK"},
		{"act": "press_control", "y": 0.2, "window": "W", "name": "OK"},
	} {
		code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(body))
		if code != 400 || out["done"] != false || out["say"] == "" {
			t.Errorf("%v: %d %v", body, code, out)
		}
	}
	if len(got) != 0 {
		t.Fatalf("bad requests reached the worker: %+v", got)
	}
	calls.reset()
	code, out := pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "press_control", "x": 0.3, "y": 0.24, "window": "Save As", "name": "OK", "kind": "button"}))
	if code != 200 || out["done"] != true || out["match"] != true || out["say"] != pcFieldSayPressed {
		t.Fatalf("press http: %d %v", code, out)
	}
	if len(got) != 1 || got[0].Act != "press_control" || got[0].Name != "OK" || got[0].Kind != "button" ||
		got[0].Window != "Save As" || got[0].X != 0.3 || got[0].Y != 0.24 {
		t.Fatalf("worker request: %+v", got)
	}
	pcCheckStrings(t, "logs", calls.logs, "pc press_control")
	f.pc.Fields = func(context.Context, FieldRequest) (FieldResult, error) {
		return fieldDone(false, pcFieldSayPressSlow), nil
	}
	code, out = pcReq(f.h, "POST", "/pc/do", pcTestKey, pcBody(map[string]any{
		"act": "press_control", "x": 0.3, "y": 0.24, "window": "Save As", "name": "OK"}))
	if code != 200 || out["done"] != true || out["match"] != false || out["say"] != pcFieldSayPressSlow {
		t.Fatalf("slow press http: %d %v", code, out)
	}
}

func TestPCFieldPressHelperChild(t *testing.T) {
	mode := os.Getenv("ANTCLOUD_FIELD_PRESS_CHILD")
	if mode == "" {
		return
	}
	os.Stdout.Write(pcFieldSentLine)
	if mode == "hang" {
		time.Sleep(30 * time.Second)
	} else {
		out, _ := json.Marshal(pcFieldsResult{Res: fieldDone(true, pcFieldSayPressed)})
		os.Stdout.Write(append(out, '\n'))
	}
	os.Exit(0)
}

func TestPCFieldPressParentWaitsAndEndsTheChild(t *testing.T) {
	if os.Getenv("ANTCLOUD_FIELD_PRESS_CHILD") != "" {
		t.Skip("child")
	}
	run := func(mode string) (pcFieldsResult, time.Duration, error) {
		cmd := exec.Command(os.Args[0], "-test.run=^TestPCFieldPressHelperChild$")
		cmd.Env = append(os.Environ(), "ANTCLOUD_FIELD_PRESS_CHILD="+mode)
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		begin := time.Now()
		out, err := runFieldsHelperCmd(ctx, cmd)
		var res pcFieldsResult
		if err == nil {
			err = json.Unmarshal(out, &res)
		}
		return res, time.Since(begin), err
	}
	t.Run("no answer in time", func(t *testing.T) {
		res, elapsed, err := run("hang")
		if err != nil || !res.Res.Done || res.Res.Say != pcFieldSayPressSlow ||
			res.Res.Match == nil || *res.Res.Match {
			t.Fatalf("hung helper: %+v %v", res, err)
		}
		if elapsed < time.Second || elapsed > 3*time.Second {
			t.Fatalf("answer took %v, want about 1.5s", elapsed)
		}
	})
	t.Run("answer in time", func(t *testing.T) {
		res, elapsed, err := run("answer")
		if err != nil || !res.Res.Done || res.Res.Say != pcFieldSayPressed {
			t.Fatalf("helper answer: %+v %v", res, err)
		}
		if elapsed > time.Second {
			t.Fatalf("answer took %v", elapsed)
		}
	})
}

func TestPCFieldNamesOfSignsOnlyMustBeTheSame(t *testing.T) {
	arrow, none := pressRaw(uiaButton, "\u2192"), pressRaw(uiaButton, "")
	if !pcFieldSameControl(arrow, "\u2192", "") || pcFieldSameControl(none, "\u2192", "") ||
		pcFieldSameControl(arrow, "\u2715", "") {
		t.Fatal("signs were not compared")
	}
}

func TestPCFieldPressTakesTheOneWhoseMiddleWasGiven(t *testing.T) {
	at := func(l, tp, r, b float64) liveControl {
		c := pressRaw(uiaButton, "Save")
		c.Left, c.Top, c.Right, c.Bottom = l, tp, r, b
		return liveControl{raw: c}
	}
	cs := []liveControl{at(140, 90, 160, 110), at(0, 0, 320, 200)}
	if i, _ := pickPressControl(cs, "Save", "", 150, 100); i != 0 {
		t.Fatal("the nearer one was not taken:", i)
	}
	cs[0], cs[1] = at(148, 98, 200, 130), at(0, 0, 300, 200)
	if i, _ := pickPressControl(cs, "Save", "", 150, 100); i != 1 {
		t.Fatal("a smaller one beside the place was taken:", i)
	}
}

func TestPCFieldPressSentLateIsNeverCalledNotPressed(t *testing.T) {
	old := runFieldsHelper
	defer func() { runFieldsHelper = old }()
	runFieldsHelper = func(ctx context.Context, req FieldRequest) ([]byte, error) {
		<-ctx.Done()
		out, _ := json.Marshal(pcFieldsResult{Res: fieldDone(false, pcFieldSayPressSlow)})
		return out, nil
	}
	for name, act := range map[string]func(context.Context, FieldRequest) (FieldResult, error){
		"answer after the limit": fieldsFromHelper,
		"no answer at all": func(context.Context, FieldRequest) (FieldResult, error) {
			time.Sleep(time.Second)
			return FieldResult{}, errPCSlow
		},
	} {
		p := &PC{Fields: act, fieldsWait: 20 * time.Millisecond}
		w := httptest.NewRecorder()
		p.runField(w, context.Background(), FieldRequest{Act: "press_control"})
		if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"done":true`) ||
			!strings.Contains(w.Body.String(), `"match":false`) {
			t.Fatal(name, w.Code, w.Body.String())
		}
	}
}
