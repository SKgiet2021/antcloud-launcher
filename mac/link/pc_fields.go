package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
	"unsafe"
)

// Field acts for /pc/do: fill a box, pick from a list and set a tick, and the
// name rules that keep what stands in a field out of every answer.

const (
	pcFieldsMode    = "fill-fields" // hidden mode of this program: JSON on stdin and stdout
	pcMaxFieldText  = 20000
	pcMaxFieldBody  = 256 << 10 // enough for 20000 escaped characters
	pcFieldsTimeout = 4 * time.Second
	pcFieldsRead    = 3500 * time.Millisecond
	pcFieldOptions  = 40
	pcFieldNameMax  = 80

	uiaListControl     = 50008
	uiaDocumentControl = 50030
	uiaDataItem        = 50029 // a cell of a table

	pcDocumentMost = 300 // a document with more text than this is never replaced whole

	pcFieldSayPassword    = "That is a password box. Only the owner types there."
	pcFieldSayFillNo      = "This program does not let me fill that box directly."
	pcFieldSayPickNo      = "This program does not let me choose that option directly."
	pcFieldSayTickNo      = "This program does not let me change that box directly."
	pcFieldSayOff         = "That is turned off."
	pcFieldSayReadOnly    = "That box is read only."
	pcFieldSayDocument    = "That is a whole document. Click where the text goes and type it instead."
	pcFieldSayFillNothing = "There is no box there that I can fill."
	pcFieldSayPickNothing = "There is no list there to choose from."
	pcFieldSayTickNothing = "There is no tick box there."
	pcFieldSayMoved       = "Another window came to the front. Ask again."
	pcFieldSayProtected   = "That window is protected."
)

var uiaFieldKinds = []int32{uiaButton, uiaCheckBox, uiaComboBox, uiaEdit, uiaListControl,
	uiaListItem, uiaRadioButton, uiaDocumentControl, uiaDataItem}

// FieldRequest carries one field act to the worker. Text travels in memory
// and on stdin, never on a command line and never into the log.
type FieldRequest struct {
	Act    string  `json:"act"`
	X      float64 `json:"x"`
	Y      float64 `json:"y"`
	Window string  `json:"window"`
	Text   string  `json:"text"`
	On     bool    `json:"on"`
}

// FieldResult is what one act answers. Match is only set when Done is true.
type FieldResult struct {
	Done        bool     `json:"done"`
	Match       *bool    `json:"match,omitempty"`
	Say         string   `json:"say"`
	Unsupported bool     `json:"unsupported,omitempty"`
	Options     []string `json:"options"`
	Status      int      `json:"status,omitempty"` // HTTP status inside this program only
}

type pcFieldsResult struct {
	Res    FieldResult `json:"res"`
	Slow   bool        `json:"slow,omitempty"`
	Failed bool        `json:"failed,omitempty"`
}

func fieldDone(match bool, say string) FieldResult {
	m := match
	return FieldResult{Done: true, Match: &m, Say: say}
}

func fieldRefuse(code int, say string) FieldResult {
	return FieldResult{Done: false, Status: code, Say: say}
}

func fieldUnsupported(say string) FieldResult {
	return FieldResult{Done: false, Status: http.StatusConflict, Say: say, Unsupported: true}
}

// pcFieldNameAllowed is the rule for a field's own Name when it has no label.
func pcFieldNameAllowed(name, value string) bool {
	n := strings.ToLower(strings.TrimSpace(name))
	if n == "" {
		return false
	}
	v := strings.ToLower(strings.TrimSpace(value))
	if v == "" {
		return true
	}
	if n == v {
		return false
	}
	if utf8.RuneCountInString(v) >= 2 && strings.Contains(n, v) {
		return false
	}
	return !strings.Contains(v, n)
}

// pcPairFieldNames gives an Edit and the ComboBox that holds it, when they
// share the same place, the same name if one of them has one.
func pcPairFieldNames(items []RawControl) {
	for i := range items {
		if items[i].Type != uiaEdit || items[i].Password {
			continue
		}
		for j := range items {
			if i == j || items[j].Type != uiaComboBox || items[j].Password {
				continue
			}
			if items[i].Left != items[j].Left || items[i].Top != items[j].Top ||
				items[i].Right != items[j].Right || items[i].Bottom != items[j].Bottom {
				continue
			}
			shareFieldName(&items[i], &items[j])
			shareFieldName(&items[j], &items[i])
		}
	}
}

func shareFieldName(to, from *RawControl) {
	if from.Name == "" {
		return
	}
	if to.Name == "" || (from.FromLabel && !to.FromLabel && to.Name != from.Name) {
		to.Name, to.FromLabel, to.OwnName = from.Name, from.FromLabel, from.OwnName
	}
}

// --- Validation and answers in the main process ---

func pcFieldFail(w http.ResponseWriter, code int, say string) {
	pcWrite(w, code, map[string]any{"done": false, "say": say})
}

