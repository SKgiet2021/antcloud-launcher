package main

import "testing"

// Go stops the program when it runs out of callbacks, after about 2000.
func TestPCWindowsCanBeListedForever(t *testing.T) {
	for range 3000 {
		pcWindows()
	}
}

func TestPCReadsThisPC(t *testing.T) {
	apps, err := pcApps()
	if err != nil || len(apps) == 0 {
		t.Fatal(len(apps), err)
	}
	// A PC without a sound device has no volume, but it must not crash.
	level, muted, err := pcVolume()
	t.Log(len(apps), "apps, volume", level, muted, err)
	if err == nil {
		if err := pcSetVolume(level); err != nil {
			t.Fatal(err)
		}
		if after, _, _ := pcVolume(); after != level {
			t.Fatal("volume was", level, "and is", after)
		}
	}
}

// Reading the controls opens nothing; it only asks Windows about the window
// that is in front.
func TestPCControlsReturnsWithoutError(t *testing.T) {
	view, err := pcControls()
	if err != nil {
		t.Fatal(err)
	}
	ans := pcBuildControls(view)
	if ans.Controls == nil {
		t.Fatal("controls is nil")
	}
	t.Log("window", view.Window, "controls", len(ans.Controls))
}
