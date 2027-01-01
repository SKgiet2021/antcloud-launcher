package main

import (
	"errors"
	"strings"
	"testing"
	"time"
	"unicode/utf16"
	"unsafe"
)

// fakeUIA behaves like Windows as far as the reader can tell, and counts what
// is handed out and given back.
type fakeUIA struct {
	t        *testing.T
	objects  map[unsafe.Pointer]*fakeObject
	texts    map[*uint16]int // times still to be freed
	variants int             // handed out and not cleared
	calls    int
	failAt   int // this call fails; 0 is none
	failWith uint32
	empty    bool // that call says yes and hands over nothing
	windows  map[uintptr][]RawControl
	find     uint32 // what looking for controls answers
	noneNull bool
	timeouts []uintptr
	names    int
	values   int                 // ValueValue cached properties handed out
	sets     int                 // ValuePattern.SetValue calls
	focus    int                 // SetFocus calls
	acts     map[string]*fakeAct // live pattern behaviour, by control name
	asked    []string            // the function names, in order

	unsupported map[uintptr]uint32 // AddProperty refuses these properties
	addedProps  []uintptr          // properties asked for in the cache
	askedProps  []uintptr          // cached properties read from controls
}

type fakeObject struct {
	kind    string
	version int
	refs    int
	items   []RawControl
	raw     RawControl
	act     *fakeAct
	pattern string
}

func newFakeUIA(t *testing.T, items ...RawControl) *fakeUIA {
	return &fakeUIA{t: t, objects: map[unsafe.Pointer]*fakeObject{}, texts: map[*uint16]int{},
		windows: map[uintptr][]RawControl{1: items}, failWith: 0x80004005}
}

func (f *fakeUIA) make(o *fakeObject) unsafe.Pointer {
	o.refs = 1
	p := unsafe.Pointer(o)
	f.objects[p] = o
	return p
}

func (f *fakeUIA) freeText(p *uint16) {
	if p == nil {
		return
	}
	if f.texts[p] != 1 {
		f.t.Errorf("a text was freed that is not there any more")
	}
	f.texts[p]--
}

func (f *fakeUIA) allocText(s string) *uint16 {
	text := append(utf16.Encode([]rune(s)), 0)
	p := &text[0]
	f.texts[p] = 1
	return p
}

func (f *fakeUIA) clear(v *pcVariant) {
	if v.vt == variantBSTR && f.objects != nil {
		p := *(**uint16)(unsafe.Pointer(&v.lo))
		if p != nil && f.texts[p] > 0 {
			f.texts[p]--
		}
	}
	if v.vt != 0 { // clearing an empty one is allowed
		f.variants--
	}
	v.vt = 0
}

func (f *fakeUIA) actOf(o *fakeObject) *fakeAct {
	if o == nil || f.acts == nil {
		return nil
	}
	return f.acts[o.raw.Name]
}