func pcFieldPlace(w http.ResponseWriter, x, y *float64, window string) bool {
	if x == nil || y == nil {
		pcFieldFail(w, http.StatusBadRequest, "Say where on the screen.")
		return false
	}
	if math.IsNaN(*x) || math.IsNaN(*y) || math.IsInf(*x, 0) || math.IsInf(*y, 0) || *x < 0 || *x > 1 || *y < 0 || *y > 1 {
		pcFieldFail(w, http.StatusBadRequest, "That place is not on the main screen.")
		return false
	}
	if strings.TrimSpace(window) == "" {
		pcFieldFail(w, http.StatusBadRequest, "Say which window.")
		return false
	}
	return true
}

// pcCardNumber is true for 13 to 19 digits, spaces and dashes ignored, that
// pass the Luhn check.
func pcCardNumber(text string) bool {
	var b strings.Builder
	for _, r := range text {
		if unicode.IsSpace(r) || r == '-' {
			continue
		}
		if r < '0' || r > '9' {
			return false
		}
		b.WriteRune(r)
	}
	d := b.String()
	if len(d) < 13 || len(d) > 19 {
		return false
	}
	sum, double := 0, false
	for i := len(d) - 1; i >= 0; i-- {
		n := int(d[i] - '0')
		if double {
			if n *= 2; n > 9 {
				n -= 9
			}
		}
		sum += n
		double = !double
	}
	return sum%10 == 0
}

// pcFieldNormalize compares values after line ends and trailing spaces.
func pcFieldNormalize(s string) string {
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	lines := strings.Split(s, "\n")
	for i := range lines {
		lines[i] = strings.TrimRight(lines[i], " \t")
	}
	return strings.Join(lines, "\n")
}

// pcWindowProgram is the program's own part at the end of a window title.
func pcWindowProgram(s string) string {
	best, sepLen := -1, 0
	for _, sep := range []string{" - ", " — ", " – "} {
		if i := strings.LastIndex(s, sep); i > best {
			best, sepLen = i, len(sep)
		}
	}
	if best < 0 {
		return strings.TrimSpace(s)
	}
	return strings.TrimSpace(s[best+sepLen:])
}

func pcWindowMatches(want, got string) bool {
	want, got = strings.TrimSpace(want), strings.TrimSpace(got)
	if want == "" || got == "" {
		return false
	}
	if strings.EqualFold(want, got) {
		return true
	}
	pw, pg := pcWindowProgram(want), pcWindowProgram(got)
	return pw != "" && pg != "" && strings.EqualFold(pw, pg)
}

// pcPickOptionIndex finds exact ignoring case first, then a unique start,
// then a unique part.
func pcPickOptionIndex(wanted string, names []string) int {
	w := strings.ToLower(strings.TrimSpace(wanted))
	if w == "" {
		return -1
	}
	lower := make([]string, len(names))
	for i, n := range names {
		lower[i] = strings.ToLower(strings.TrimSpace(n))
	}
	for i, n := range lower {
		if n == w {
			return i
		}
	}
	var starts []int
	for i, n := range lower {
		if strings.HasPrefix(n, w) {
			starts = append(starts, i)
		}
	}
	if len(starts) == 1 {
		return starts[0]
	}
	var parts []int
	for i, n := range lower {
		if strings.Contains(n, w) {
			parts = append(parts, i)
		}
	}
	if len(parts) == 1 {
		return parts[0]
	}
	return -1
}

func pcFieldOptionNames(names []string) []string {
	seen := map[string]bool{}
	out := make([]string, 0, pcFieldOptions)
	for _, n := range names {
		n = strings.TrimSpace(n)
		if n == "" || seen[n] {
			continue
		}
		seen[n] = true
		out = append(out, pcCutNameN(n, pcFieldNameMax))
		if len(out) == pcFieldOptions {
			break
		}
	}
	return out
}

func (p *PC) fillField(w http.ResponseWriter, x, y *float64, window, text string) {
	if !pcFieldPlace(w, x, y, window) {
		return
	}
	if utf8.RuneCountInString(text) > pcMaxFieldText {
		pcFieldFail(w, http.StatusBadRequest, "That text is too long.")
		return
	}
	if pcCardNumber(text) {
		pcFieldFail(w, http.StatusForbidden, "I cannot type card numbers.")
		return
	}
	p.runField(w, FieldRequest{Act: "fill_field", X: *x, Y: *y, Window: window, Text: text})
}

func (p *PC) pickOption(w http.ResponseWriter, x, y *float64, window, text string) {
	if !pcFieldPlace(w, x, y, window) {
		return
	}
	if strings.TrimSpace(text) == "" {
		pcFieldFail(w, http.StatusBadRequest, "Say which option to choose.")
		return
	}
	if utf8.RuneCountInString(text) > pcMaxFieldText {
		pcFieldFail(w, http.StatusBadRequest, "That text is too long.")
		return
	}
	p.runField(w, FieldRequest{Act: "pick_option", X: *x, Y: *y, Window: window, Text: text})
}

