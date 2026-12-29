package main

import (
	"fmt"
	"io"
	"sort"
	"strings"
	"time"
)

// checkReport reads the window in front once and prints one line per step, so
// the first run on a real PC shows what works. It prints numbers and Windows'
// error codes, never a title, a name or anything that stands in a window.
func checkReport(out io.Writer, read func(step func(stage, detail string)) (ControlView, error)) (ok bool) {
	start := time.Now()
	line := func(word, stage, detail string) {
		fmt.Fprintf(out, "%6d ms  %-4s  %s: %s\r\n", time.Since(start).Milliseconds(), word, stage, detail)
	}
	defer func() {
		if r := recover(); r != nil {
			line("FAIL", "broke off", fmt.Sprint(r))
			ok = false
		}
	}()
	view, err := read(func(stage, detail string) { line("ok", stage, detail) })
	if err != nil {
		line("FAIL", "stopped", err.Error())
		return false
	}
	ans := pcBuildControls(view)
	kinds := map[string]int{}
	for _, c := range ans.Controls {
		kinds[c.Kind]++
	}
	var list []string
	for kind, n := range kinds {
		list = append(list, fmt.Sprintf("%d %s", n, kind))
	}
	sort.Strings(list)
	line("ok", "answer", fmt.Sprintf("%d controls on the main screen (%s), complete: %v",
		len(ans.Controls), strings.Join(list, ", "), !ans.Partial))
	if ans.Say != "" {
		line("note", "answer", ans.Say)
	}
	if took := time.Since(start); took > pcControlsTimeout {
		line("note", "time", fmt.Sprintf("longer than the %v the Mac waits", pcControlsTimeout))
	}
	return true
}