func (f *fakeUIA) call(object unsafe.Pointer, slot int, args ...uiaArg) uint32 {
	o := f.objects[object]
	if o == nil || o.refs <= 0 {
		f.t.Fatalf("function %d of something already given back", slot)
	}
	table := map[string][]string{"uia": uiaTable[:58], "cache": uiaCacheTable, "element": uiaElementTable,
		"array": uiaArrayTable, "condition": uiaCacheTable[:3]}[o.kind]
	if o.kind == "uia" && o.version == 2 {
		table = uiaTable
	}
	if o.kind == "pattern" {
		switch o.pattern {
		case "value":
			table = uiaValueTable
		case "invoke":
			table = uiaInvokeTable
		case "expand":
			table = uiaExpandCollapseTable
		case "selection":
			table = uiaSelectionTable
		case "selection item":
			table = uiaSelectionItemTable
		case "toggle":
			table = uiaToggleTable
		case "scroll item":
			table = uiaScrollItemTable
		case "item container":
			table = uiaItemContainerTable
		}
	}
	if slot >= len(table) {
		f.t.Fatalf("function %d does not exist in %s: this would crash", slot, o.kind)
	}
	name := table[slot]
	if name == "Release" {
		o.refs--
		return 0
	}
	f.asked = append(f.asked, name)
	f.calls++
	if f.calls == f.failAt {
		if f.empty {
			return 0
		}
		return f.failWith
	}
	out := func(i int, o *fakeObject) uint32 { *(*unsafe.Pointer)(args[i].p) = f.make(o); return 0 }
	number := func(v int32) uint32 { *(*int32)(args[0].p) = v; return 0 }
	yes := func(b bool) int32 {
		if b {
			return 1
		}
		return 0
	}
	switch name {
	case "get_ControlViewCondition":
		return out(0, &fakeObject{kind: "condition"})
	case "CreatePropertyCondition":
		if v := (*pcVariant)(args[1].p); args[0].n != uiaPropControlType || v.vt != variantInt || v.lo < 50000 || v.lo > 50040 {
			f.t.Errorf("odd condition %d %+v", args[0].n, v)
		}
		return out(2, &fakeObject{kind: "condition"})
	case "CreateOrConditionFromNativeArray":
		for _, c := range unsafe.Slice((*unsafe.Pointer)(args[0].p), int(args[1].n)) {
			if f.objects[c].refs != 1 {
				f.t.Error("a condition was given back too early")
			}
		}
		return out(2, &fakeObject{kind: "condition"})
	case "CreateCacheRequest":
		return out(0, &fakeObject{kind: "cache"})
	case "put_ConnectionTimeout", "put_TransactionTimeout":
		f.timeouts = append(f.timeouts, args[0].n)
	case "AddProperty":
		f.addedProps = append(f.addedProps, args[0].n)
		if hr := f.unsupported[args[0].n]; hr != 0 {
			return hr
		}
	case "put_TreeScope", "put_TreeFilter", "put_AutomationElementMode":
	case "ElementFromHandle":
		items, ok := f.windows[args[0].n]
		if !ok {
			return 0x80040201 // UIA_E_ELEMENTNOTAVAILABLE
		}
		return out(1, &fakeObject{kind: "element", items: items})
	case "FindAllBuildCache":
		if args[0].n != uiaTreeScopeDescendants || f.objects[args[1].p].kind != "condition" || f.objects[args[2].p].kind != "cache" {
			f.t.Error("odd question", args)
		}
		if f.find != 0 {
			return f.find
		}
		if len(o.items) == 0 && f.noneNull {
			return 0
		}
		return out(3, &fakeObject{kind: "array", items: o.items})
	case "get_Length":
		return number(int32(len(o.items)))
	case "GetElement":
		raw := o.items[args[0].n]
		el := &fakeObject{kind: "element", raw: raw}
		if a := f.actOf(el); a != nil {
			el.act = a
			el.items = a.children
		}
		return out(1, el)
	case "get_CachedControlType":
		return number(o.raw.Type)
	case "get_CachedIsPassword":
		return number(yes(o.raw.Password))
	case "get_CachedIsEnabled":
		return number(yes(o.raw.Enabled))
	case "get_CachedIsOffscreen":
		return number(yes(o.raw.Offscreen))
	case "get_CachedName":
		f.names++
		if o.raw.Name != "" { // Windows hands over nothing for an empty name
			text := append(utf16.Encode([]rune(o.raw.Name)), 0)
			f.texts[&text[0]] = 1
			*(**uint16)(args[0].p) = &text[0]
		}
	case "get_CachedBoundingRectangle":
		*(*pcRect)(args[0].p) = pcRect{int32(o.raw.Left), int32(o.raw.Top), int32(o.raw.Right), int32(o.raw.Bottom)}
	case "get_CachedLabeledBy":
		if o.raw.label != "" {
			return out(0, &fakeObject{kind: "element", raw: RawControl{Name: o.raw.label}})
		}
	case "GetCachedPropertyValue":
		f.askedProps = append(f.askedProps, args[0].n)
		if hr := f.unsupported[args[0].n]; hr != 0 {
			return hr
		}
		v := (*pcVariant)(args[1].p)
		*v = pcVariant{vt: variantBool}
		f.variants++
		on := false
		setText := func(s string) {
			if s != "" {
				p := f.allocText(s)
				v.vt, v.lo = variantBSTR, uint64(uintptr(unsafe.Pointer(p)))
			}
		}
		switch args[0].n {
		case uiaPropIsToggleAvailable:
			on = o.raw.Toggle
		case uiaPropIsSelectAvailable:
			on = o.raw.Selection
		case uiaPropSelectionSelected:
			on = o.raw.Selected
		case uiaPropToggleState:
			v.vt, v.lo = variantInt, uint64(yes(o.raw.ToggleOn))
		case uiaPropIsValueAvailable:
			on = o.raw.valuePattern
		case uiaPropValueIsReadOnly:
			on = o.raw.readOnly
		case uiaPropValueValue:
			f.values++
			if o.raw.valueOK {
				p := f.allocText(o.raw.value)
				v.vt, v.lo = variantBSTR, uint64(uintptr(unsafe.Pointer(p)))
			}
		case uiaPropHelpText:
			setText(o.raw.helpText)
		case uiaPropFullDescription:
			setText(o.raw.fullDescription)
		case uiaPropLegacyName:
			setText(o.raw.legacyName)
		case uiaPropLegacyDescription:
			setText(o.raw.legacyDescription)
		case uiaPropLegacyHelp:
			setText(o.raw.legacyHelp)
		case uiaPropAutomationId:
			setText(o.raw.automationId)
		}
		if on {
			v.lo = 0xffff // VARIANT_TRUE
		}
	case "SetFocus":
		f.focus++
	case "get_CurrentIsPassword":
		if a := f.actOf(o); a != nil && a.currentPassword != nil {
			return number(yes(*a.currentPassword))
		}
		return number(yes(o.raw.Password))
	case "GetCurrentPatternAs":
		if len(args) != 3 {
			f.t.Fatal("GetCurrentPatternAs arguments")
		}
		want := map[uintptr]pcGUID{
			uiaPatternValue:          uiaIidValuePattern,
			uiaPatternInvoke:         uiaIidInvokePattern,
			uiaPatternExpandCollapse: uiaIidExpandCollapsePattern,
			uiaPatternSelection:      uiaIidSelectionPattern,
			uiaPatternSelectionItem:  uiaIidSelectionItemPattern,
			uiaPatternToggle:         uiaIidTogglePattern,
			uiaPatternScrollItem:     uiaIidScrollItemPattern,
			uiaPatternItemContainer:  uiaIidItemContainerPattern,
		}
		if g, ok := want[args[0].n]; !ok || *(*pcGUID)(args[1].p) != g {
			f.t.Errorf("pattern %d asked with an odd interface", args[0].n)
		}
		a := f.actOf(o)
		if a == nil {
			return 0 // no pattern: out stays nil
		}
		if a.patternErr != 0 {
			return a.patternErr
		}
		kind := ""
		switch args[0].n {
		case uiaPatternValue:
			if a.valuePattern {
				kind = "value"
			}
		case uiaPatternInvoke:
			if a.invokable {
				kind = "invoke"
			}
		case uiaPatternExpandCollapse:
			if a.expandable {
				kind = "expand"
			}
		case uiaPatternSelection:
			if a.selectableList {
				kind = "selection"
			}
		case uiaPatternSelectionItem:
			if a.selectionItem {
				kind = "selection item"
			}
		case uiaPatternToggle:
			if a.toggle {
				kind = "toggle"
			}
		case uiaPatternScrollItem:
			if a.scrollItem {
				kind = "scroll item"
			}
		case uiaPatternItemContainer:
			if a.itemContainer {
				kind = "item container"
			}
		}
		if kind == "" {
			return 0
		}
		return out(2, &fakeObject{kind: "pattern", pattern: kind, act: a})
	case "SetValue":
		f.sets++
		v := bstrText((*uint16)(args[0].p), uiaMostValue)
		if o.act.setTransform != nil {
			v = o.act.setTransform(v)
		}
		o.act.value = v
	case "get_CurrentValue":
		p := f.allocText(o.act.value)
		*(**uint16)(args[0].p) = p
	case "get_CurrentIsReadOnly":
		return number(yes(o.act.readOnly))
	case "Expand":
		o.act.expandState = uiaExpandExpanded
	case "Collapse":
		o.act.expandState = uiaExpandCollapsed
	case "get_CurrentExpandCollapseState":
		return number(o.act.expandState)
	case "Select":
		o.act.selected = true
		if o.act.owner != nil && o.act.owner.valuePattern {
			o.act.owner.value = o.act.name
		}
	case "Invoke":
		o.act.invoked = true
		o.act.selected = true
		if o.act.owner != nil && o.act.owner.valuePattern {
			o.act.owner.value = o.act.name
		}
	case "get_CurrentIsSelected":
		return number(yes(o.act.selected))
	case "Toggle":
		o.act.toggleCalls++
		if !o.act.stuck {
			if o.act.threeState {
				o.act.toggleState = (o.act.toggleState + 1) % 3
			} else if o.act.toggleState == uiaToggleOn {
				o.act.toggleState = uiaToggleOff
			} else {
				o.act.toggleState = uiaToggleOn
			}
		}
	case "get_CurrentToggleState":
		return number(o.act.toggleState)
	case "ScrollIntoView":
		o.act.scrolled = true
	case "GetCurrentSelection":
		var sel []RawControl
		for _, ch := range o.act.children {
			if a := f.acts[ch.Name]; a != nil && a.selected {
				sel = append(sel, ch)
			}
		}
		return out(0, &fakeObject{kind: "array", items: sel})
	case "FindItemByProperty":
		if args[1].n != uiaPropName {
			f.t.Error("container looked up by another property")
		}
		v := (*pcVariant)(args[2].p)
		if v.vt != variantBSTR {
			f.t.Error("container value is not a string")
			return 0
		}
		p := *(**uint16)(unsafe.Pointer(&v.lo))
		want := bstrText(p, uiaMostValue)
		for _, name := range o.act.virtual {
			if name == want {
				raw := RawControl{Type: uiaListItem, Name: name, Enabled: true}
				a := f.acts[name]
				return out(3, &fakeObject{kind: "element", raw: raw, act: a})
			}
		}
	case "get_CurrentName":
		p := f.allocText(o.raw.Name)
		*(**uint16)(args[0].p) = p
	default:
		f.t.Fatalf("%s.%s is not expected", o.kind, name)
	}
	return 0
}