func (p *PC) setTick(w http.ResponseWriter, x, y *float64, window string, on *bool) {
	if !pcFieldPlace(w, x, y, window) {
		return
	}
	if on == nil {
		pcFieldFail(w, http.StatusBadRequest, "Say whether it should be on or off.")
		return
	}
	p.runField(w, FieldRequest{Act: "set_tick", X: *x, Y: *y, Window: window, On: *on})
}

func (p *PC) runField(w http.ResponseWriter, req FieldRequest) {
	fn := p.Fields
	if fn == nil {
		pcFieldFail(w, http.StatusInternalServerError, "Windows could not do that.")
		return
	}
	if !p.beginControls() {
		pcFieldFail(w, http.StatusConflict, "Another control question is already open on the PC.")
		return
	}
	wait := pcFieldsTimeout
	if p.fieldsWait > 0 {
		wait = p.fieldsWait
	}
	ctx, cancel := context.WithTimeout(context.Background(), wait)
	defer cancel()
	type result struct {
		res FieldResult
		err error
	}
	done := make(chan result, 1)
	go func() {
		var res result
		defer func() {
			if rec := recover(); rec != nil {
				res = result{err: errors.New("the action broke off")}
			}
			done <- res
		}()
		res.res, res.err = fn(ctx, req)
	}()
	select {
	case res := <-done:
		p.endControls()
		p.answerField(w, req.Act, res.res, res.err)
	case <-ctx.Done():
		p.endControls()
		pcFieldFail(w, http.StatusGatewayTimeout, "The app did not answer in time.")
	}
}

func (p *PC) answerField(w http.ResponseWriter, act string, res FieldResult, err error) {
	if errors.Is(err, errPCSlow) {
		pcFieldFail(w, http.StatusGatewayTimeout, "The app did not answer in time.")
		return
	}
	if errors.Is(err, errPCMoved) {
		pcFieldFail(w, http.StatusConflict, pcFieldSayMoved)
		return
	}
	if err != nil {
		pcFieldFail(w, http.StatusInternalServerError, "Windows could not do that.")
		return
	}
	out := map[string]any{"done": res.Done, "say": res.Say}
	if res.Done {
		match := false
		if res.Match != nil {
			match = *res.Match
		}
		out["match"] = match
		p.logAct(act, "") // never the text, the option or the title
		pcWrite(w, http.StatusOK, out)
		return
	}
	code := res.Status
	if code == 0 {
		code = http.StatusConflict
	}
	if res.Unsupported {
		out["unsupported"] = true
	}
	if res.Options != nil {
		out["options"] = res.Options
	}
	pcWrite(w, code, out)
}

// --- The helper copy of this program ---

func readFieldRequest(r io.Reader) (FieldRequest, error) {
	data, err := io.ReadAll(io.LimitReader(r, pcMaxFieldBody+1))
	if err != nil {
		return FieldRequest{}, err
	}
	if len(data) > pcMaxFieldBody {
		return FieldRequest{}, errors.New("request too large")
	}
	var req FieldRequest
	if err := json.Unmarshal(data, &req); err != nil {
		return FieldRequest{}, err
	}
	if utf8.RuneCountInString(req.Text) > pcMaxFieldText {
		return FieldRequest{}, errors.New("text too long")
	}
	return req, nil
}

func fieldHelperCmd(ctx context.Context, exe string, req FieldRequest) (*exec.Cmd, error) {
	body, err := json.Marshal(req)
	if err != nil {
		return nil, err
	}
	cmd := exec.CommandContext(ctx, exe, "-"+pcFieldsMode)
	hideControlsWindow(cmd)
	cmd.Stdin = bytes.NewReader(body)
	return cmd, nil
}

var runFieldsHelper = func(ctx context.Context, req FieldRequest) ([]byte, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	cmd, err := fieldHelperCmd(ctx, exe, req)
	if err != nil {
		return nil, err
	}
	return cmd.Output()
}

func fieldsFromHelper(ctx context.Context, req FieldRequest) (FieldResult, error) {
	out, err := runFieldsHelper(ctx, req)
	if ctx.Err() != nil {
		return FieldResult{}, errPCSlow
	}
	if err != nil && len(out) == 0 {
		return FieldResult{}, err
	}
	var res pcFieldsResult
	if jerr := json.Unmarshal(out, &res); jerr != nil {
		return FieldResult{}, jerr
	}
	if res.Slow {
		return FieldResult{}, errPCSlow
	}
	if res.Failed {
		return FieldResult{}, errors.New("the action failed")
	}
	return res.Res, nil
}

// --- The worker: UI Automation calls, testable with fakeUIA ---

type fieldOS interface {
	uiaSystem
	mainScreen() (int, int, bool)
	foreground() uintptr
	windowTitle(uintptr) string
	popups(uintptr) []uintptr
	windowPid(uintptr) uint32
	selfPid() uint32
	locked() bool
	lockScreen(uintptr) bool
	above(uintptr) bool
	hung(uintptr) bool
	newAutomation() (unsafe.Pointer, bool, error)
}

