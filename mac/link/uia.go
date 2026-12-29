package main

import (
	"errors"
	"fmt"
	"time"
	"unicode/utf16"
	"unsafe"
)

// How the controls of a window are asked for and everything is given back
// again. Windows itself is behind uiaSystem, so uia_test.go can run all of
// this on any computer.

// The only kinds that are asked for; pcControlKind names them.
var uiaKinds = []int32{uiaButton, uiaCheckBox, uiaComboBox, uiaEdit, uiaHyperlink, uiaListItem,
	uiaMenuItem, uiaRadioButton, uiaSlider, uiaTabItem, uiaTreeItem, uiaSplitButton}

var errPCSlow = errors.New("the program did not answer in time")

// errPCMoved: the controls belong to a window that is no longer in front.
var errPCMoved = errors.New("another window came to the front")

// uiaError says which step failed and Windows' own number for it, and nothing
// about the window.
type uiaError struct {
	stage string
	code  uint32
}

func (e *uiaError) Error() string { return fmt.Sprintf("%s: error 0x%08X", e.stage, e.code) }

func (e *uiaError) Is(target error) bool {
	return target == errPCSlow && (e.code == uiaTimeout || e.code == rpcTimeout)
}

// uiaArg is a number or the address of something of ours.
type uiaArg struct {
	n uintptr
	p unsafe.Pointer
}

func num(n uintptr) uiaArg        { return uiaArg{n: n} }
func ptr(p unsafe.Pointer) uiaArg { return uiaArg{p: p} }

// uiaSystem is Windows, or the stand-in of the tests.
type uiaSystem interface {
	call(object unsafe.Pointer, slot int, args ...uiaArg) (hresult uint32)
	allocText(string) *uint16
	freeText(*uint16)
	clear(*pcVariant)
}

// uiaReadProps are the properties copied into the cache on every read.
var uiaReadProps = []uintptr{
	uiaPropName, uiaPropLabeledBy, uiaPropControlType, uiaPropBoundingRectangle,
	uiaPropIsEnabled, uiaPropIsOffscreen, uiaPropIsPassword,
	uiaPropToggleState, uiaPropSelectionSelected, uiaPropIsToggleAvailable, uiaPropIsSelectAvailable,
	uiaPropIsValueAvailable, uiaPropValueValue, uiaPropValueIsReadOnly,
}

type uiaReader struct {
	sys                uiaSystem
	until              time.Time                  // no new question to the program after this
	step               func(stage, detail string) // the check prints it; may be nil
	limit              int                        // most controls looked at
	wanted             []int32                    // control kinds to ask for; nil is uiaKinds
	cache, kinds, view unsafe.Pointer
}

func failed(hr uint32) bool { return int32(hr) < 0 }

func (r *uiaReader) say(stage, format string, a ...any) {
	if r.step != nil {
		r.step(stage, fmt.Sprintf(format, a...))
	}
}

func (r *uiaReader) release(object unsafe.Pointer) {
	if object != nil {
		r.sys.call(object, comRelease)
	}
}

// get asks for one object. A step that says yes but hands over nothing failed too.
func (r *uiaReader) get(stage string, object unsafe.Pointer, slot int, args ...uiaArg) (unsafe.Pointer, error) {
	var out unsafe.Pointer
	hr := r.sys.call(object, slot, append(args, ptr(unsafe.Pointer(&out)))...)
	if failed(hr) || out == nil {
		return nil, &uiaError{stage, hr}
	}
	return out, nil
}

// read lists the controls of these windows. The first one is the window in
// front and must answer; menus and popups after it may be gone already. cut is
// true when not everything was looked at. version2 says that uia knows time limits.
func (r *uiaReader) read(uia unsafe.Pointer, version2 bool, windows []uintptr) (all []RawControl, cut bool, err error) {
	if version2 {
		a := r.sys.call(uia, uia2PutConnectionTimeout, num(uiaConnectionMs))
		b := r.sys.call(uia, uia2PutTransactionTimeout, num(uiaTransactionMs))
		r.say("time limits", "0x%08X, 0x%08X", a, b)
	}
	if r.view, err = r.get("control view", uia, uiaGetControlViewCondition); err != nil {
		return nil, false, err
	}
	defer r.release(r.view)
	if r.cache, err = r.get("cache request", uia, uiaCreateCacheRequest); err != nil {
		return nil, false, err
	}
	defer r.release(r.cache)
	for _, prop := range uiaReadProps {
		if hr := r.sys.call(r.cache, cacheAddProperty, num(prop)); failed(hr) {
			return nil, false, &uiaError{fmt.Sprintf("cache property %d", prop), hr}
		}
	}
	// What is remembered of each control found: itself, not what is inside it.
	if hr := r.sys.call(r.cache, cachePutTreeScope, num(uiaTreeScopeElement)); failed(hr) {
		return nil, false, &uiaError{"cache scope", hr}
	}
	if hr := r.sys.call(r.cache, cachePutTreeFilter, ptr(r.view)); failed(hr) {
		return nil, false, &uiaError{"cache filter", hr}
	}
	// Copies only: a full line back to every control of a big page is slow to
	// make and slow to give back. It works without this too.
	r.sys.call(r.cache, cachePutElementMode, num(uiaElementModeNone))

	r.kinds = r.onlyKinds(uia)
	defer r.release(r.kinds)
	r.say("questions", "ready, only the needed kinds: %v", r.kinds != nil)

	if len(windows) > uiaMostWindows {
		windows, cut = windows[:uiaMostWindows], true
	}
	for i, hwnd := range windows {
		if i > 0 && time.Now().After(r.until) {
			pcPairFieldNames(all)
			return all, true, nil
		}
		items, more, err := r.window(uia, hwnd, uiaMostControls-len(all))
		if err != nil && i == 0 {
			return nil, false, err
		}
		all, cut = append(all, items...), cut || more || err != nil
	}
	pcPairFieldNames(all)
	return all, cut, nil
}