// run reads windows the way pcControls does and checks that all is given back.
func (f *fakeUIA) run(version int, until time.Time, windows ...uintptr) ([]RawControl, bool, error) {
	f.t.Helper()
	uia := f.make(&fakeObject{kind: "uia", version: version})
	r := &uiaReader{sys: f, until: until}
	items, cut, err := r.read(uia, version == 2, windows)
	r.release(uia)
	for _, o := range f.objects {
		if o.refs != 0 {
			f.t.Errorf("call %d fails: %s has %d references left", f.failAt, o.kind, o.refs)
		}
	}
	for _, n := range f.texts {
		if n != 0 {
			f.t.Errorf("call %d fails: a text was not freed", f.failAt)
		}
	}
	if f.variants != 0 {
		f.t.Errorf("call %d fails: %d values not cleared", f.failAt, f.variants)
	}
	return items, cut, err
}

var fakeControls = []RawControl{
	{Type: uiaButton, Name: "Save é", Left: -5, Top: 1, Right: 20, Bottom: 30, Enabled: true},
	{Type: uiaCheckBox, Name: "Dark", Left: 1, Top: 40, Right: 20, Bottom: 50, Toggle: true, ToggleOn: true},
	{Type: uiaTabItem, Left: 1, Top: 60, Right: 20, Bottom: 70, Selection: true, Selected: true, Offscreen: true},
}

