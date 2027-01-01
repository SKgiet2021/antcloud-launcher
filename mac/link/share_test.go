package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()
	return port
}

func startEchoServer(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				_, _ = io.Copy(c, c)
			}()
		}
	}()
	return ln.Addr().String()
}

func newTestShare(t *testing.T, dir string, programs []sharedProgram, echoAddr string, check, retry time.Duration) *gpuShare {
	t.Helper()
	l := &Link{Mode: modeClient, Dir: dir, LocalAddr: "127.0.0.1",
		Logf: func(f string, a ...any) { t.Logf("gpu: "+f, a...) }}
	s := newGPUShare(l, func(int) dialFunc {
		return func(ctx context.Context) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "tcp", echoAddr)
		}
	})
	s.programs = programs
	s.check = check
	s.retry = retry
	return s
}

func startTestShare(t *testing.T, s *gpuShare) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	s.start(ctx)
	t.Cleanup(func() {
		cancel()
		_ = s.Close()
	})
}

func readGPUStatusFile(path string) (gpuStatus, error) {
	var st gpuStatus
	b, err := os.ReadFile(path)
	if err != nil {
		return st, err
	}
	if err := json.Unmarshal(b, &st); err != nil {
		return st, err
	}
	return st, nil
}

func waitGPUStatus(t *testing.T, dir string, limit time.Duration, ok func(gpuStatus) bool) gpuStatus {
	t.Helper()
	path := filepath.Join(dir, gpuStatusFile)
	deadline := time.Now().Add(limit)
	var last gpuStatus
	var err error
	for time.Now().Before(deadline) {
		last, err = readGPUStatusFile(path)
		if err == nil && ok(last) {
			return last
		}
		time.Sleep(10 * time.Millisecond)
	}
	b, _ := os.ReadFile(path)
	t.Fatalf("gpu.json is %s (err %v), condition not met in %v", b, err, limit)
	return last
}