type liveControl struct {
	raw RawControl
	el  unsafe.Pointer
}

type fieldSession struct {
	os    fieldOS
	uia   unsafe.Pointer
	r     *uiaReader
	cache unsafe.Pointer
	view  unsafe.Pointer
	kinds unsafe.Pointer
}

func (s *fieldSession) close() {
	if s.kinds != nil {
		s.r.release(s.kinds)
	}
	s.r.release(s.cache)
	s.r.release(s.view)
}

func (s *fieldSession) releaseAll(cs []liveControl) {
	for _, c := range cs {
		s.r.release(c.el)
	}
}

func (s *fieldSession) keepOne(cs []liveControl, idx int) *liveControl {
	for i := range cs {
		if i != idx {
			s.r.release(cs[i].el)
		}
	}
	c := cs[idx]
	return &c
}

func startFieldSession(os fieldOS, uia unsafe.Pointer, version2 bool, until time.Time) (*fieldSession, error) {
	r := &uiaReader{sys: os, until: until, wanted: uiaFieldKinds}
	if version2 {
		os.call(uia, uia2PutConnectionTimeout, num(uiaConnectionMs))
		os.call(uia, uia2PutTransactionTimeout, num(uiaTransactionMs))
	}
	view, err := r.get("control view", uia, uiaGetControlViewCondition)
	if err != nil {
		return nil, err
	}
	r.view = view
	cache, err := r.get("cache request", uia, uiaCreateCacheRequest)
	if err != nil {
		r.release(view)
		return nil, err
	}
	r.cache = cache
	s := &fieldSession{os: os, uia: uia, r: r, cache: cache, view: view}
	fail := func(err error) (*fieldSession, error) {
		r.release(cache)
		r.release(view)
		if r.kinds != nil {
			r.release(r.kinds)
		}
		return nil, err
	}
	for _, prop := range uiaReadProps {
		if hr := os.call(cache, cacheAddProperty, num(prop)); failed(hr) {
			return fail(&uiaError{fmt.Sprintf("cache property %d", prop), hr})
		}
	}
	if hr := os.call(cache, cachePutTreeScope, num(uiaTreeScopeElement)); failed(hr) {
		return fail(&uiaError{"cache scope", hr})
	}
	if hr := os.call(cache, cachePutTreeFilter, ptr(view)); failed(hr) {
		return fail(&uiaError{"cache filter", hr})
	}
	// No AutomationElementMode None here: the elements stay live so patterns work.
	r.kinds = r.onlyKinds(uia)
	s.kinds = r.kinds
	return s, nil
}

func (s *fieldSession) findAll(root unsafe.Pointer) (unsafe.Pointer, error) {
	want := s.r.kinds
	if want == nil {
		want = s.r.view
	}
	var found unsafe.Pointer
	hr := s.os.call(root, elemFindAllBuildCache, num(uiaTreeScopeDescendants), ptr(want), ptr(s.r.cache), ptr(unsafe.Pointer(&found)))
	if failed(hr) {
		return nil, &uiaError{"find controls", hr}
	}
	return found, nil
}

func (s *fieldSession) scan(root unsafe.Pointer, keep func(RawControl) bool) ([]liveControl, error) {
	found, err := s.findAll(root)
	if err != nil {
		return nil, err
	}
	if found == nil {
		return nil, nil
	}
	defer s.r.release(found)
	var n int32
	if hr := s.os.call(found, arrGetLength, ptr(unsafe.Pointer(&n))); failed(hr) || n < 0 {
		return nil, &uiaError{"number of controls", hr}
	}
	var kept []liveControl
	drop := func() {
		for _, c := range kept {
			s.r.release(c.el)
		}
		kept = nil
	}
	done := false
	defer func() {
		if !done {
			drop()
		}
	}()
	var first error
	for i := range int(n) {
		if i%32 == 31 && time.Now().After(s.r.until) {
			return nil, errPCSlow
		}
		el, err := s.r.get("control", found, arrGetElement, num(uintptr(i)))
		if err != nil {
			if first == nil {
				first = err
			}
			continue
		}
		raw, err := s.r.control(el)
		if err != nil {
			s.r.release(el)
			if first == nil {
				first = err
			}
			continue
		}
		if keep(raw) {
			kept = append(kept, liveControl{raw: raw, el: el})
		} else {
			s.r.release(el)
		}
	}
	if len(kept) == 0 && first != nil {
		done = true
		return nil, first
	}
	done = true
	return kept, nil
}

func (s *fieldSession) scanWindow(hwnd uintptr, keep func(RawControl) bool) ([]liveControl, error) {
	root, err := s.r.get("window element", s.uia, uiaElementFromHandle, num(hwnd))
	if err != nil {
		return nil, err
	}
	defer s.r.release(root)
	return s.scan(root, keep)
}