func later() time.Time { return time.Now().Add(time.Minute) }

func TestUIAReadsAndGivesEverythingBack(t *testing.T) {
	f := newFakeUIA(t, fakeControls...)
	items, cut, err := f.run(2, later(), 1)
	if err != nil || cut || len(items) != 3 {
		t.Fatal(items, cut, err)
	}
	for i, want := range fakeControls {
		if items[i] != want {
			t.Errorf("control %d:\n got %+v\nwant %+v", i, items[i], want)
		}
	}
	if len(f.timeouts) != 2 || f.timeouts[0] != uiaConnectionMs || f.timeouts[1] != uiaTransactionMs {
		t.Error("time limits:", f.timeouts)
	}
	// Windows 7's object has no time limits: asking for them would crash.
	old := newFakeUIA(t, fakeControls...)
	if items, _, err := old.run(1, later(), 1); err != nil || len(items) != 3 || old.timeouts != nil {
		t.Error(len(items), err, old.timeouts)
	}
}

// Whatever step fails, or says yes and hands over nothing, nothing stays behind.
func TestUIAEveryStepMayFail(t *testing.T) {
	whole := newFakeUIA(t, fakeControls...)
	whole.run(2, later(), 1)
	if whole.calls < 60 {
		t.Fatal("only", whole.calls, "steps")
	}
	failures := 0
	for n := 1; n <= whole.calls; n++ {
		for _, empty := range []bool{false, true} {
			f := newFakeUIA(t, fakeControls...)
			f.failAt, f.empty = n, empty
			items, _, err := f.run(2, later(), 1)
			if err != nil {
				failures++
				if len(items) != 0 || !strings.Contains(err.Error(), "0x") {
					t.Errorf("step %d: %d controls and %v", n, len(items), err)
				}
			}
		}
	}
	t.Log(whole.calls, "steps,", failures, "of", 2*whole.calls, "failures ended the read")
}

func TestUIANoControlsIsNoError(t *testing.T) {
	for _, null := range []bool{true, false} { // Windows may hand over nothing or an empty list
		f := newFakeUIA(t)
		f.noneNull = null
		if items, cut, err := f.run(2, later(), 1); err != nil || cut || len(items) != 0 {
			t.Error(null, items, cut, err)
		}
	}
}