func waitGPUFile(t *testing.T, path, want string, limit time.Duration) {
	t.Helper()
	deadline := time.Now().Add(limit)
	for {
		b, err := os.ReadFile(path)
		if err == nil {
			if string(b) == want {
				return
			}
			if time.Now().After(deadline) {
				t.Fatalf("gpu.json is %s, want %s", b, want)
			}
		} else if time.Now().After(deadline) {
			t.Fatalf("gpu.json: %v", err)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func echoOnce(t *testing.T, network, address, msg string) {
	t.Helper()
	c, err := net.DialTimeout(network, address, 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := c.Write([]byte(msg)); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len(msg))
	if _, err := io.ReadFull(c, got); err != nil {
		t.Fatal(err)
	}
	if string(got) != msg {
		t.Fatalf("got %q, want %q", got, msg)
	}
}

// Switching the shared programs on and off closes listeners and open connections at once.
func TestGPUShareOnOffClosesConnections(t *testing.T) {
	echo := startEchoServer(t)
	dir := t.TempDir()
	port, spare := freePort(t), freePort(t)
	s := newTestShare(t, dir, []sharedProgram{{ID: "probe", Port: port, Spare: spare}}, echo, 20*time.Millisecond, 50*time.Millisecond)
	startTestShare(t, s)

	path := filepath.Join(dir, gpuStatusFile)
	off := `{"on":false,"busy":false,"programs":[]}`
	waitGPUFile(t, path, off, 3*time.Second)

	onPath := filepath.Join(dir, gpuOnFileName)
	if err := os.WriteFile(onPath, []byte("on"), 0o600); err != nil {
		t.Fatal(err)
	}
	on := fmt.Sprintf(`{"on":true,"busy":false,"programs":[{"id":"probe","localPort":%d,"error":""}]}`, port)
	waitGPUFile(t, path, on, 3*time.Second)

	fi, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if perm := fi.Mode().Perm(); perm != 0o600 {
		t.Errorf("gpu.json mode %o, want 600", perm)
	}
	if _, err := os.Stat(path + ".tmp"); !os.IsNotExist(err) {
		t.Errorf("temporary gpu.json left behind: %v", err)
	}

	c, err := net.DialTimeout("tcp", addr("127.0.0.1", port), 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := c.Write([]byte("hello")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 5)
	if _, err := io.ReadFull(c, got); err != nil || string(got) != "hello" {
		t.Fatalf("echo through shared port: %q %v", got, err)
	}

	if err := os.Remove(onPath); err != nil {
		t.Fatal(err)
	}
	_ = c.SetReadDeadline(time.Now().Add(2 * time.Second))
	b := make([]byte, 1)
	if _, err := c.Read(b); err == nil {
		t.Fatal("open shared connection stayed open after switching off")
	} else {
		var ne net.Error
		if errors.As(err, &ne) && ne.Timeout() {
			t.Fatal("open shared connection was not closed after switching off")
		}
	}
	c.Close()

	deadline := time.Now().Add(2 * time.Second)
	for {
		nc, err := net.DialTimeout("tcp", addr("127.0.0.1", port), 200*time.Millisecond)
		if err != nil {
			break
		}
		nc.Close()
		if time.Now().After(deadline) {
			t.Fatal("shared listener stayed open after switching off")
		}
		time.Sleep(20 * time.Millisecond)
	}
	waitGPUFile(t, path, off, 3*time.Second)
}

func TestGPUQuickRestartDropsOldConnections(t *testing.T) {
	dir := t.TempDir()
	s := newTestShare(t, dir, nil, "", time.Second, time.Second)
	defer s.finish()
	path := filepath.Join(dir, gpuOnFileName)
	enable := func() {
		t.Helper()
		if err := os.WriteFile(path, []byte("on"), 0o600); err != nil {
			t.Fatal(err)
		}
		s.step(context.Background())
	}
	enable()
	local, peer := net.Pipe()
	defer peer.Close()
	c := &gpuConn{Conn: local, act: s.act}
	s.act.register(c)
	s.act.moved(c, gpuBusyBytes, true)
	// Keep the old inode allocated so that the new marker is distinct.
	if err := os.Rename(path, path+".old"); err != nil {
		t.Fatal(err)
	}
	enable()
	if !s.on || !c.closed || s.act.busy() {
		t.Fatal("old GPU work survived switching off and back on")
	}
}

// A taken port moves to the spare once and never moves again.
func TestGPUShareSparePort(t *testing.T) {
	echo := startEchoServer(t)
	dir := t.TempDir()
	port, spare := freePort(t), freePort(t)
	block, err := net.Listen("tcp", addr("127.0.0.1", port))
	if err != nil {
		t.Fatal(err)
	}
	defer block.Close()

	s := newTestShare(t, dir, []sharedProgram{{ID: "probe", Port: port, Spare: spare}}, echo, 20*time.Millisecond, 40*time.Millisecond)
	startTestShare(t, s)
	if err := os.WriteFile(filepath.Join(dir, gpuOnFileName), []byte("on"), 0o600); err != nil {
		t.Fatal(err)
	}
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool {
		return st.On && len(st.Programs) == 1 && st.Programs[0].LocalPort == spare && st.Programs[0].Error == ""
	})

	c, err := net.DialTimeout("tcp", addr("127.0.0.1", spare), 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	_ = c.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := c.Write([]byte("abc")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 3)
	if _, err := io.ReadFull(c, got); err != nil || string(got) != "abc" {
		t.Fatalf("echo on spare: %q %v", got, err)
	}

	// The real port frees up; the working spare must stay.
	block.Close()
	time.Sleep(250 * time.Millisecond)
	st, err := readGPUStatusFile(filepath.Join(dir, gpuStatusFile))
	if err != nil {
		t.Fatal(err)
	}
	if len(st.Programs) != 1 || st.Programs[0].LocalPort != spare || st.Programs[0].Error != "" {
		t.Fatalf("working port moved: %+v", st)
	}
	if _, err := c.Write([]byte("def")); err != nil {
		t.Fatalf("old connection dropped: %v", err)
	}
	if _, err := io.ReadFull(c, got); err != nil || string(got) != "def" {
		t.Fatalf("echo after retry: %q %v", got, err)
	}
	c.Close()

	if nc, err := net.DialTimeout("tcp", addr("127.0.0.1", port), 200*time.Millisecond); err == nil {
		nc.Close()
		t.Fatal("moved a port that already worked")
	}
}

// Both ports taken: error portTaken, retried until one is free.
func TestGPUSharePortTakenRetries(t *testing.T) {
	if gpuCheckEvery != time.Second || gpuRetryEvery != 10*time.Second || gpuListenHost != "127.0.0.1" {
		t.Fatalf("constants: check %v retry %v host %q", gpuCheckEvery, gpuRetryEvery, gpuListenHost)
	}
	echo := startEchoServer(t)
	dir := t.TempDir()
	port, spare := freePort(t), freePort(t)
	b1, err := net.Listen("tcp", addr("127.0.0.1", port))
	if err != nil {
		t.Fatal(err)
	}
	defer b1.Close()
	b2, err := net.Listen("tcp", addr("127.0.0.1", spare))
	if err != nil {
		t.Fatal(err)
	}
	defer b2.Close()

	s := newTestShare(t, dir, []sharedProgram{{ID: "probe", Port: port, Spare: spare}}, echo, 20*time.Millisecond, 40*time.Millisecond)
	startTestShare(t, s)
	if err := os.WriteFile(filepath.Join(dir, gpuOnFileName), []byte("on"), 0o600); err != nil {
		t.Fatal(err)
	}
	want := `{"on":true,"busy":false,"programs":[{"id":"probe","localPort":0,"error":"portTaken"}]}`
	waitGPUFile(t, filepath.Join(dir, gpuStatusFile), want, 3*time.Second)

	b1.Close()
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool {
		return st.On && len(st.Programs) == 1 && st.Programs[0].LocalPort == port && st.Programs[0].Error == ""
	})
	echoOnce(t, "tcp", addr("127.0.0.1", port), "hi")
}

func TestGPUOffDropsLateTraffic(t *testing.T) {
	a := newGPUActivity(time.Now)
	local, peer := net.Pipe()
	defer peer.Close()
	c := &gpuConn{Conn: local, act: a}
	a.register(c)
	// Read has bytes, but the owner turns sharing off before they are counted.
	a.closeAll()
	a.reset()
	a.moved(c, 100, true)
	a.moved(c, gpuBusyBytes, false)
	if a.busy() {
		t.Fatal("the old connection made the next session busy")
	}
}

// Busy: 4 KB in the last 60 s, or a request sent whose answer has not begun,
// for at most 10 minutes. A keep-alive ping cannot hold it for ever.
func TestGPUBusyRulesFakeClock(t *testing.T) {
	now := time.Unix(1000, 0)
	clock := func() time.Time { return now }
	advance := func(d time.Duration) { now = now.Add(d) }

	a := newGPUActivity(clock)
	c1 := &gpuConn{act: a}
	if a.busy() {
		t.Fatal("busy while idle")
	}
	a.moved(c1, 4095, false)
	if a.busy() {
		t.Fatal("busy below 4 KB")
	}
	a.moved(c1, 1, false)
	if !a.busy() {
		t.Fatal("not busy at 4 KB")
	}
	advance(59 * time.Second)
	if !a.busy() {
		t.Fatal("not busy within 60 s")
	}
	advance(2 * time.Second)
	if a.busy() {
		t.Fatal("still busy after 60 s of quiet")
	}

	// Bytes in both directions count, across connections.
	a2 := newGPUActivity(clock)
	c2, c3 := &gpuConn{act: a2}, &gpuConn{act: a2}
	a2.moved(c2, 2048, false)
	a2.moved(c3, 2048, false)
	if !a2.busy() {
		t.Fatal("bytes across two connections did not count")
	}
	advance(61 * time.Second)
	a3 := newGPUActivity(clock)
	c4 := &gpuConn{act: a3}
	a3.moved(c4, 2048, true)  // request: pending
	a3.moved(c4, 2048, false) // answer begins, clears pending
	if !a3.busy() {
		t.Fatal("bytes in both directions did not count")
	}

	// Pending request, capped at 10 minutes even with small pings.
	a4 := newGPUActivity(clock)
	c5 := &gpuConn{act: a4}
	a4.moved(c5, 100, true)
	if !a4.busy() {
		t.Fatal("pending request not busy")
	}
	advance(9*time.Minute + 59*time.Second)
	if !a4.busy() {
		t.Fatal("pending request stopped being busy too early")
	}
	a4.moved(c5, 50, true) // keep-alive ping, no answer
	if !a4.busy() {
		t.Fatal("pending request lost before 10 minutes")
	}
	advance(2 * time.Second)
	if a4.busy() {
		t.Fatal("pending request busy past 10 minutes")
	}
	a4.moved(c5, 50, true) // another ping must not re-arm the wait
	if a4.busy() {
		t.Fatal("ping re-armed an unanswered request")
	}
	a4.moved(c5, 1, false) // answer begins
	if a4.busy() {
		t.Fatal("busy after answer began")
	}
	a4.moved(c5, 100, true) // new request after an answer
	if !a4.busy() {
		t.Fatal("new request after answer not busy")
	}
	advance(9 * time.Minute)
	if !a4.busy() {
		t.Fatal("new request not busy within 10 minutes")
	}
	a4.moved(c5, 1, false)
	if a4.busy() {
		t.Fatal("still busy after answer")
	}

	// A page's own tiny "still here" messages are no work.
	a6 := newGPUActivity(clock)
	c7 := &gpuConn{act: a6}
	a6.moved(c7, 2, false)
	a6.moved(c7, 6, true)
	if a6.busy() {
		t.Fatal("a tiny answer of the browser counts as work")
	}

	// A closed connection holds nothing.
	a5 := newGPUActivity(clock)
	c6 := &gpuConn{act: a5}
	a5.moved(c6, 100, true)
	a5.closed(c6)
	if a5.busy() {
		t.Fatal("pending request outlived its connection")
	}
}

// gpu.json's busy follows the injected clock through the real manager.
func TestGPUBusyInStatusUsesClock(t *testing.T) {
	echo := startEchoServer(t)
	dir := t.TempDir()
	port := freePort(t)
	var mu sync.Mutex
	fake := time.Unix(5000, 0)
	clock := func() time.Time {
		mu.Lock()
		defer mu.Unlock()
		return fake
	}
	advance := func(d time.Duration) {
		mu.Lock()
		fake = fake.Add(d)
		mu.Unlock()
	}
	s := newTestShare(t, dir, []sharedProgram{{ID: "probe", Port: port}}, echo, 20*time.Millisecond, 50*time.Millisecond)
	s.now = clock
	startTestShare(t, s)
	// In one step: a file seen between its creation and its content counts as off and on again.
	draft := filepath.Join(dir, "draft")
	if err := os.WriteFile(draft, []byte("on"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(draft, filepath.Join(dir, gpuOnFileName)); err != nil {
		t.Fatal(err)
	}
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool {
		return st.On && len(st.Programs) == 1 && st.Programs[0].LocalPort == port && !st.Busy
	})

	data := strings.Repeat("x", 5000)
	c, err := net.DialTimeout("tcp", addr("127.0.0.1", port), 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	_ = c.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := c.Write([]byte(data)); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len(data))
	if _, err := io.ReadFull(c, got); err != nil {
		t.Fatal(err)
	}
	c.Close()
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool { return st.Busy })

	advance(61 * time.Second)
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool { return st.On && !st.Busy })
}

// Only the ports in the shared list are ever opened, whatever gpu-on says.
func TestGPUUnknownPortNeverOpened(t *testing.T) {
	echo := startEchoServer(t)
	dir := t.TempDir()
	port, probe := freePort(t), freePort(t)
	s := newTestShare(t, dir, []sharedProgram{{ID: "probe", Port: port}}, echo, 20*time.Millisecond, 50*time.Millisecond)
	var mu sync.Mutex
	var asked []int
	orig := s.listen
	s.listen = func(p int) (net.Listener, error) {
		mu.Lock()
		asked = append(asked, p)
		mu.Unlock()
		return orig(p)
	}
	startTestShare(t, s)
	if err := os.WriteFile(filepath.Join(dir, gpuOnFileName), []byte(strconv.Itoa(probe)), 0o600); err != nil {
		t.Fatal(err)
	}
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool {
		return st.On && len(st.Programs) == 1 && st.Programs[0].LocalPort == port
	})
	if nc, err := net.DialTimeout("tcp", addr("127.0.0.1", probe), 200*time.Millisecond); err == nil {
		nc.Close()
		t.Fatal("opened a port that is not in the shared list")
	}
	mu.Lock()
	defer mu.Unlock()
	for _, p := range asked {
		if p != port {
			t.Fatalf("asked to open unknown port %d", p)
		}
	}
	if len(asked) == 0 {
		t.Fatal("never asked to open the shared port")
	}

	def := newGPUShare(&Link{Dir: dir}, nil)
	if len(def.programs) != len(sharedPrograms) {
		t.Fatalf("default programs %d, want %d", len(def.programs), len(sharedPrograms))
	}
}

// gpu.json is written whole, 0600, and only when something changed.
func TestGPUStatusNotRewrittenWithoutChange(t *testing.T) {
	echo := startEchoServer(t)
	dir := t.TempDir()
	port := freePort(t)
	path := filepath.Join(dir, gpuStatusFile)
	off := `{"on":false,"busy":false,"programs":[]}`
	if err := os.WriteFile(path, []byte(off), 0o600); err != nil {
		t.Fatal(err)
	}
	long := time.Now().Add(-time.Hour)
	if err := os.Chtimes(path, long, long); err != nil {
		t.Fatal(err)
	}
	s := newTestShare(t, dir, []sharedProgram{{ID: "probe", Port: port}}, echo, 20*time.Millisecond, 50*time.Millisecond)
	startTestShare(t, s)
	time.Sleep(100 * time.Millisecond)
	after, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if !after.ModTime().After(long) {
		t.Fatal("gpu.json of an earlier link was not written afresh")
	}
	if err := os.WriteFile(filepath.Join(dir, gpuOnFileName), []byte("on"), 0o600); err != nil {
		t.Fatal(err)
	}
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool {
		return st.On && len(st.Programs) == 1 && st.Programs[0].LocalPort == port
	})
	checkStable := func(what string) {
		t.Helper()
		fi1, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		b1, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		time.Sleep(150 * time.Millisecond)
		fi2, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		b2, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(b1, b2) || !fi1.ModTime().Equal(fi2.ModTime()) {
			t.Fatalf("%s: gpu.json was rewritten without a change", what)
		}
		if perm := fi2.Mode().Perm(); perm != 0o600 {
			t.Errorf("%s: gpu.json mode %o, want 600", what, perm)
		}
	}
	checkStable("on")

	if err := os.Remove(filepath.Join(dir, gpuOnFileName)); err != nil {
		t.Fatal(err)
	}
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool { return !st.On && len(st.Programs) == 0 })
	checkStable("off")
}