func (s *fieldSession) scanWindows(fg uintptr, keep func(RawControl) bool) ([]liveControl, error) {
	windows := append([]uintptr{fg}, s.os.popups(fg)...)
	var all []liveControl
	for i, hwnd := range windows {
		if i > 0 && time.Now().After(s.r.until) {
			break
		}
		got, err := s.scanWindow(hwnd, keep)
		if err != nil {
			if i == 0 {
				s.releaseAll(all)
				return nil, err
			}
			continue
		}
		all = append(all, got...)
	}
	return all, nil
}

func pcRectHas(raw RawControl, px, py float64) bool {
	return raw.Right > raw.Left && raw.Bottom > raw.Top &&
		px >= raw.Left && px <= raw.Right && py >= raw.Top && py <= raw.Bottom
}

// pickSmallest returns the smallest enabled one, or says that only a turned
// off one fits.
func pickSmallest(cs []liveControl) (int, bool) {
	best := -1
	bestArea := 0.0
	off := false
	for i := range cs {
		if !cs[i].raw.Enabled {
			off = true
			continue
		}
		area := (cs[i].raw.Right - cs[i].raw.Left) * (cs[i].raw.Bottom - cs[i].raw.Top)
		if area <= 0 {
			continue
		}
		if best < 0 || area < bestArea {
			best, bestArea = i, area
		}
	}
	return best, best >= 0 || off
}

func (s *fieldSession) pattern(el unsafe.Pointer, id uintptr, iid *pcGUID) (unsafe.Pointer, bool, error) {
	var p unsafe.Pointer
	hr := s.os.call(el, elemGetCurrentPatternAs, num(id), ptr(unsafe.Pointer(iid)), ptr(unsafe.Pointer(&p)))
	if failed(hr) {
		e := &uiaError{"pattern", hr}
		if errors.Is(e, errPCSlow) {
			return nil, false, e
		}
		return nil, false, nil
	}
	if p == nil {
		return nil, false, nil
	}
	return p, true, nil
}

func (s *fieldSession) currentBool(el unsafe.Pointer, slot int) (bool, error) {
	var v int32
	if hr := s.os.call(el, slot, ptr(unsafe.Pointer(&v))); failed(hr) {
		return false, &uiaError{"current property", hr}
	}
	return v != 0, nil
}

func (s *fieldSession) intCall(obj unsafe.Pointer, slot int) (int32, error) {
	var v int32
	if hr := s.os.call(obj, slot, ptr(unsafe.Pointer(&v))); failed(hr) {
		return 0, &uiaError{"pattern state", hr}
	}
	return v, nil
}

func (s *fieldSession) noArg(obj unsafe.Pointer, slot int) error {
	if hr := s.os.call(obj, slot); failed(hr) {
		return &uiaError{"pattern call", hr}
	}
	return nil
}

func (s *fieldSession) readValue(vp unsafe.Pointer) (string, error) {
	var p *uint16
	if hr := s.os.call(vp, valueGetValue, ptr(unsafe.Pointer(&p))); failed(hr) {
		return "", &uiaError{"read value", hr}
	}
	if p == nil {
		return "", nil
	}
	v := bstrText(p, uiaMostValue)
	s.os.freeText(p)
	return v, nil
}

func isFillType(t int32) bool {
	return t == uiaEdit || t == uiaComboBox || t == uiaDocumentControl || t == uiaDataItem
}

func (s *fieldSession) fillField(fg uintptr, px, py float64, text string) (FieldResult, error) {
	keep := func(raw RawControl) bool {
		return isFillType(raw.Type) && !raw.Offscreen && pcRectHas(raw, px, py)
	}
	cands, err := s.scanWindows(fg, keep)
	if err != nil {
		return FieldResult{}, err
	}
	best, anyEnabled := pickSmallest(cands)
	if best < 0 {
		s.releaseAll(cands)
		if anyEnabled {
			return fieldRefuse(http.StatusConflict, pcFieldSayOff), nil
		}
		return fieldRefuse(http.StatusNotFound, pcFieldSayFillNothing), nil
	}
	c := s.keepOne(cands, best)
	defer s.r.release(c.el)
	if c.raw.Password {
		return fieldRefuse(http.StatusForbidden, pcFieldSayPassword), nil
	}
	pw, err := s.currentBool(c.el, elemGetCurrentIsPassword)
	if err != nil {
		return FieldResult{}, err
	}
	if pw {
		return fieldRefuse(http.StatusForbidden, pcFieldSayPassword), nil
	}
	vp, ok, err := s.pattern(c.el, uiaPatternValue, &uiaIidValuePattern)
	if err != nil {
		return FieldResult{}, err
	}
	if !ok {
		return fieldUnsupported(pcFieldSayFillNo), nil
	}
	defer s.r.release(vp)
	if s.r.property(c.el, uiaPropValueIsReadOnly) != 0 {
		return fieldRefuse(http.StatusConflict, pcFieldSayReadOnly), nil
	}
	ro, err := s.currentBool(vp, valueGetIsReadOnly)
	if err != nil {
		return FieldResult{}, err
	}
	if ro {
		return fieldRefuse(http.StatusConflict, pcFieldSayReadOnly), nil
	}
	if c.raw.Type == uiaDocumentControl {
		// Filling replaces everything, so a written document is left alone.
		old, err := s.readValue(vp)
		if err != nil {
			return FieldResult{}, err
		}
		if utf8.RuneCountInString(strings.TrimSpace(old)) > pcDocumentMost {
			return fieldRefuse(http.StatusConflict, pcFieldSayDocument), nil
		}
	}
	if err := s.noArg(c.el, elemSetFocus); err != nil {
		return FieldResult{}, err
	}
	bstr := s.os.allocText(text)
	if bstr == nil && text != "" {
		return FieldResult{}, errors.New("no memory for the text")
	}
	var hr uint32
	if bstr == nil {
		hr = s.os.call(vp, valueSetValue, num(0))
	} else {
		hr = s.os.call(vp, valueSetValue, ptr(unsafe.Pointer(bstr)))
		s.os.freeText(bstr)
	}
	if failed(hr) {
		return FieldResult{}, &uiaError{"set value", hr}
	}
	got, err := s.readValue(vp)
	if err != nil {
		return FieldResult{}, err
	}
	match := pcFieldNormalize(got) == pcFieldNormalize(text)
	if match {
		if text == "" {
			return fieldDone(true, "Cleared the box."), nil
		}
		return fieldDone(true, "Filled in the box."), nil
	}
	return fieldDone(false, "I filled it in, but the box shows something different."), nil
}

