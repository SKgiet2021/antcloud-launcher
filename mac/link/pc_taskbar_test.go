package main

import (
	"context"
	"fmt"
	"reflect"
	"testing"
	"time"
)

func pcTestTaskbar(t *testing.T, out map[string]any) []map[string]any {
	t.Helper()
	arr, ok := out["taskbar"].([]any)
	if !ok {
		t.Fatalf("taskbar is not a list: %v", out)
	}
	list := make([]map[string]any, 0, len(arr))
	for _, x := range arr {
		m, ok := x.(map[string]any)
		if !ok {
			t.Fatalf("taskbar control is not an object: %v", x)
		}
		list = append(list, m)
	}
	return list
}

func TestPCTaskbarPresentAndAbsent(t *testing.T) {
	calls := pcCalls{answer: true}
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	main := []RawControl{
		{Type: uiaButton, Name: "Save", Left: 10, Top: 10, Right: 50, Bottom: 30, Enabled: true},
	}
	task := []RawControl{
		{Type: uiaButton, Name: "Speaker", Left: 900, Top: 460, Right: 920, Bottom: 480, Enabled: true},
		{Type: uiaListItem, Name: "Network", Left: 930, Top: 460, Right: 950, Bottom: 480, Enabled: true},
		{Type: uiaButton, Name: "Antcloud Link", Left: 960, Top: 460, Right: 980, Bottom: 480, Enabled: true},
		{Type: uiaEdit, Name: "Hidden field", Left: 980, Top: 460, Right: 990, Bottom: 480, Enabled: true},
	}
	calls.controls = ControlView{Window: "Notepad", Width: 1000, Height: 500, Items: main, Taskbar: task, TaskbarDone: true}
	code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 200 {
		t.Fatalf("controls: %d %v", code, out)
	}
	controls := pcTestControls(t, out)
	if len(controls) != 1 || controls[0]["name"] != "Save" || controls[0]["id"] != float64(1) {
		t.Fatalf("main controls: %v", controls)
	}
	tb := pcTestTaskbar(t, out)
	if len(tb) != 2 {
		t.Fatalf("taskbar controls: %v", tb)
	}
	for i, e := range tb {
		if e["id"] == controls[0]["id"] {
			t.Errorf("taskbar id %v collides with a control id", e["id"])
		}
		if e["kind"] != "button" && e["kind"] != "list item" {
			t.Errorf("taskbar kind %v", e["kind"])
		}
		if e["x"].(float64) <= 0.8 || e["y"].(float64) <= 0.8 || e["w"].(float64) <= 0 {
			t.Errorf("taskbar place %v", e)
		}
		if e["id"] != float64(2+i) {
			t.Errorf("taskbar id %v, want %d", e["id"], 2+i)
		}
	}
	if tb[0]["name"] != "Speaker" || !tb[0]["enabled"].(bool) {
		t.Errorf("first taskbar control %v", tb[0])
	}
	if _, ok := tb[0]["on"]; ok {
		t.Errorf("plain button has an on state: %v", tb[0])
	}

	calls.controls = ControlView{Window: "Notepad", Width: 1000, Height: 500, Items: main}
	code, out = pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 200 {
		t.Fatalf("controls without taskbar: %d %v", code, out)
	}
	if raw, ok := out["taskbar"]; ok {
		if arr, ok := raw.([]any); !ok || len(arr) != 0 {
			t.Fatalf("taskbar should be absent or empty, got %v", raw)
		}
	}
	if len(pcTestControls(t, out)) != 1 {
		t.Fatalf("controls without taskbar: %v", out)
	}
}