// onlyKinds asks Windows to look for the kinds that can be pressed, so a long
// web page does not send every line of its text. nil when Windows refuses.
func (r *uiaReader) onlyKinds(uia unsafe.Pointer) unsafe.Pointer {
	kinds := r.wanted
	if len(kinds) == 0 {
		kinds = uiaKinds
	}
	list := make([]unsafe.Pointer, 0, len(kinds))
	defer func() {
		for _, c := range list {
			r.release(c)
		}
	}()
	for _, kind := range kinds {
		// 64-bit Windows takes a VARIANT "by value" as the address of a copy.
		v := &pcVariant{vt: variantInt, lo: uint64(uint32(kind))}
		c, err := r.get("kind", uia, uiaCreatePropertyCondition, num(uiaPropControlType), ptr(unsafe.Pointer(v)))
		if err != nil {
			return nil
		}
		list = append(list, c)
	}
	any, err := r.get("kinds", uia, uiaCreateOrFromNativeArray, ptr(unsafe.Pointer(&list[0])), num(uintptr(len(list))))
	if err != nil {
		return nil
	}
	return any
}

func (r *uiaReader) window(uia unsafe.Pointer, hwnd uintptr, limit int) (items []RawControl, cut bool, err error) {
	root, err := r.get("window element", uia, uiaElementFromHandle, num(hwnd))
	if err != nil {
		return nil, false, err
	}
	defer r.release(root)
	r.say("window element", "ok")

	want := r.kinds
	if want == nil {
		want = r.view
	}
	var found unsafe.Pointer
	if hr := r.sys.call(root, elemFindAllBuildCache, num(uiaTreeScopeDescendants),
		ptr(want), ptr(r.cache), ptr(unsafe.Pointer(&found))); failed(hr) {
		return nil, false, &uiaError{"find controls", hr}
	}
	if found == nil { // Windows' way to say that there are none, as in most games
		r.say("find controls", "none")
		return nil, false, nil
	}
	defer r.release(found)
	var n int32
	if hr := r.sys.call(found, arrGetLength, ptr(unsafe.Pointer(&n))); failed(hr) || n < 0 {
		return nil, false, &uiaError{"number of controls", hr}
	}
	r.say("find controls", "%d", n)

	total := int(n)
	if total > limit {
		total, cut = max(limit, 0), true
	}
	items = make([]RawControl, 0, total)
	var first error
	bad := 0
	for i := range total {
		if i%64 == 63 && time.Now().After(r.until) {
			cut = true
			break
		}
		el, err := r.get("control", found, arrGetElement, num(uintptr(i)))
		if err == nil {
			var raw RawControl
			raw, err = r.control(el)
			r.release(el)
			if err == nil {
				items = append(items, raw)
				continue
			}
		}
		// One control that went away must not cost the others.
		if bad++; first == nil {
			first = err
		}
	}
	r.say("read controls", "%d, failed %d", len(items), bad)
	if len(items) == 0 && first != nil {
		return nil, false, first
	}
	return items, cut || bad > 0, nil
}