func isOption(raw RawControl) bool {
	return raw.Type == uiaListItem && strings.TrimSpace(raw.Name) != ""
}

// readOptions reads the options under the target list or combo box, then in
// its popup windows.
func (s *fieldSession) readOptions(fg uintptr, targetEl unsafe.Pointer) ([]liveControl, error) {
	opts, err := s.scan(targetEl, isOption)
	if err != nil {
		return nil, err
	}
	if len(opts) > 0 {
		return opts, nil
	}
	for _, hwnd := range s.os.popups(fg) {
		got, err := s.scanWindow(hwnd, isOption)
		if err != nil {
			continue
		}
		opts = append(opts, got...)
	}
	return opts, nil
}

func (s *fieldSession) findInContainer(targetEl unsafe.Pointer, wanted string) (*liveControl, bool, error) {
	ic, ok, err := s.pattern(targetEl, uiaPatternItemContainer, &uiaIidItemContainerPattern)
	if err != nil || !ok {
		return nil, false, err
	}
	defer s.r.release(ic)
	bstr := s.os.allocText(wanted)
	if bstr == nil {
		return nil, false, nil
	}
	v := pcVariant{vt: variantBSTR, lo: uint64(uintptr(unsafe.Pointer(bstr)))}
	defer s.os.freeText(bstr)
	var found unsafe.Pointer
	hr := s.os.call(ic, itemContainerFindItem, num(0), num(uiaPropName), ptr(unsafe.Pointer(&v)), ptr(unsafe.Pointer(&found)))
	if failed(hr) || found == nil {
		return nil, false, nil
	}
	return &liveControl{raw: RawControl{Type: uiaListItem, Name: wanted, Enabled: true}, el: found}, true, nil
}

func (s *fieldSession) selectionHas(sp unsafe.Pointer, name string) bool {
	var arr unsafe.Pointer
	if hr := s.os.call(sp, selectionGetSelection, ptr(unsafe.Pointer(&arr))); failed(hr) || arr == nil {
		return false
	}
	defer s.r.release(arr)
	var n int32
	if hr := s.os.call(arr, arrGetLength, ptr(unsafe.Pointer(&n))); failed(hr) || n <= 0 {
		return false
	}
	found := false
	for i := range int(n) {
		el, err := s.r.get("selected", arr, arrGetElement, num(uintptr(i)))
		if err != nil {
			continue
		}
		var p *uint16
		hr := s.os.call(el, elemGetCurrentName, ptr(unsafe.Pointer(&p)))
		if !failed(hr) && p != nil {
			if strings.EqualFold(strings.TrimSpace(bstrText(p, uiaMostName)), strings.TrimSpace(name)) {
				found = true
			}
		}
		if p != nil {
			s.os.freeText(p)
		}
		s.r.release(el)
		if found {
			break
		}
	}
	return found
}

