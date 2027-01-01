package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"fyne.io/systray"
	"golang.org/x/sys/windows"
	"tailscale.com/envknob"
)

func main() {
	// Keep diagnostics on this PC instead of sending them to Tailscale.
	envknob.SetNoLogsNoSupport()
	// Never ask the router or the cloud network to open a port.
	envknob.Setenv("TS_DISABLE_PORTMAPPER", "1")

	mode := modeHost
	command := ""
	inApp := false
	check, seconds := false, 0
	readControls := false
	fieldAct := false
	for _, a := range os.Args[1:] {
		if n, err := strconv.Atoi(a); check && err == nil && n >= 0 && n <= 60 {
			seconds = n
			continue
		}
		switch strings.ToLower(strings.TrimLeft(a, "-")) {
		case modeHost:
			mode = modeHost
		case modeClient:
			mode = modeClient
		case "on", "off":
			command = strings.ToLower(strings.TrimLeft(a, "-"))
		case "app":
			inApp = true
		case "check-controls":
			check = true
		case pcControlsMode:
			readControls = true
		case pcFieldsMode:
			fieldAct = true
		default:
			fmt.Fprintln(os.Stderr, "usage: antcloud-link [host|client] [on|off|app|check-controls [seconds]]")
			os.Exit(2)
		}
	}
	if readControls { // hidden: before anything is opened, made or saved
		os.Exit(controlsHelperMain())
	}
	if fieldAct { // hidden: the request arrives on stdin
		os.Exit(fieldsHelperMain())
	}
	if check { // before anything is opened, made or saved
		os.Exit(checkControls(seconds))
	}

	base, err := os.UserCacheDir() // %LOCALAPPDATA%
	if err != nil {
		os.Exit(1)
	}
	link := &Link{
		Mode:      mode,
		Dir:       filepath.Join(base, "AntcloudLink", mode),
		LocalAddr: "127.0.0.1",
		TCP:       defaultTCP,
		UDP:       defaultUDP,
	}
	if mode == modeClient {
		link.TCP = append(slices.Clone(defaultTCP), gamesPort)
	}
	if mode == modeHost {
		useRealPixels()
		link.Games = newLibrary(func(f string, a ...any) { link.Logf(f, a...) })
		link.Games.PC = newPC(link.Dir, link.Games.Logf, link.Games)
		link.Files = newFiles(func(f string, a ...any) { link.Logf(f, a...) })
		link.Outbox = newOutbox(func(f string, a ...any) { link.Logf(f, a...) })
		link.Downloads = newDownloads(func(f string, a ...any) { link.Logf(f, a...) })
		link.Ready = streamRunning
		link.Settle = 20 * time.Second
		link.Quiet = 30 * time.Second
	}
	if err := os.MkdirAll(link.Dir, 0o700); err != nil {
		os.Exit(1)
	}
	if command != "" {
		if link.SetOff(command == "off") != nil {
			os.Exit(1)
		}
		return
	}

	// One copy per side: two would fight over the same identity. CreateMutex
	// answers with ERROR_ALREADY_EXISTS when the other copy holds it.
	name, _ := windows.UTF16PtrFromString(`Local\AntcloudLink-` + mode)
	mutex, err := windows.CreateMutex(nil, false, name)
	if err != nil {
		return
	}
	defer windows.CloseHandle(mutex)

	link.Logf = fileLogger(filepath.Join(link.Dir, "link.log"))
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = link.Run(ctx)
	}()
	closeLink := func() {
		cancel()
		select {
		case <-done:
		case <-time.After(5 * time.Second):
		}
	}
	if inApp {
		// Started by the Antcloud app: no dot of its own, the app's setting is the
		// switch, and the app holds our input open. Windows closes that input when the
		// app is gone, even after a crash, so this never stays behind.
		if err := link.SetOff(false); err != nil {
			link.Logf("switch: %v", err)
		}
		_, _ = io.Copy(io.Discard, os.Stdin)
		closeLink()
		return
	}
	systray.Run(func() { tray(link) }, closeLink)
}

func tray(l *Link) {
	systray.SetIcon(dotIcon(grey))
	systray.SetTooltip("Antcloud Link")
	info := systray.AddMenuItem("Starting", "")
	info.Disable()
	account := systray.AddMenuItem("", "Your Mac needs the same account")
	account.Disable()
	account.Hide()
	signIn := systray.AddMenuItem("Sign in", "Opens the Tailscale sign-in page")
	signIn.Hide()
	toggle := systray.AddMenuItem("Turn off", "Turn off before Antcloud support works on this PC")
	now := systray.AddMenuItem("Start without waiting", "Do not wait for your stream this time")
	now.Hide()
	systray.AddSeparator()
	quit := systray.AddMenuItem("Close", "")

	refresh := time.NewTicker(time.Second)
	for {
		s := l.Status()
		text, icon := s.State, grey
		switch s.State {
		case stateConnected:
			icon = green
			text = "Connected"
			if s.Direct {
				text = "Connected directly"
			}
			if s.PingMs > 0 {
				text += fmt.Sprintf(", %d ms", s.PingMs)
			}
		case stateIdle:
			text = "Waiting for your stream"
		case stateWaiting:
			icon, text = amber, "Waiting for your other PC"
		case stateSignIn:
			icon, text = amber, "Sign in needed"
		case stateStarting:
			text = "Starting"
		case stateOff:
			text = "Off"
		case stateError:
			icon, text = red, "Problem, trying again"
		}
		info.SetTitle(text)
		systray.SetTooltip("Antcloud Link: " + text)
		systray.SetIcon(dotIcon(icon))
		if s.URL != "" {
			signIn.Show()
		} else {
			signIn.Hide()
		}
		if s.Account != "" {
			account.SetTitle("Signed in as " + s.Account)
			account.Show()
		} else {
			account.Hide()
		}
		if s.State == stateIdle {
			now.Show()
		} else {
			now.Hide()
		}
		if l.IsOff() {
			toggle.SetTitle("Turn on")
		} else {
			toggle.SetTitle("Turn off")
		}

		select {
		case <-refresh.C:
		case <-toggle.ClickedCh:
			if err := l.SetOff(!l.IsOff()); err != nil {
				l.Logf("switch: %v", err)
			}
		case <-now.ClickedCh:
			l.StartNow()
		case <-signIn.ClickedCh:
			// Only ever open the sign-in address of the server we use.
			if strings.HasPrefix(s.URL, "https://login.tailscale.com/") {
				_ = exec.Command("rundll32", "url.dll,FileProtocolHandler", s.URL).Start()
			}
		case <-quit.ClickedCh:
			systray.Quit()
			return
		}
	}
}