// When the link stops while sharing is on, its listeners close and gpu.json says off.
func TestGPUOffWhenLinkEnds(t *testing.T) {
	echo := startEchoServer(t)
	dir := t.TempDir()
	port := freePort(t)
	s := newTestShare(t, dir, []sharedProgram{{ID: "probe", Port: port}}, echo, 20*time.Millisecond, 50*time.Millisecond)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	s.start(ctx)
	if err := os.WriteFile(filepath.Join(dir, gpuOnFileName), []byte("on"), 0o600); err != nil {
		t.Fatal(err)
	}
	waitGPUStatus(t, dir, 3*time.Second, func(st gpuStatus) bool {
		return st.On && len(st.Programs) == 1 && st.Programs[0].LocalPort == port
	})
	// gpu-on stays on disk; the link ending must close everything anyway.
	cancel()
	waitGPUFile(t, filepath.Join(dir, gpuStatusFile), `{"on":false,"busy":false,"programs":[]}`, 3*time.Second)
	if nc, err := net.DialTimeout("tcp", addr("127.0.0.1", port), 200*time.Millisecond); err == nil {
		nc.Close()
		t.Fatal("shared listener stayed open after the link ended")
	}
	_ = s.Close()
}

// UDP 47998 to 48000 belong to the main stream and are always refused.
func TestMainStreamUDPGuard(t *testing.T) {
	var mu sync.Mutex
	var logs []string
	l := &Link{Logf: func(f string, a ...any) {
		mu.Lock()
		logs = append(logs, fmt.Sprintf(f, a...))
		mu.Unlock()
	}}
	input := []int{47998, 47999, 48000, 48998, 47997, 48001, 48999, 49000, 49001}
	want := []int{48998, 47997, 48001, 48999, 49000, 49001}
	for _, side := range []string{"host", "client"} {
		got := l.filterUDP(input, side)
		if !slices.Equal(got, want) {
			t.Errorf("%s: got %v, want %v", side, got, want)
		}
	}
	if len(logs) != 6 {
		t.Fatalf("logged %d skips, want 6: %v", len(logs), logs)
	}
	for _, line := range logs {
		if !strings.Contains(line, "main stream") {
			t.Errorf("log does not say why: %q", line)
		}
	}
	for _, p := range []int{47998, 47999, 48000} {
		if !isMainStreamUDP(p) {
			t.Errorf("%d not refused", p)
		}
	}
	for _, p := range []int{47997, 48001, 48998} {
		if isMainStreamUDP(p) {
			t.Errorf("%d wrongly refused", p)
		}
	}
	if !slices.Equal(defaultUDP, []int{48998, 48999, 49000, 49001}) {
		t.Errorf("defaultUDP changed: %v", defaultUDP)
	}
	if !slices.Equal(defaultTCP, []int{47811, 48984, 48989, 49010}) {
		t.Errorf("defaultTCP changed: %v", defaultTCP)
	}
}

