package main

import (
	"bytes"
	"strings"
	"testing"
)

func TestCheckPrintsStepsAndCodesButNoNames(t *testing.T) {
	read := func(f *fakeUIA) (string, bool) {
		var out bytes.Buffer
		ok := checkReport(&out, func(step func(stage, detail string)) (ControlView, error) {
			view := ControlView{Window: "Private title", Width: 100, Height: 100}
			uia := f.make(&fakeObject{kind: "uia", version: 2})
			var err error
			view.Items, view.Partial, err = (&uiaReader{sys: f, until: later(), step: step}).read(uia, true, []uintptr{1})
			return view, err
		})
		t.Log("\n" + out.String())
		for _, private := range []string{"Private", "Save", "Dark", "hunter2"} {
			if strings.Contains(out.String(), private) {
				t.Errorf("the check printed %q", private)
			}
		}
		return out.String(), ok
	}
	out, ok := read(newFakeUIA(t, append(fakeControls, RawControl{Type: uiaEdit, Name: "hunter2", Password: true, Right: 9, Bottom: 9})...))
	if !ok || !strings.Contains(out, "3 controls on the main screen (1 button, 1 checkbox, 1 password), complete: true") ||
		!strings.Contains(out, "find controls: 4") {
		t.Error("a good run:", ok)
	}
	denied := newFakeUIA(t, fakeControls...)
	denied.find = 0x80070005
	if out, ok := read(denied); ok || !strings.Contains(out, "FAIL  stopped: find controls: error 0x80070005") {
		t.Error("the first step that fails is not named")
	}
	var b bytes.Buffer
	if checkReport(&b, func(func(stage, detail string)) (ControlView, error) { panic("missing function") }) ||
		!strings.Contains(b.String(), "FAIL  broke off: missing function") {
		t.Error(b.String())
	}
}
