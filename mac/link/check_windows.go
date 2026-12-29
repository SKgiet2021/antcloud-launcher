package main

import (
	"fmt"
	"io"
	"os"
	"time"

	"golang.org/x/sys/windows"
)

// checkControls is "antcloud-link host check-controls [seconds]". It changes
// nothing, needs no network and may run beside the normal program.
func checkControls(seconds int) int {
	useRealPixels()
	out := checkOutput()
	fmt.Fprint(out, "\r\nAntcloud Link: what works on this PC. No names or contents are printed.\r\n")
	if seconds > 0 {
		fmt.Fprintf(out, "Bring the window to be read to the front: it is read in %d seconds.\r\n", seconds)
		time.Sleep(time.Duration(seconds) * time.Second)
	}
	v := windows.RtlGetVersion()
	fmt.Fprintf(out, "Windows %d.%d build %d, administrator rights: %v\r\n",
		v.MajorVersion, v.MinorVersion, v.BuildNumber, windows.GetCurrentProcessToken().IsElevated())
	ok := checkReport(out, pcReadControls)

	// The other questions to Windows that the Mac can ask, only the reading ones.
	_, _, err := pcVolume()
	checkOther(out, "volume", 1, err)
	checkOther(out, "open windows", len(pcWindows()), nil)
	apps, err := pcApps()
	checkOther(out, "apps in the Start menu", len(apps), err)
	checkOther(out, "games", len(findGames()), nil)
	fmt.Fprintf(out, "Stream ports open: %v\r\n", streamRunning())
	if !ok {
		return 1
	}
	return 0
}

func checkOther(out io.Writer, what string, n int, err error) {
	if err != nil {
		fmt.Fprintf(out, "FAIL  %s: %v\r\n", what, err)
		return
	}
	fmt.Fprintf(out, "ok    %s: %d\r\n", what, n)
}

// checkOutput finds the window the check was started from: this program is
// built without one of its own, so what it prints would go nowhere.
func checkOutput() io.Writer {
	if kind, err := windows.GetFileType(windows.Handle(os.Stdout.Fd())); err == nil && kind != windows.FILE_TYPE_UNKNOWN {
		return os.Stdout // into a pipe or a file
	}
	const parent = uintptr(0xffffffff) // ATTACH_PARENT_PROCESS
	windows.NewLazySystemDLL("kernel32.dll").NewProc("AttachConsole").Call(parent)
	if f, err := os.OpenFile("CONOUT$", os.O_RDWR, 0); err == nil {
		return f
	}
	return os.Stdout
}