func (s *fieldSession) pickOption(fg uintptr, px, py float64, wanted string) (FieldResult, error) {
	keep := func(raw RawControl) bool {
		return (raw.Type == uiaComboBox || raw.Type == uiaListControl) && !raw.Offscreen && pcRectHas(raw, px, py)
	}
	cands, err := s.scanWindows(fg, keep)
	if err != nil {
		return FieldResult{}, err
	}
	best, anyEnabled := pickSmallest(cands)
	if best < 0 {
		s.releaseAll(cands)
		if anyEnabled {
			return fieldRefuse(http.StatusConflict, pcFieldSayOff), nil
		}
		return fieldRefuse(http.StatusNotFound, pcFieldSayPickNothing), nil
	}
	target := s.keepOne(cands, best)
	defer s.r.release(target.el)
	if target.raw.Password {
		return fieldRefuse(http.StatusForbidden, pcFieldSayPassword), nil
	}
	pw, err := s.currentBool(target.el, elemGetCurrentIsPassword)
	if err != nil {
		return FieldResult{}, err
	}
	if pw {
		return fieldRefuse(http.StatusForbidden, pcFieldSayPassword), nil
	}

	ec, ecOK, err := s.pattern(target.el, uiaPatternExpandCollapse, &uiaIidExpandCollapsePattern)
	if err != nil {
		return FieldResult{}, err
	}
	needClose := false
	closed := false
	if ecOK {
		defer s.r.release(ec)
		state, err := s.intCall(ec, expandGetState)
		if err != nil {
			return FieldResult{}, err
		}
		if state == uiaExpandExpanded || state == uiaExpandPartially {
			needClose = true
		}
		if state != uiaExpandExpanded && state != uiaExpandLeaf {
			if err := s.noArg(ec, expandExpand); err != nil {
				return FieldResult{}, err
			}
			needClose = true
		}
	}
	closeList := func() {
		if needClose && ecOK && !closed {
			closed = true
			_ = s.noArg(ec, expandCollapse) // some lists close themselves after a choice
		}
	}
	defer closeList()

	var opts []liveControl
	for try := 0; try < 4; try++ {
		opts, err = s.readOptions(fg, target.el)
		if err != nil {
			return FieldResult{}, err
		}
		if len(opts) > 0 || time.Now().After(s.r.until) || try == 3 {
			break
		}
		time.Sleep(40 * time.Millisecond)
	}

	names := make([]string, len(opts))
	for i := range opts {
		names[i] = strings.TrimSpace(opts[i].raw.Name)
	}
	idx := pcPickOptionIndex(wanted, names)
	var chosen *liveControl
	if idx >= 0 {
		chosen = s.keepOne(opts, idx) // keeps chosen and releases all others
	} else {
		s.releaseAll(opts)
		opts = nil
	}
	if chosen == nil {
		// A virtual list may still hold the entry even when it was not listed.
		if got, found, err := s.findInContainer(target.el, wanted); err != nil {
			return FieldResult{}, err
		} else if found {
			return s.finishPick(target, closeList, got, wanted)
		}
		return FieldResult{Done: false, Status: http.StatusNotFound, Say: "That option is not in the list.", Options: pcFieldOptionNames(names)}, nil
	}
	return s.finishPick(target, closeList, chosen, names[idx])
}

func (s *fieldSession) finishPick(target *liveControl, closeList func(), chosen *liveControl, chosenName string) (FieldResult, error) {
	defer s.r.release(chosen.el)
	if sc, ok, err := s.pattern(chosen.el, uiaPatternScrollItem, &uiaIidScrollItemPattern); err != nil {
		return FieldResult{}, err
	} else if ok {
		_ = s.noArg(sc, scrollItemScrollIntoView)
		s.r.release(sc)
	}
	si, siOK, err := s.pattern(chosen.el, uiaPatternSelectionItem, &uiaIidSelectionItemPattern)
	if err != nil {
		return FieldResult{}, err
	}
	if siOK {
		if err := s.noArg(si, selectionItemSelect); err != nil {
			s.r.release(si)
			return FieldResult{}, err
		}
		s.r.release(si)
	} else {
		inv, ok, err := s.pattern(chosen.el, uiaPatternInvoke, &uiaIidInvokePattern)
		if err != nil {
			return FieldResult{}, err
		}
		if !ok {
			return fieldUnsupported(pcFieldSayPickNo), nil
		}
		err = s.noArg(inv, invokeInvoke)
		s.r.release(inv)
		if err != nil {
			return FieldResult{}, err
		}
	}
	closeList()

	match, checked := false, false
	if target.raw.Type == uiaComboBox {
		if vp, ok, err := s.pattern(target.el, uiaPatternValue, &uiaIidValuePattern); err != nil {
			return FieldResult{}, err
		} else if ok {
			if v, err := s.readValue(vp); err == nil {
				match = strings.EqualFold(strings.TrimSpace(v), strings.TrimSpace(chosenName))
				checked = true
			}
			s.r.release(vp)
		}
	}
	if !checked {
		if si, ok, err := s.pattern(chosen.el, uiaPatternSelectionItem, &uiaIidSelectionItemPattern); err != nil {
			return FieldResult{}, err
		} else if ok {
			if sel, err := s.currentBool(si, selectionItemGetIsSelected); err == nil {
				match, checked = sel, true
			}
			s.r.release(si)
		}
	}
	if !checked && target.raw.Type == uiaListControl {
		if sp, ok, err := s.pattern(target.el, uiaPatternSelection, &uiaIidSelectionPattern); err != nil {
			return FieldResult{}, err
		} else if ok {
			match = s.selectionHas(sp, chosenName)
			s.r.release(sp)
		}
	}
	if match {
		return fieldDone(true, "Chose that option."), nil
	}
	return fieldDone(false, "I chose it, but the list does not show it as selected."), nil
}