// A slow or failed taskbar read changes nothing about the front window.
func TestPCTaskbarLeavesMainListUntouched(t *testing.T) {
	calls := pcCalls{answer: true}
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	main := []RawControl{
		{Type: uiaButton, Name: "One", Left: 10, Top: 10, Right: 20, Bottom: 20, Enabled: true},
		{Type: uiaButton, Name: "Two", Left: 30, Top: 10, Right: 40, Bottom: 20, Enabled: true},
	}
	calls.controls = ControlView{Window: "Notepad", Width: 1000, Height: 500, Items: main}
	code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 200 {
		t.Fatal(code, out)
	}
	before := pcTestControls(t, out)
	// Taskbar read failed or timed out: the view carries no taskbar and no
	// partial mark, and the front window answer is exactly the same.
	calls.controls = ControlView{Window: "Notepad", Width: 1000, Height: 500, Items: main, TaskbarKey: "stale"}
	code, out = pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if code != 200 || out["partial"] != nil {
		t.Fatalf("after failed taskbar read: %d %v", code, out)
	}
	if got := pcTestControls(t, out); !reflect.DeepEqual(got, before) {
		t.Fatalf("main controls changed after taskbar failure: %v vs %v", got, before)
	}
	if raw, ok := out["taskbar"]; ok {
		if arr, _ := raw.([]any); len(arr) != 0 {
			t.Fatalf("failed taskbar left entries: %v", raw)
		}
	}
	// Many taskbar controls never mark the main list partial and stop at 60.
	many := make([]RawControl, 70)
	for i := range many {
		many[i] = RawControl{Type: uiaButton, Name: fmt.Sprintf("Icon %d", i),
			Left: float64(100 + i*5), Top: 450, Right: float64(120 + i*5), Bottom: 470, Enabled: true}
	}
	view := ControlView{Window: "Notepad", Width: 1000, Height: 500, Items: main, Taskbar: many}
	ans := pcBuildControls(view)
	if ans.Partial || len(ans.Taskbar) != 60 {
		t.Fatalf("taskbar limit: partial %v, %d entries", ans.Partial, len(ans.Taskbar))
	}
	ids := map[int]bool{}
	for _, e := range ans.Controls {
		ids[e.ID] = true
	}
	for _, e := range ans.Taskbar {
		if ids[e.ID] {
			t.Fatalf("duplicate id %d", e.ID)
		}
		ids[e.ID] = true
	}
	// With the taskbar itself in front the front window controls stay and the
	// taskbar list is empty, so nothing appears twice.
	calls.controls = ControlView{Window: "Taskbar", Width: 1000, Height: 500,
		Items: []RawControl{{Type: uiaButton, Name: "Start", Left: 5, Top: 460, Right: 40, Bottom: 495, Enabled: true}}}
	_, out = pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
	if len(pcTestControls(t, out)) != 1 {
		t.Fatalf("taskbar in front controls: %v", out)
	}
	if raw, ok := out["taskbar"]; ok {
		if arr, _ := raw.([]any); len(arr) != 0 {
			t.Fatalf("taskbar in front has doubles: %v", raw)
		}
	}
}