// control reads what Windows already copied over; it asks the program nothing.
func (r *uiaReader) control(el unsafe.Pointer) (raw RawControl, err error) {
	number := func(stage string, slot int) (int32, error) {
		var v int32
		if hr := r.sys.call(el, slot, ptr(unsafe.Pointer(&v))); failed(hr) {
			return 0, &uiaError{stage, hr}
		}
		return v, nil
	}
	if raw.Type, err = number("control type", elemGetCachedControl); err != nil {
		return raw, err
	}
	password, err := number("control password", elemGetCachedIsPassword)
	if err != nil {
		return raw, err
	}
	raw.Password = password != 0
	// Some programs give what was typed as the name: never even fetch it here.
	if !raw.Password {
		if raw.Type == uiaEdit || raw.Type == uiaComboBox {
			// A separate label wins. The field's own Name is only taken when the
			// value could be read and is clearly not in the Name.
			if name, ok := r.label(el); ok {
				raw.Name, raw.FromLabel = name, true
			} else if name, ok := r.ownFieldName(el); ok {
				raw.Name, raw.OwnName = name, true
			}
		} else {
			var name *uint16
			if hr := r.sys.call(el, elemGetCachedName, ptr(unsafe.Pointer(&name))); failed(hr) {
				return raw, &uiaError{"control name", hr}
			}
			if name != nil {
				raw.Name = shortText(name)
				r.sys.freeText(name)
			}
		}
	}
	var rect pcRect
	if hr := r.sys.call(el, elemGetCachedRect, ptr(unsafe.Pointer(&rect))); failed(hr) {
		return raw, &uiaError{"control place", hr}
	}
	raw.Left, raw.Top = float64(rect.left), float64(rect.top)
	raw.Right, raw.Bottom = float64(rect.right), float64(rect.bottom)
	enabled, err := number("control enabled", elemGetCachedIsEnabled)
	if err != nil {
		return raw, err
	}
	raw.Enabled = enabled != 0
	offscreen, err := number("control on screen", elemGetCachedIsOffscreen)
	if err != nil {
		return raw, err
	}
	raw.Offscreen = offscreen != 0

	// Without the pattern Windows still answers "off" and "not selected".
	if raw.Toggle = r.property(el, uiaPropIsToggleAvailable) != 0; raw.Toggle {
		raw.ToggleOn = r.property(el, uiaPropToggleState) == uiaToggleOn
	}
	if raw.Selection = r.property(el, uiaPropIsSelectAvailable) != 0; raw.Selection {
		raw.Selected = r.property(el, uiaPropSelectionSelected) != 0
	}
	return raw, nil
}

// label returns the name of the element LabeledBy points to, when the program
// supplies one. A missing or failed label is just no name.
func (r *uiaReader) label(el unsafe.Pointer) (string, bool) {
	var label unsafe.Pointer
	if hr := r.sys.call(el, elemGetCachedLabeledBy, ptr(unsafe.Pointer(&label))); failed(hr) || label == nil {
		return "", false
	}
	defer r.release(label)
	var name *uint16
	if hr := r.sys.call(label, elemGetCachedName, ptr(unsafe.Pointer(&name))); failed(hr) || name == nil {
		return "", false
	}
	s := shortText(name)
	r.sys.freeText(name)
	return s, true
}

// ownFieldName is the field's own Name, only when the program has a value
// pattern, its value could be read, and the Name is not the value or part of
// it. The value stays here and is never kept anywhere.
func (r *uiaReader) ownFieldName(el unsafe.Pointer) (string, bool) {
	if r.property(el, uiaPropIsValueAvailable) == 0 {
		return "", false
	}
	value, ok := r.cachedText(el, uiaPropValueValue)
	if !ok {
		return "", false
	}
	var name *uint16
	if hr := r.sys.call(el, elemGetCachedName, ptr(unsafe.Pointer(&name))); failed(hr) || name == nil {
		return "", false
	}
	s := shortText(name)
	r.sys.freeText(name)
	if !pcFieldNameAllowed(s, value) {
		return "", false
	}
	return s, true
}

// cachedText reads a remembered string property. only VT_BSTR counts as read.
func (r *uiaReader) cachedText(el unsafe.Pointer, id uintptr) (string, bool) {
	var v pcVariant
	if hr := r.sys.call(el, elemGetCachedProperty, num(id), ptr(unsafe.Pointer(&v))); failed(hr) {
		return "", false
	}
	defer r.sys.clear(&v)
	if v.vt != variantBSTR {
		return "", false
	}
	p := *(**uint16)(unsafe.Pointer(&v.lo))
	if p == nil {
		return "", true
	}
	return bstrText(p, uiaMostValue), true
}

// property is a remembered yes/no or whole number; 0 when there is none.
func (r *uiaReader) property(el unsafe.Pointer, id uintptr) int32 {
	var v pcVariant
	if hr := r.sys.call(el, elemGetCachedProperty, num(id), ptr(unsafe.Pointer(&v))); failed(hr) {
		return 0
	}
	defer r.sys.clear(&v)
	switch v.vt {
	case variantBool:
		return int32(int16(uint16(v.lo)))
	case variantInt:
		return int32(uint32(v.lo))
	}
	return 0
}

// shortText reads a BSTR, which always ends with a zero, but never a whole book.
func shortText(p *uint16) string {
	return bstrText(p, uiaMostName)
}

func bstrText(p *uint16, max int) string {
	units := make([]uint16, 0, 32)
	for i := range max {
		c := *(*uint16)(unsafe.Add(unsafe.Pointer(p), i*2))
		if c == 0 {
			break
		}
		units = append(units, c)
	}
	return string(utf16.Decode(units))
}