func (s *fieldSession) setTick(fg uintptr, px, py float64, on bool) (FieldResult, error) {
	keep := func(raw RawControl) bool {
		if raw.Offscreen || !pcRectHas(raw, px, py) {
			return false
		}
		return raw.Type == uiaCheckBox || raw.Type == uiaRadioButton || (raw.Type == uiaButton && raw.Toggle)
	}
	cands, err := s.scanWindows(fg, keep)
	if err != nil {
		return FieldResult{}, err
	}
	best, anyEnabled := pickSmallest(cands)
	if best < 0 {
		s.releaseAll(cands)
		if anyEnabled {
			return fieldRefuse(http.StatusConflict, pcFieldSayOff), nil
		}
		return fieldRefuse(http.StatusNotFound, pcFieldSayTickNothing), nil
	}
	c := s.keepOne(cands, best)
	defer s.r.release(c.el)

	if c.raw.Type == uiaRadioButton {
		si, ok, err := s.pattern(c.el, uiaPatternSelectionItem, &uiaIidSelectionItemPattern)
		if err != nil {
			return FieldResult{}, err
		}
		if ok {
			defer s.r.release(si)
			now, err := s.currentBool(si, selectionItemGetIsSelected)
			if err != nil {
				return FieldResult{}, err
			}
			if on && !now {
				if err := s.noArg(si, selectionItemSelect); err != nil {
					return FieldResult{}, err
				}
				if now, err = s.currentBool(si, selectionItemGetIsSelected); err != nil {
					return FieldResult{}, err
				}
			}
			if now == on {
				if on {
					return fieldDone(true, "Selected it."), nil
				}
				return fieldDone(true, "Turned it off."), nil
			}
			return fieldDone(false, "It did not change as asked."), nil
		}
	}

	tp, ok, err := s.pattern(c.el, uiaPatternToggle, &uiaIidTogglePattern)
	if err != nil {
		return FieldResult{}, err
	}
	if !ok {
		return fieldUnsupported(pcFieldSayTickNo), nil
	}
	defer s.r.release(tp)
	want := int32(uiaToggleOff)
	if on {
		want = uiaToggleOn
	}
	state, err := s.intCall(tp, toggleGetState)
	if err != nil {
		return FieldResult{}, err
	}
	for try := 0; try < 3 && state != want; try++ {
		if err := s.noArg(tp, toggleToggle); err != nil {
			return FieldResult{}, err
		}
		if state, err = s.intCall(tp, toggleGetState); err != nil {
			return FieldResult{}, err
		}
	}
	if state == want {
		if on {
			return fieldDone(true, "Turned it on."), nil
		}
		return fieldDone(true, "Turned it off."), nil
	}
	return fieldDone(false, "It did not change as asked."), nil
}

func runFieldAction(os fieldOS, req FieldRequest, until time.Time) (res FieldResult, err error) {
	defer func() {
		if r := recover(); r != nil {
			res, err = FieldResult{}, errors.New("the action broke off")
		}
	}()
	w, h, ok := os.mainScreen()
	if !ok || w <= 0 || h <= 0 {
		return FieldResult{}, errors.New("no main screen")
	}
	if os.locked() {
		return fieldRefuse(http.StatusConflict, pcWhyLocked), nil
	}
	fg := os.foreground()
	if fg == 0 || os.windowPid(fg) == os.selfPid() {
		return fieldRefuse(http.StatusNotFound, pcWhyNothing), nil
	}
	if os.lockScreen(fg) {
		return fieldRefuse(http.StatusConflict, pcWhyLocked), nil
	}
	title := os.windowTitle(fg)
	if pcVendor(title) {
		return fieldRefuse(http.StatusForbidden, pcFieldSayProtected), nil
	}
	if os.hung(fg) {
		return FieldResult{}, errPCSlow
	}
	if !pcWindowMatches(req.Window, title) {
		return fieldRefuse(http.StatusConflict, pcFieldSayMoved), nil
	}
	if os.above(fg) {
		return fieldRefuse(http.StatusForbidden, pcWhyAdmin), nil
	}
	uia, version2, err := os.newAutomation()
	if err != nil {
		return FieldResult{}, err
	}
	defer os.call(uia, comRelease)
	sess, err := startFieldSession(os, uia, version2, until)
	if err != nil {
		return FieldResult{}, err
	}
	defer sess.close()
	px, py := req.X*float64(w), req.Y*float64(h)
	switch req.Act {
	case "fill_field":
		return sess.fillField(fg, px, py, req.Text)
	case "pick_option":
		return sess.pickOption(fg, px, py, req.Text)
	case "set_tick":
		return sess.setTick(fg, px, py, req.On)
	}
	return FieldResult{}, errors.New("unknown act")
}