func TestUIALimits(t *testing.T) {
	many := make([]RawControl, 20000)
	for i := range many {
		many[i] = RawControl{Type: uiaListItem, Name: strings.Repeat("long ", 2000), Left: 1, Top: 1, Right: 2, Bottom: 2}
	}
	f := newFakeUIA(t, many...)
	items, cut, err := f.run(2, later(), 1)
	if err != nil || !cut || len(items) != uiaMostControls {
		t.Fatal(len(items), cut, err)
	}
	if n := len(items[0].Name); n != uiaMostName {
		t.Error("a name of", n, "letters was copied")
	}
	// Out of time: what was read so far is the answer.
	f = newFakeUIA(t, many...)
	if items, cut, err := f.run(2, time.Now().Add(-time.Second), 1, 1); err != nil || !cut || len(items) == 0 || len(items) >= 100 {
		t.Error("out of time:", len(items), cut, err)
	}
	f = newFakeUIA(t, fakeControls...)
	if items, cut, err := f.run(2, later(), 1, 1, 1, 1, 1, 1, 1, 1, 1, 1); err != nil || !cut || len(items) != 3*uiaMostWindows {
		t.Error("ten windows:", len(items), cut, err)
	}
	// A menu that closed meanwhile does not cost the window its controls.
	f = newFakeUIA(t, fakeControls...)
	if items, cut, err := f.run(2, later(), 1, 77); err != nil || !cut || len(items) != 3 {
		t.Error("closed menu:", len(items), cut, err)
	}
}

func TestUIASlowProgram(t *testing.T) {
	f := newFakeUIA(t, fakeControls...)
	f.find = uiaTimeout
	if _, _, err := f.run(2, later(), 1); !errors.Is(err, errPCSlow) {
		t.Error("a program that does not answer:", err)
	}
	f = newFakeUIA(t, fakeControls...)
	f.find = 0x80070005
	if _, _, err := f.run(2, later(), 1); err == nil || errors.Is(err, errPCSlow) || err.Error() != "find controls: error 0x80070005" {
		t.Error("access denied:", err)
	}
}