// A port that cannot be opened does not end the link unless it is the clipboard or games port.
func TestOpenClientOptionalPortFailureKeepsLinkAlive(t *testing.T) {
	for _, p := range []int{47811, gamesPort} {
		if !requiredClientPort(p) {
			t.Errorf("%d should be required", p)
		}
	}
	if requiredClientPort(48984) || requiredClientPort(48998) || requiredClientPort(49010) {
		t.Error("second display port treated as required")
	}

	blocker, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer blocker.Close()
	taken := blocker.Addr().(*net.TCPAddr).Port
	free := freePort(t)
	var mu sync.Mutex
	var logs []string
	dir := t.TempDir()
	l := &Link{
		Mode: modeClient, Dir: dir, LocalAddr: "127.0.0.1",
		TCP: []int{taken, free}, UDP: []int{47998, 47999, 48000},
		Logf: func(f string, a ...any) {
			mu.Lock()
			logs = append(logs, fmt.Sprintf(f, a...))
			mu.Unlock()
		},
	}
	ctx, cancel := context.WithCancel(context.Background())
	var closers []io.Closer
	var closeMu sync.Mutex
	keep := func(c io.Closer) {
		closeMu.Lock()
		closers = append(closers, c)
		closeMu.Unlock()
	}
	t.Cleanup(func() {
		cancel()
		closeMu.Lock()
		defer closeMu.Unlock()
		for _, c := range closers {
			_ = c.Close()
		}
	})
	if err := l.openClient(ctx, nil, nil, keep); err != nil {
		t.Fatalf("optional port failure ended the link: %v", err)
	}
	// The free optional port was opened (ours would block a second bind).
	if dup, err := net.Listen("tcp", addr("127.0.0.1", free)); err == nil {
		dup.Close()
		t.Fatal("free optional port was not opened")
	}
	mu.Lock()
	joined := strings.Join(logs, "\n")
	mu.Unlock()
	if !strings.Contains(joined, "skipped") {
		t.Errorf("taken port was not logged: %s", joined)
	}
	for _, p := range []int{47998, 47999, 48000} {
		if !strings.Contains(joined, strconv.Itoa(p)) {
			t.Errorf("main stream udp %d was not logged as skipped: %s", p, joined)
		}
	}
	if strings.Contains(joined, "belongs to the main stream") == false {
		t.Errorf("main stream skip not logged: %s", joined)
	}
}

// A failed required port still fails the link.
func TestOpenClientRequiredPortFailure(t *testing.T) {
	var blocker net.Listener
	var port int
	for _, p := range []int{gamesPort, 47811} {
		ln, err := net.Listen("tcp", addr("127.0.0.1", p))
		if err == nil {
			blocker, port = ln, p
			break
		}
	}
	if blocker == nil {
		t.Skip("both required ports are already in use")
	}
	defer blocker.Close()
	l := &Link{Mode: modeClient, Dir: t.TempDir(), LocalAddr: "127.0.0.1", TCP: []int{port},
		Logf: func(string, ...any) {}}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var closers []io.Closer
	err := l.openClient(ctx, nil, nil, func(c io.Closer) { closers = append(closers, c) })
	for _, c := range closers {
		_ = c.Close()
	}
	if err == nil {
		t.Fatal("failed required port did not end the link")
	}
}