func TestPCTaskbarCache(t *testing.T) {
	calls := pcCalls{answer: true}
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	now := time.Unix(1_800_000_000, 0)
	f.pc.now = func() time.Time { return now }
	buttons := func(name string) []RawControl {
		return []RawControl{{Type: uiaButton, Name: name, Left: 900, Top: 460, Right: 920, Bottom: 480, Enabled: true}}
	}
	var hint string
	f.pc.Controls = func(ctx context.Context) (ControlView, error) {
		hint, _ = ctx.Value(pcTaskbarHintKey{}).(string)
		return ControlView{Window: "Notepad", Width: 1000, Height: 500,
			Taskbar: buttons("Speaker"), TaskbarKey: "tray-1", TaskbarDone: true}, nil
	}
	first := func() map[string]any {
		t.Helper()
		code, out := pcReq(f.h, "GET", "/pc/controls", pcTestKey, "")
		if code != 200 {
			t.Fatal(code, out)
		}
		return out
	}
	if tb := pcTestTaskbar(t, first()); len(tb) != 1 || tb[0]["name"] != "Speaker" {
		t.Fatalf("first taskbar: %v", tb)
	}
	if hint != "" {
		t.Fatalf("first request had a cache hint %q", hint)
	}
	// Same taskbar windows and rectangle within the cache time: the cached list is
	// reused, and the helper is told the key so it can skip the read.
	now = now.Add(pcTaskbarCache - time.Millisecond)
	f.pc.Controls = func(ctx context.Context) (ControlView, error) {
		hint, _ = ctx.Value(pcTaskbarHintKey{}).(string)
		return ControlView{Window: "Notepad", Width: 1000, Height: 500,
			Taskbar: buttons("Changed"), TaskbarKey: "tray-1", TaskbarDone: true}, nil
	}
	if tb := pcTestTaskbar(t, first()); len(tb) != 1 || tb[0]["name"] != "Speaker" {
		t.Fatalf("cached taskbar: %v", tb)
	}
	if hint != "tray-1" {
		t.Fatalf("cache hint %q, want tray-1", hint)
	}
	// The helper skipped the read because the key matched: the cache answers.
	f.pc.Controls = func(ctx context.Context) (ControlView, error) {
		hint, _ = ctx.Value(pcTaskbarHintKey{}).(string)
		return ControlView{Window: "Notepad", Width: 1000, Height: 500,
			TaskbarKey: "tray-1", TaskbarCached: true}, nil
	}
	if tb := pcTestTaskbar(t, first()); len(tb) != 1 || tb[0]["name"] != "Speaker" {
		t.Fatalf("skipped read taskbar: %v", tb)
	}
	// After it the fresh list is used and becomes the new cache.
	now = now.Add(2 * time.Millisecond)
	f.pc.Controls = func(ctx context.Context) (ControlView, error) {
		hint, _ = ctx.Value(pcTaskbarHintKey{}).(string)
		return ControlView{Window: "Notepad", Width: 1000, Height: 500,
			Taskbar: buttons("Changed"), TaskbarKey: "tray-1", TaskbarDone: true}, nil
	}
	if tb := pcTestTaskbar(t, first()); len(tb) != 1 || tb[0]["name"] != "Changed" {
		t.Fatalf("expired cache taskbar: %v", tb)
	}
	// A different taskbar rectangle is read at once.
	now = now.Add(10 * time.Millisecond)
	f.pc.Controls = func(ctx context.Context) (ControlView, error) {
		hint, _ = ctx.Value(pcTaskbarHintKey{}).(string)
		return ControlView{Window: "Notepad", Width: 1000, Height: 500,
			Taskbar: buttons("Moved"), TaskbarKey: "tray-2", TaskbarDone: true}, nil
	}
	if tb := pcTestTaskbar(t, first()); len(tb) != 1 || tb[0]["name"] != "Moved" {
		t.Fatalf("new key taskbar: %v", tb)
	}
}

func TestPCTaskbarHelpers(t *testing.T) {
	for _, class := range []string{"Shell_TrayWnd", "Shell_SecondaryTrayWnd",
		"NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland"} {
		if !pcIsTaskbarClass(class) {
			t.Errorf("%s is not a taskbar class", class)
		}
	}
	if pcIsTaskbarClass("Notepad") {
		t.Error("Notepad is a taskbar class")
	}
	if !pcIsDesktopClass("Progman") || !pcIsDesktopClass("WorkerW") || pcIsDesktopClass("Notepad") {
		t.Error("desktop classes")
	}
	if !pcFullscreenCovers(pcRect{left: 0, top: 0, right: 1920, bottom: 1080}, 1920, 1080) {
		t.Error("full screen not covered")
	}
	if pcFullscreenCovers(pcRect{left: 0, top: 0, right: 1920, bottom: 1040}, 1920, 1080) {
		t.Error("a window with the taskbar showing is a full screen")
	}
}