// Edit fields and combo boxes take a label first. Without one, their own Name
// is only kept when the value could be read and is clearly not in that Name.
func TestUIAEditAndComboOnlyTakeALabel(t *testing.T) {
	f := newFakeUIA(t,
		RawControl{Type: uiaEdit, Name: "typed secret", label: "Email",
			valuePattern: true, value: "typed secret", valueOK: true, Left: 1, Top: 1, Right: 20, Bottom: 20},
		RawControl{Type: uiaEdit, Name: "Email",
			valuePattern: true, value: "typed secret", valueOK: true, Left: 1, Top: 30, Right: 20, Bottom: 40},
		RawControl{Type: uiaEdit, Name: "typed secret",
			valuePattern: true, value: "typed secret", valueOK: true, Left: 1, Top: 50, Right: 20, Bottom: 60},
		RawControl{Type: uiaEdit, Name: "User name field",
			valuePattern: true, value: "User name", valueOK: true, Left: 1, Top: 70, Right: 20, Bottom: 80},
		RawControl{Type: uiaEdit, Name: "name",
			valuePattern: true, value: "E-mail name", valueOK: true, Left: 1, Top: 90, Right: 20, Bottom: 100},
		RawControl{Type: uiaEdit, Name: "No value read",
			valuePattern: true, value: "secret", valueOK: false, Left: 1, Top: 110, Right: 20, Bottom: 120},
		RawControl{Type: uiaEdit, Name: "No pattern",
			valuePattern: false, value: "secret", valueOK: true, Left: 1, Top: 130, Right: 20, Bottom: 140},
		RawControl{Type: uiaEdit, Name: "File name:",
			valuePattern: true, value: "", valueOK: true, Left: 1, Top: 150, Right: 20, Bottom: 160},
		RawControl{Type: uiaEdit, Name: "Save",
			valuePattern: true, value: "a", valueOK: true, Left: 1, Top: 170, Right: 20, Bottom: 180},
		RawControl{Type: uiaComboBox, Name: "Country",
			valuePattern: true, value: "en-US", valueOK: true, Left: 1, Top: 190, Right: 20, Bottom: 200},
		RawControl{Type: uiaEdit, Name: "pass", Password: true,
			valuePattern: true, value: "hunter2", valueOK: true, Left: 1, Top: 210, Right: 20, Bottom: 220},
		RawControl{Type: uiaButton, Name: "Save", Left: 1, Top: 230, Right: 20, Bottom: 240},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 12 {
		t.Fatalf("%d controls %v", len(items), err)
	}
	if items[0].Name != "Email" || !items[0].FromLabel || items[0].OwnName {
		t.Errorf("labeled edit: %+v", items[0])
	}
	if items[1].Name != "Email" || items[1].FromLabel || !items[1].OwnName {
		t.Errorf("safe own name: %+v", items[1])
	}
	if items[7].Name != "File name:" || !items[7].OwnName {
		t.Errorf("empty value should allow the name: %+v", items[7])
	}
	if items[8].Name != "Save" || !items[8].OwnName {
		t.Errorf("one-letter value should allow the name: %+v", items[8])
	}
	if items[9].Name != "Country" || !items[9].OwnName {
		t.Errorf("combo own name: %+v", items[9])
	}
	for _, i := range []int{2, 3, 4, 5, 6, 10} {
		if items[i].Name != "" || items[i].FromLabel || items[i].OwnName {
			t.Errorf("field %d gave a name: %+v", i, items[i])
		}
	}
	if items[11].Name != "Save" || items[11].FromLabel || items[11].OwnName {
		t.Errorf("button: %+v", items[11])
	}
	// The label, the safe own names, and the button; never the unreadable or
	// password fields, and never the value itself.
	if f.names != 9 {
		t.Errorf("%d names fetched, want 9", f.names)
	}
	if f.values != 9 {
		t.Errorf("%d values fetched, want 9", f.values)
	}
}

func TestUIAFieldLabelsAreCheckedAgainstTheValue(t *testing.T) {
	f := newFakeUIA(t,
		RawControl{Type: uiaEdit, Name: "Digit 7", label: "Digit 7",
			valuePattern: true, value: "7", valueOK: true, Left: 1, Top: 1, Right: 20, Bottom: 20},
		RawControl{Type: uiaEdit, Name: "Save", label: "Save",
			valuePattern: true, value: "a", valueOK: true, Left: 1, Top: 30, Right: 20, Bottom: 40},
		RawControl{Type: uiaEdit, Name: "secret", label: "entered secret",
			valuePattern: true, value: "secret", valueOK: true, Left: 1, Top: 50, Right: 20, Bottom: 60},
		RawControl{Type: uiaComboBox, Name: "Item 12", label: "Item 12",
			valuePattern: true, value: "12", valueOK: true, Left: 1, Top: 70, Right: 20, Bottom: 80},
		RawControl{Type: uiaEdit, Name: "field", label: "7",
			valuePattern: true, value: "7", valueOK: true, Left: 1, Top: 90, Right: 20, Bottom: 100},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 5 {
		t.Fatalf("%d controls %v", len(items), err)
	}
	for _, i := range []int{0, 2, 3} {
		if items[i].Name != "" || items[i].FromLabel || items[i].OwnName {
			t.Errorf("field %d gave a name: %+v", i, items[i])
		}
	}
	if items[1].Name != "Save" || !items[1].FromLabel {
		t.Errorf("one-letter value in a longer word should stay: %+v", items[1])
	}
	if items[4].Name != "field" || items[4].FromLabel || !items[4].OwnName {
		t.Errorf("safe own name after a bad label: %+v", items[4])
	}
}

// The name of a password field is not even fetched: some programs give what
// was typed as the name.
func TestUIANeverAsksForAPassword(t *testing.T) {
	f := newFakeUIA(t,
		RawControl{Type: uiaEdit, Name: "hunter2", Password: true, Left: 1, Top: 1, Right: 20, Bottom: 20},
		RawControl{Type: uiaComboBox, Name: "hunter2", Password: true, valuePattern: true, value: "hunter2", valueOK: true,
			Left: 1, Top: 30, Right: 20, Bottom: 40},
		RawControl{Type: uiaButton, Name: "Sign in", Left: 1, Top: 50, Right: 20, Bottom: 60},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 3 || f.names != 1 || f.values != 0 || items[0].Name != "" || !items[0].Password ||
		items[1].Name != "" || !items[1].Password || items[2].Name != "Sign in" {
		t.Fatalf("%d names and %d values fetched, %+v %v", f.names, f.values, items, err)
	}
	// Nothing that asks for a value, a text or a clickable point is ever used.
	for _, name := range f.asked {
		if strings.Contains(name, "Pattern") || strings.Contains(name, "Current") || name == "SetFocus" {
			t.Error("asked for", name)
		}
	}
}

func TestUIANameFallbacksInOrder(t *testing.T) {
	f := newFakeUIA(t,
		RawControl{Type: uiaButton, Name: "Save", helpText: "Help", fullDescription: "Desc",
			legacyName: "Legacy", legacyDescription: "Legacy desc", legacyHelp: "Legacy help",
			label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, helpText: "Help", fullDescription: "Desc",
			legacyName: "Legacy", legacyDescription: "Legacy desc", legacyHelp: "Legacy help",
			label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, Name: "   ", fullDescription: "Desc",
			legacyName: "Legacy", label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, Name: "...", legacyName: "Legacy",
			legacyDescription: "Legacy desc", legacyHelp: "Legacy help", label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, legacyDescription: "Legacy desc",
			legacyHelp: "Legacy help", label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, legacyHelp: "Legacy help", label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, automationId: "btn_1234"},
		RawControl{Type: uiaButton, helpText: "   ", fullDescription: "...", legacyName: " ", legacyDescription: "!!!"},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 10 {
		t.Fatalf("%d controls %v", len(items), err)
	}
	want := []string{"Save", "Help", "Desc", "Legacy", "Legacy desc", "Legacy help", "Label", "maybe: mute mic", "", ""}
	for i, w := range want {
		if items[i].Name != w {
			t.Errorf("control %d: name %q, want %q", i, items[i].Name, w)
		}
	}
	seen := map[uintptr]bool{}
	for _, p := range f.addedProps {
		seen[p] = true
	}
	for _, p := range []uintptr{uiaPropHelpText, uiaPropFullDescription, uiaPropLegacyName,
		uiaPropLegacyDescription, uiaPropLegacyHelp, uiaPropAutomationId, uiaPropLabeledBy} {
		if !seen[p] {
			t.Errorf("property %d was not added to the cache request", p)
		}
	}
	if seen[30093] { // UIA_LegacyIAccessibleValuePropertyId
		t.Error("LegacyIAccessible Value was added to the cache request")
	}
	for _, p := range append(append([]uintptr{}, f.addedProps...), f.askedProps...) {
		if p == 30093 {
			t.Error("LegacyIAccessible Value was asked for")
		}
	}
}

func TestUIAUnsupportedPropertiesAreSkipped(t *testing.T) {
	f := newFakeUIA(t,
		RawControl{Type: uiaButton, helpText: "Help", fullDescription: "Desc"},
		RawControl{Type: uiaButton, fullDescription: "Desc", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, legacyName: "Legacy", legacyDescription: "Legacy desc"},
	)
	f.unsupported = map[uintptr]uint32{uiaPropFullDescription: uiaNotSupported, uiaPropLegacyName: uiaENotImpl}
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 3 {
		t.Fatalf("%d controls %v", len(items), err)
	}
	if items[0].Name != "Help" || items[1].Name != "maybe: mute mic" || items[2].Name != "Legacy desc" {
		t.Errorf("names: %q %q %q", items[0].Name, items[1].Name, items[2].Name)
	}
	// Every new property may be refused without ending the read.
	f = newFakeUIA(t, RawControl{Type: uiaButton, Name: "Save"})
	f.unsupported = map[uintptr]uint32{
		uiaPropHelpText: uiaNotSupported, uiaPropFullDescription: uiaNotSupported,
		uiaPropLegacyName: uiaNotSupported, uiaPropLegacyDescription: uiaNotSupported,
		uiaPropLegacyHelp: uiaNotSupported, uiaPropAutomationId: uiaNotSupported,
	}
	if items, _, err := f.run(2, later(), 1); err != nil || len(items) != 1 || items[0].Name != "Save" {
		t.Errorf("all optional refused: %+v %v", items, err)
	}
	// An old property is still required.
	f = newFakeUIA(t, RawControl{Type: uiaButton, Name: "Save"})
	f.unsupported = map[uintptr]uint32{uiaPropName: uiaNotSupported}
	if _, _, err := f.run(2, later(), 1); err == nil || !strings.Contains(err.Error(), "cache property") {
		t.Errorf("required property refused: %v", err)
	}
}

func TestUIAPasswordGetsNoFallbackName(t *testing.T) {
	f := newFakeUIA(t,
		RawControl{Type: uiaEdit, Password: true, helpText: "Hint", fullDescription: "Description",
			legacyName: "Name", legacyDescription: "Legacy desc", legacyHelp: "Legacy help",
			label: "Label", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, Password: true, helpText: "Hint", fullDescription: "Description",
			legacyName: "Name", automationId: "btnMuteMic"},
		RawControl{Type: uiaButton, Name: "Sign in"},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 3 || items[0].Name != "" || items[1].Name != "" || items[2].Name != "Sign in" {
		t.Fatalf("%+v %v", items, err)
	}
	for _, p := range f.askedProps {
		switch p {
		case uiaPropHelpText, uiaPropFullDescription, uiaPropLegacyName,
			uiaPropLegacyDescription, uiaPropLegacyHelp, uiaPropAutomationId:
			t.Errorf("password control asked for property %d", p)
		}
	}
}

func TestUIAFieldFallbacksKeepTheValueSafe(t *testing.T) {
	f := newFakeUIA(t,
		// A safe help text names the field.
		RawControl{Type: uiaEdit, valuePattern: true, value: "typed secret", valueOK: true,
			helpText: "Type your name", fullDescription: "Description"},
		// Help, legacy name and description all carry the typed value: refused.
		RawControl{Type: uiaEdit, valuePattern: true, value: "hunter2", valueOK: true,
			helpText: "hunter2", fullDescription: "hunter2 again", legacyName: "hunter2", legacyDescription: "hunter2"},
		// A legacy name carrying the value is skipped; a safe description is used.
		RawControl{Type: uiaEdit, valuePattern: true, value: "typed secret", valueOK: true,
			legacyName: "typed secret", legacyDescription: "Description"},
		// Password fields still get nothing.
		RawControl{Type: uiaEdit, Password: true, valuePattern: true, value: "hunter2", valueOK: true,
			helpText: "Hint"},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 4 {
		t.Fatalf("%d controls %v", len(items), err)
	}
	if items[0].Name != "Type your name" || !items[0].OwnName || items[0].FromLabel {
		t.Errorf("safe help text: %+v", items[0])
	}
	if items[1].Name != "" || items[2].Name != "Description" || !items[2].OwnName || items[3].Name != "" {
		t.Errorf("value privacy: %+v %+v %+v", items[1], items[2], items[3])
	}
	for _, it := range items {
		if strings.Contains(it.Name, "hunter2") || strings.Contains(it.Name, "typed secret") {
			t.Errorf("typed value leaked: %+v", it)
		}
	}
}

func TestUIAFieldChecksFallbackBeforeCleaning(t *testing.T) {
	f := newFakeUIA(t,
		RawControl{Type: uiaEdit, valuePattern: true, valueOK: true, value: "Sydney",
			helpText: "City\r\nSydney", fullDescription: "Delivery city"},
		RawControl{Type: uiaComboBox, Left: 10, Right: 20, valuePattern: true, valueOK: true, value: "JohnSmith",
			automationId: "JohnSmith"},
		RawControl{Type: uiaEdit, valuePattern: true, valueOK: true, value: "Mary Jones",
			automationId: "MaryJones"},
		RawControl{Type: uiaEdit, valuePattern: true, valueOK: false, value: "Sydney",
			legacyDescription: "City: Sydney"},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 4 {
		t.Fatalf("%d controls %v", len(items), err)
	}
	if items[0].Name != "Delivery city" || items[1].Name != "" || items[2].Name != "" || items[3].Name != "" {
		t.Fatalf("field fallback included typed text: %+v", items)
	}
}

func TestUIAAutomationIdNames(t *testing.T) {
	good := map[string]string{
		"btnMuteMic":     "mute mic",
		"button_save":    "save",
		"imgCloseWindow": "close window",
		"iconSettings":   "settings",
		"idSubmitForm":   "submit form",
		"muteMic":        "mute mic",
		"mute-mic":       "mute mic",
		"HTTPServer":     "http server",
		"MuteMicButton":  "mute mic button",
	}
	for id, want := range good {
		if got, ok := uiaAutomationName(id); !ok || got != want {
			t.Errorf("%q: got %q %v, want %q", id, got, ok, want)
		}
	}
	bad := []string{
		"", "btn", "icon", "ab", "a1b2", "btn_1", "x_y", "btn1234", "123456", "user12345",
		"3f2504e0-4f89-11d3-9a0c-0305e82c3301", "{3f2504e0-4f89-11d3-9a0c-0305e82c3301}",
		"9f86d081884c7d659a2feaa0c55ad015", "a1b2c3d4", "btn_deadbeef",
	}
	for _, id := range bad {
		if got, ok := uiaAutomationName(id); ok {
			t.Errorf("%q: got %q, want refused", id, got)
		}
	}
}

func TestUIANameLimitsAndCleaning(t *testing.T) {
	long := strings.Repeat("é", 500)
	f := newFakeUIA(t,
		RawControl{Type: uiaButton, helpText: long},
		RawControl{Type: uiaButton, helpText: "\n\t\x01Help\r\n"},
		RawControl{Type: uiaButton, automationId: strings.Repeat("MuteMic", 100)},
		RawControl{Type: uiaButton, Name: "  Save  "},
	)
	items, _, err := f.run(2, later(), 1)
	if err != nil || len(items) != 4 {
		t.Fatalf("%d controls %v", len(items), err)
	}
	if items[0].Name != strings.Repeat("é", uiaMostName) {
		t.Errorf("long fallback name has %d letters", len([]rune(items[0].Name)))
	}
	if n := len([]rune(pcControlNameFor(items[0], "button"))); n != pcControlNameMax {
		t.Errorf("shown fallback name has %d letters, want %d", n, pcControlNameMax)
	}
	if items[1].Name != "Help" {
		t.Errorf("cleaned help text: %q", items[1].Name)
	}
	if n := len([]rune(items[2].Name)) - len(uiaMaybe); n != uiaMostName {
		t.Errorf("automation name has %d letters, want %d", n, uiaMostName)
	}
	if items[3].Name != "  Save  " {
		t.Errorf("real name changed: %q", items[3].Name)
	}
}
