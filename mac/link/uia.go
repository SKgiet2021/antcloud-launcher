package main

import (
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode"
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

// errPCFieldGone: the control vanished while it was being used.
var errPCFieldGone = errors.New("the control is gone")

const (
	uiaElementNotAvailable = 0x80040201
	uiaNotSupported        = 0x80040204
	uiaENoInterface        = 0x80004002
	uiaENotImpl            = 0x80004001
)

// uiaError says which step failed and Windows' own number for it, and nothing
// about the window.
type uiaError struct {
	stage string
	code  uint32
}

func (e *uiaError) Error() string { return fmt.Sprintf("%s: error 0x%08X", e.stage, e.code) }

func (e *uiaError) Is(target error) bool {
	if target == errPCSlow {
		return e.code == uiaTimeout || e.code == rpcTimeout
	}
	if target == errPCFieldGone {
		return e.code == uiaElementNotAvailable
	}
	return false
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
	uiaPropHelpText, uiaPropFullDescription,
	uiaPropLegacyName, uiaPropLegacyDescription, uiaPropLegacyHelp,
	uiaPropAutomationId,
}

// uiaOptionalProp says that an older Windows may not know this cached
// property; only the newer fallback properties are skipped when refused.
// UIA_LegacyIAccessibleValuePropertyId (30093) is never asked for.
func uiaOptionalProp(prop uintptr) bool {
	switch prop {
	case uiaPropHelpText, uiaPropFullDescription,
		uiaPropLegacyName, uiaPropLegacyDescription, uiaPropLegacyHelp,
		uiaPropAutomationId:
		return true
	}
	return false
}

type uiaReader struct {
	sys                uiaSystem
	until              time.Time                  // no new question to the program after this
	step               func(stage, detail string) // the check prints it; may be nil
	limit              int                        // most controls looked at
	wanted             []int32                    // control kinds to ask for; nil is uiaKinds
	connMs, transMs    int                        // time limits in ms; zero is the default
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
		conn, trans := uiaConnectionMs, uiaTransactionMs
		if r.connMs > 0 {
			conn = r.connMs
		}
		if r.transMs > 0 {
			trans = r.transMs
		}
		a := r.sys.call(uia, uia2PutConnectionTimeout, num(uintptr(conn)))
		b := r.sys.call(uia, uia2PutTransactionTimeout, num(uintptr(trans)))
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
			if uiaOptionalProp(prop) {
				continue
			}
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
	var first error // a menu still counts when the window behind it does not answer
	for i, hwnd := range windows {
		if i > 0 && time.Now().After(r.until) {
			pcPairFieldNames(all)
			return all, true, nil
		}
		items, more, err := r.window(uia, hwnd, uiaMostControls-len(all))
		if err != nil && first == nil {
			first = err
		}
		all, cut = append(all, items...), cut || more || err != nil
	}
	if len(all) == 0 && first != nil {
		return nil, false, first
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
			raw.Name, raw.FromLabel, raw.OwnName = r.fieldName(el)
		} else {
			var name *uint16
			if hr := r.sys.call(el, elemGetCachedName, ptr(unsafe.Pointer(&name))); failed(hr) {
				return raw, &uiaError{"control name", hr}
			}
			if name != nil {
				raw.Name = shortText(name)
				r.sys.freeText(name)
			}
			if !uiaNameUsable(raw.Name) {
				if fallback := r.otherName(el); fallback != "" {
					raw.Name = fallback
				}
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

// fieldName picks the name of an edit or combo box. A label first, then the
// field's own Name; either is only kept when the value could be read and the
// value is not in it as a whole word or number. When both fail, the same
// fallback properties as other controls are tried under the same value rule.
// The value stays here.
func (r *uiaReader) fieldName(el unsafe.Pointer) (name string, fromLabel, own bool) {
	value, valueKnown := r.fieldValue(el)
	label, hasLabel := r.label(el)
	if hasLabel && (!valueKnown || pcFieldNameAllowed(label, value)) {
		name, fromLabel = label, true
	} else if valueKnown {
		if n, ok := r.ownFieldName(el, value); ok {
			name, own = n, true
		}
	}
	if uiaNameUsable(name) {
		return name, fromLabel, own
	}
	if fb, ok := r.fieldFallback(el, value, valueKnown); ok {
		return fb, false, true
	}
	return name, fromLabel, own
}

// fieldFallback finds a fallback name for an edit or combo box. Help texts
// and descriptions are labels; a legacy name is only used when the typed
// value was read and is not in it. The value stays here.
func (r *uiaReader) fieldFallback(el unsafe.Pointer, value string, valueKnown bool) (string, bool) {
	if !valueKnown && r.property(el, uiaPropIsValueAvailable) != 0 {
		return "", false // the field has a value but we could not check it
	}
	safe := func(s string) bool {
		return uiaNameUsable(s) && (!valueKnown || pcFieldNameAllowed(s, value))
	}
	for _, id := range []uintptr{uiaPropHelpText, uiaPropFullDescription, uiaPropLegacyName,
		uiaPropLegacyDescription, uiaPropLegacyHelp, uiaPropAutomationId} {
		if id == uiaPropLegacyName && !valueKnown {
			continue
		}
		// Removing a line break can join the value to the word before it.
		raw, ok := r.cachedTextMax(el, id, uiaMostName)
		if !ok || !safe(raw) {
			continue
		}
		s := uiaCleanName(raw)
		if id == uiaPropAutomationId {
			s = uiaAutomationHint(s)
		}
		if safe(s) {
			return s, true
		}
	}
	return "", false
}

// otherName takes the first usable fallback for a control with no real Name:
// HelpText, FullDescription, the legacy accessibility strings, an already
// cached LabeledBy name, and AutomationId. A child's name is not tried: no
// text or image child is read today, and nothing extra may be asked for.
func (r *uiaReader) otherName(el unsafe.Pointer) string {
	for _, id := range []uintptr{uiaPropHelpText, uiaPropFullDescription,
		uiaPropLegacyName, uiaPropLegacyDescription, uiaPropLegacyHelp} {
		if s := r.cachedName(el, id); uiaNameUsable(s) {
			return s
		}
	}
	if label, ok := r.label(el); ok {
		if label = uiaCleanName(label); uiaNameUsable(label) {
			return label
		}
	}
	return uiaAutomationHint(r.cachedName(el, uiaPropAutomationId))
}

// uiaMaybe marks a name made from a program's inner id: a hint for the Mac,
// never proof that a thing is something else than what is pointed at.
const uiaMaybe = "maybe: "

func uiaAutomationHint(id string) string {
	if id == "" {
		return ""
	}
	if name, ok := uiaAutomationName(id); ok {
		return uiaMaybe + name
	}
	return ""
}

// fieldValue reads the field's value when the program has one and it can be
// read. The value stays here and is never kept anywhere.
func (r *uiaReader) fieldValue(el unsafe.Pointer) (string, bool) {
	if r.property(el, uiaPropIsValueAvailable) == 0 {
		return "", false
	}
	return r.cachedText(el, uiaPropValueValue)
}

// ownFieldName is the field's own Name, checked against the value.
func (r *uiaReader) ownFieldName(el unsafe.Pointer, value string) (string, bool) {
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
	return r.cachedTextMax(el, id, uiaMostValue)
}

func (r *uiaReader) cachedTextMax(el unsafe.Pointer, id uintptr, max int) (string, bool) {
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
	return bstrText(p, max), true
}

// cachedName reads a remembered string as a fallback name, with the same
// length limit and cleaning as a name that is shown.
func (r *uiaReader) cachedName(el unsafe.Pointer, id uintptr) string {
	s, ok := r.cachedTextMax(el, id, uiaMostName)
	if !ok {
		return ""
	}
	return uiaCleanName(s)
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

// uiaNameUsable says a string has a letter or a digit, so it is not only
// spaces or symbols.
func uiaNameUsable(s string) bool {
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return true
		}
	}
	return false
}

// uiaCleanName cleans a fallback name the same way other names are cleaned
// when shown: control characters and line breaks go, and no more than
// uiaMostName letters stay.
func uiaCleanName(s string) string {
	return pcCutNameN(s, uiaMostName)
}

var uiaAutomationPrefixes = map[string]bool{
	"btn": true, "button": true, "img": true, "image": true, "icon": true,
	"icn": true, "id": true, "pic": true, "picture": true, "ctl": true, "ctrl": true,
}

// uiaAutomationName turns an AutomationId into readable words, or refuses an
// id that holds a GUID, a long number, a hash, or fewer than 3 letters.
func uiaAutomationName(id string) (string, bool) {
	id = strings.TrimSpace(id)
	if id == "" || uiaLooksLikeHash(id) || uiaHasLongNumber(id) {
		return "", false
	}
	words := uiaSplitWords(id)
	for len(words) > 1 && uiaAutomationPrefixes[strings.ToLower(words[0])] {
		words = words[1:]
	}
	if len(words) == 0 || (len(words) == 1 && uiaAutomationPrefixes[strings.ToLower(words[0])]) {
		return "", false
	}
	letters := 0
	for _, w := range words {
		for _, r := range w {
			if unicode.IsLetter(r) {
				letters++
			}
		}
	}
	if letters < 3 {
		return "", false
	}
	return uiaCleanName(strings.ToLower(strings.Join(words, " "))), true
}

// uiaSplitWords breaks an id at separators, camelCase changes and between
// letters and digits.
func uiaSplitWords(s string) []string {
	runes := []rune(s)
	var words []string
	var cur []rune
	flush := func() {
		if len(cur) > 0 {
			words = append(words, string(cur))
			cur = cur[:0]
		}
	}
	for i, r := range runes {
		if !unicode.IsLetter(r) && !unicode.IsDigit(r) {
			flush()
			continue
		}
		if len(cur) > 0 {
			prev := cur[len(cur)-1]
			split := (unicode.IsLower(prev) || unicode.IsDigit(prev)) && unicode.IsUpper(r)
			if unicode.IsUpper(prev) && unicode.IsUpper(r) && i+1 < len(runes) && unicode.IsLower(runes[i+1]) {
				split = true
			}
			if unicode.IsDigit(prev) != unicode.IsDigit(r) {
				split = true
			}
			if split {
				flush()
			}
		}
		cur = append(cur, r)
	}
	flush()
	return words
}

// uiaLooksLikeHash refuses GUIDs, hashes and other long hex runs.
func uiaLooksLikeHash(s string) bool {
	for i := 0; i+36 <= len(s); i++ {
		if uiaIsGUID(s[i : i+36]) {
			return true
		}
	}
	run := 0
	for i := 0; i < len(s); i++ {
		if uiaIsHex(s[i]) {
			run++
			if run >= 8 {
				return true
			}
		} else {
			run = 0
		}
	}
	return false
}

func uiaIsGUID(s string) bool {
	for i := 0; i < len(s); i++ {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if s[i] != '-' {
				return false
			}
		} else if !uiaIsHex(s[i]) {
			return false
		}
	}
	return true
}

func uiaIsHex(c byte) bool {
	return c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F'
}

// uiaHasLongNumber refuses four or more digits in a row.
func uiaHasLongNumber(s string) bool {
	run := 0
	for _, r := range s {
		if r >= '0' && r <= '9' {
			run++
			if run >= 4 {
				return true
			}
		} else {
			run = 0
		}
	}
	return false
}
