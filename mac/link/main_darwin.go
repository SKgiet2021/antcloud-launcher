package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"tailscale.com/envknob"
)

// The Mac is only ever your side of the link, started hidden by the Antcloud app.
func main() {
	// Keep diagnostics on this Mac instead of sending them to Tailscale.
	envknob.SetNoLogsNoSupport()
	// Never ask the router to open a port.
	envknob.Setenv("TS_DISABLE_PORTMAPPER", "1")

	for _, a := range os.Args[1:] {
		switch strings.ToLower(strings.TrimLeft(a, "-")) {
		case modeClient, "app":
		default:
			fmt.Fprintln(os.Stderr, "usage: antcloud-link client app")
			os.Exit(2)
		}
	}

	// ~/Library/Application Support, where the app looks for the status file.
	base, err := os.UserConfigDir()
	if err != nil {
		os.Exit(1)
	}
	// Only copied text and the list of games: no second display, no UDP.
	link := &Link{
		Mode:      modeClient,
		Dir:       filepath.Join(base, "AntcloudLink", modeClient),
		LocalAddr: "127.0.0.1",
		TCP:       []int{47811, gamesPort},
	}
	if err := os.MkdirAll(link.Dir, 0o700); err != nil {
		os.Exit(1)
	}
	link.Logf = fileLogger(filepath.Join(link.Dir, "link.log"))

	// One copy only: two would fight over the same identity. macOS drops the lock
	// when this process ends, however it ends.
	lock, err := os.OpenFile(filepath.Join(link.Dir, "lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		os.Exit(1)
	}
	defer lock.Close()
	// After a quick quit and reopen the old copy still needs a few seconds to end.
	for until := time.Now().Add(10 * time.Second); syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil; {
		if time.Now().After(until) {
			link.Logf("another copy is already running")
			return
		}
		time.Sleep(250 * time.Millisecond)
	}

	// The app's setting is the switch.
	if err := link.SetOff(false); err != nil {
		link.Logf("switch: %v", err)
	}

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = link.Run(ctx)
	}()
	// The app holds our input open. It closes when the app is gone, even after a
	// crash, so this never stays behind.
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		cancel()
	}()

	<-ctx.Done()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
	}
}
