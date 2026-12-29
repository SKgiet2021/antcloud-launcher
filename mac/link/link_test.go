package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"tailscale.com/envknob"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
)

// The fake cloud PC's programs listen on 127.0.0.2, and the PC side opens the
// same ports on 127.0.0.1, so both ends fit on one computer.
const (
	pcAddr = "127.0.0.1"
)

// WSL shares its ports with Windows, so the two runs use different ones.
// A Mac has no 127.0.0.2, so the fake cloud PC uses the IPv6 loopback there.
var cloudAddr = func() string {
	if runtime.GOOS == "darwin" {
		return "::1"
	}
	return "127.0.0.2"
}()

func testPort(p int) int {
	if runtime.GOOS != "windows" {
		return p + 1000
	}
	return p
}

func TestMain(m *testing.M) {
	os.Setenv("IN_TS_TEST", "1")
	// By default everything goes through the relay path, which opens no port to
	// the network, so Windows Firewall has nothing to ask about.
	// LINK_TEST_DIRECT=1 tests the direct path.
	if os.Getenv("LINK_TEST_DIRECT") == "" {
		envknob.Setenv("TS_DEBUG_ALWAYS_USE_DERP", "1")
	}
	envknob.Setenv("TS_DISABLE_PORTMAPPER", "1")
	envknob.SetNoLogsNoSupport()
	netns.SetEnabled(false)
	os.Exit(m.Run())
}

func startServer(t *testing.T, sameUser bool) string {
	t.Helper()
	control := &testcontrol.Server{
		DERPMap:          integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1"),
		DNSConfig:        &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain:   "tail-scale.ts.net",
		AllNodesSameUser: sameUser,
		Logf:             logger.Discard,
	}
	control.HTTPTestServer = httptest.NewUnstartedServer(control)
	control.HTTPTestServer.Start()
	t.Cleanup(control.HTTPTestServer.Close)
	return control.HTTPTestServer.URL
}

func startLink(t *testing.T, mode, dir, url string, tcp, udp []int) (*Link, func()) {
	t.Helper()
	addr := cloudAddr
	if mode == modeClient {
		addr = pcAddr
	}
	l := &Link{Mode: mode, Dir: dir, LocalAddr: addr, ControlURL: url, TCP: tcp, UDP: udp,
		Logf: func(f string, a ...any) { t.Logf(mode+": "+f, a...) }}
	return l, runLink(t, l)
}

func runLink(t *testing.T, l *Link) (stop func()) {
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { defer close(done); _ = l.Run(ctx) }()
	stopped := false
	stop = func() {
		if !stopped {
			stopped = true
			cancel()
			<-done
		}
	}
	t.Cleanup(stop)
	return stop
}

func waitState(t *testing.T, l *Link, want string, limit time.Duration) {
	t.Helper()
	end := time.Now().Add(limit)
	for time.Now().Before(end) {
		if l.Status().State == want {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("%s: state is %+v, want %s", l.Mode, l.Status(), want)
}

// Both sides need the same account, so each one shows which it has. The log does not.
func TestStatusNamesTheAccountAndTheLogDoesNot(t *testing.T) {
	var mu sync.Mutex
	var logged strings.Builder
	l := &Link{Mode: modeClient, Dir: t.TempDir(), LocalAddr: pcAddr, ControlURL: startServer(t, true),
		Logf: func(f string, a ...any) {
			mu.Lock()
			defer mu.Unlock()
			fmt.Fprintf(&logged, f+"\n", a...)
		}}
	stop := runLink(t, l)
	waitState(t, l, stateWaiting, 60*time.Second)
	account := l.Status().Account
	stop()
	if !strings.Contains(account, "@") {
		t.Fatalf("account is %q", account)
	}
	if l.Status().Account != "" {
		t.Fatal("a closed link still names an account")
	}
	if strings.Contains(logged.String(), account) {
		t.Fatalf("the log names the account:\n%s", logged.String())
	}
}

func addr(host string, port int) string { return net.JoinHostPort(host, strconv.Itoa(port)) }

func echoTCP(t *testing.T, port int) {
	t.Helper()
	ln, err := net.Listen("tcp", addr(cloudAddr, port))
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
			go func() { defer c.Close(); _, _ = io.Copy(c, c) }()
		}
	}()
}

// One full round trip of a clipboard-style message.
func tcpEcho(port int, msg []byte) error {
	c, err := net.DialTimeout("tcp", addr(pcAddr, port), 3*time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(12 * time.Second))
	if _, err := c.Write(msg); err != nil {
		return err
	}
	got := make([]byte, len(msg))
	if _, err := io.ReadFull(c, got); err != nil {
		return err
	}
	if !bytes.Equal(got, msg) {
		return io.ErrUnexpectedEOF
	}
	return nil
}

func eventually(t *testing.T, limit time.Duration, what string, f func() error) time.Duration {
	t.Helper()
	start := time.Now()
	var err error
	for time.Since(start) < limit {
		if err = f(); err == nil {
			return time.Since(start)
		}
		time.Sleep(200 * time.Millisecond)
	}
	t.Fatalf("%s: %v", what, err)
	return 0
}

func adapters(t *testing.T) map[string]string {
	t.Helper()
	ifs, err := net.Interfaces()
	if err != nil {
		t.Fatal(err)
	}
	m := map[string]string{}
	for _, i := range ifs {
		as, _ := i.Addrs()
		s := ""
		for _, a := range as {
			s += a.String() + " "
		}
		m[i.Name] = s
	}
	return m
}

func TestLinkEndToEnd(t *testing.T) {
	before := adapters(t)
	url := startServer(t, true)
	clip, video := testPort(47811), testPort(48998)
	hostDir, pcDir := t.TempDir(), t.TempDir()
	echoTCP(t, clip)

	host, stopHost := startLink(t, modeHost, hostDir, url, []int{clip}, []int{video})
	pc, _ := startLink(t, modeClient, pcDir, url, []int{clip}, []int{video})
	waitState(t, pc, stateConnected, 30*time.Second)
	waitState(t, host, stateConnected, 30*time.Second)

	msg := append(binary.BigEndian.AppendUint32(nil, 17), []byte("hello from the PC")...)
	t.Logf("first message after %v", eventually(t, 15*time.Second, "clipboard", func() error { return tcpEcho(clip, msg) }))

	t.Run("no new adapter or address", func(t *testing.T) {
		after := adapters(t)
		for name, a := range after {
			if old, ok := before[name]; !ok || old != a {
				t.Errorf("adapter %q changed: %q -> %q", name, old, a)
			}
		}
		if len(after) != len(before) {
			t.Errorf("%d adapters before, %d now", len(before), len(after))
		}
	})

	t.Run("large transfer arrives intact", func(t *testing.T) {
		data := make([]byte, 24<<20)
		_, _ = rand.Read(data)
		c, err := net.Dial("tcp", addr(pcAddr, clip))
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		_ = c.SetDeadline(time.Now().Add(40 * time.Second))
		go func() { _, _ = c.Write(data); _ = c.(*net.TCPConn).CloseWrite() }()
		h := sha256.New()
		start := time.Now()
		n, err := io.Copy(h, c)
		if err != nil || n != int64(len(data)) || !bytes.Equal(h.Sum(nil), sum(data)) {
			t.Fatalf("got %d of %d bytes, err %v", n, len(data), err)
		}
		t.Logf("%.0f Mbps each way", float64(n)*8/1e6/time.Since(start).Seconds())
	})

	t.Run("video packets", func(t *testing.T) { videoTest(t, video) })

	t.Run("off switch and on again", func(t *testing.T) {
		if err := host.SetOff(true); err != nil {
			t.Fatal(err)
		}
		waitState(t, host, stateOff, 10*time.Second)
		if err := tcpEcho(clip, msg); err == nil {
			t.Fatal("still reachable while off")
		}
		if err := host.SetOff(false); err != nil {
			t.Fatal(err)
		}
		t.Logf("back after %v", eventually(t, 40*time.Second, "after on", func() error { return tcpEcho(clip, msg) }))
	})

	t.Run("cloud PC restarts", func(t *testing.T) {
		stopHost()
		if err := tcpEcho(clip, msg); err == nil {
			t.Fatal("still reachable after stop")
		}
		startLink(t, modeHost, hostDir, url, []int{clip}, []int{video})
		t.Logf("back after %v", eventually(t, 40*time.Second, "after restart", func() error { return tcpEcho(clip, msg) }))
	})
}

func sum(b []byte) []byte { s := sha256.Sum256(b); return s[:] }

// videoTest plays the part of Apollo: the PC sends one small packet, then the
// cloud side streams 20 Mbps at 60 frames a second in bursts, with a large
// frame every second, the way real video arrives.
func videoTest(t *testing.T, port int) {
	const size, seconds, fps = 1256, 8, 60
	srv, err := net.ListenPacket("udp", addr(cloudAddr, port))
	if err != nil {
		t.Fatal(err)
	}
	defer srv.Close()
	c, err := net.Dial("udp", addr(pcAddr, port))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_ = c.(*net.UDPConn).SetReadBuffer(4 << 20)

	ping := make(chan net.Addr, 1)
	go func() {
		b := make([]byte, 2000)
		if _, from, err := srv.ReadFrom(b); err == nil {
			ping <- from
		}
	}()
	var to net.Addr
	eventually(t, 10*time.Second, "video ping", func() error {
		_, _ = c.Write([]byte("PING"))
		select {
		case to = <-ping:
			return nil
		case <-time.After(300 * time.Millisecond):
			return os.ErrDeadlineExceeded
		}
	})

	var got, badOrder atomic.Int64
	var worst atomic.Int64
	done := make(chan struct{})
	go func() {
		defer close(done)
		b := make([]byte, 2000)
		last := int64(-1)
		for {
			_ = c.SetReadDeadline(time.Now().Add(1500 * time.Millisecond))
			n, err := c.Read(b)
			if err != nil {
				return
			}
			if n != size {
				continue
			}
			got.Add(1)
			seq := int64(binary.BigEndian.Uint64(b))
			if seq < last {
				badOrder.Add(1)
			}
			last = seq
			if d := time.Now().UnixNano() - int64(binary.BigEndian.Uint64(b[8:])); d > worst.Load() {
				worst.Store(d)
			}
		}
	}()

	sent := int64(0)
	pkt := make([]byte, size)
	tick := time.NewTicker(time.Second / fps)
	defer tick.Stop()
	for f := range seconds * fps {
		<-tick.C
		count := 33 // about 20 Mbps
		if f%fps == 0 {
			count = 200 // a full picture, 250 KB at once
		}
		for range count {
			binary.BigEndian.PutUint64(pkt, uint64(sent))
			binary.BigEndian.PutUint64(pkt[8:], uint64(time.Now().UnixNano()))
			_, _ = srv.WriteTo(pkt, to)
			sent++
		}
	}
	<-done
	lost := float64(sent-got.Load()) * 100 / float64(sent)
	t.Logf("sent %d, received %d, lost %.2f%%, late order %d, worst added delay %v",
		sent, got.Load(), lost, badOrder.Load(), time.Duration(worst.Load()).Round(time.Millisecond))
	limit := 0.5
	if os.Getenv("LINK_TEST_DIRECT") == "" {
		// Tailscale's shared relays queue only 32 packets per device, so they
		// drop part of every large frame (8 to 16 % here). Fine for the
		// clipboard, not for video: the backup road needs a UDP peer relay.
		limit = 25
	}
	if lost > limit {
		t.Errorf("lost %.2f%% of the video", lost)
	}
}

// A boot with no stream: the link must open nothing. Then the stream starts,
// and later it ends.
func TestWaitsForTheStream(t *testing.T) {
	url := startServer(t, true)
	port := testPort(49010)
	echoTCP(t, port)
	var stream atomic.Bool
	dir := t.TempDir()
	host := &Link{Mode: modeHost, Dir: dir, LocalAddr: cloudAddr, ControlURL: url, TCP: []int{port},
		Logf:  func(f string, a ...any) { t.Logf("host: "+f, a...) },
		Ready: stream.Load, Settle: 2 * time.Second, Quiet: 3 * time.Second}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { defer close(done); _ = host.Run(ctx) }()
	t.Cleanup(func() { cancel(); <-done })

	waitState(t, host, stateIdle, 3*time.Second)
	time.Sleep(4 * time.Second)
	if host.Status().State != stateIdle {
		t.Fatalf("did something without a stream: %+v", host.Status())
	}
	if _, err := os.Stat(filepath.Join(dir, "node")); err == nil {
		t.Fatal("the network part was started without a stream")
	}

	startLink(t, modeClient, t.TempDir(), url, []int{port}, nil)
	stream.Store(true)
	start := time.Now()
	eventually(t, 25*time.Second, "after the stream started", func() error { return tcpEcho(port, []byte("hi")) })
	if time.Since(start) < host.Settle {
		t.Error("did not wait for the stream to settle")
	}

	stream.Store(false)
	waitState(t, host, stateIdle, 10*time.Second)
	if err := tcpEcho(port, []byte("hi")); err == nil {
		t.Error("still reachable after the stream ended")
	}
}

func TestOtherAccountIsRefused(t *testing.T) {
	url := startServer(t, false) // every device belongs to a different person
	port := testPort(47811)
	echoTCP(t, port)
	host, _ := startLink(t, modeHost, t.TempDir(), url, []int{port}, nil)
	waitState(t, host, stateWaiting, 30*time.Second)

	stranger := newNode(t, url, "stranger")
	st, err := stranger.lc.Status(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	var ip string
	for _, p := range st.Peer {
		if isNode(p, hostNodeName) {
			ip = p.TailscaleIPs[0].String()
		}
	}
	if ip == "" {
		t.Fatal("the stranger cannot see the host, so this test proves nothing")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	c, err := stranger.srv.Dial(ctx, "tcp", addr(ip, port))
	if err != nil {
		t.Fatalf("expected to connect and be hung up on, got %v", err)
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(5 * time.Second))
	_, _ = c.Write([]byte("let me in"))
	b := make([]byte, 16)
	if n, err := c.Read(b); err == nil {
		t.Fatalf("a stranger got an answer: %q", b[:n])
	} else if ne, ok := err.(net.Error); ok && ne.Timeout() {
		t.Fatal("the stranger was left connected")
	}
}

func TestOffSwitchIsRemembered(t *testing.T) {
	l := &Link{Dir: t.TempDir(), Logf: t.Logf}
	if l.IsOff() {
		t.Fatal("off before anyone asked")
	}
	if err := l.SetOff(true); err != nil || !(&Link{Dir: l.Dir}).IsOff() {
		t.Fatalf("not remembered: %v", err)
	}
	if err := l.SetOff(false); err != nil || l.IsOff() {
		t.Fatalf("not turned on: %v", err)
	}
	if err := l.SetOff(false); err != nil {
		t.Fatalf("turning on twice: %v", err)
	}
}

func TestStatusFileIsOnlyWrittenWhenSomethingChanges(t *testing.T) {
	l := &Link{Dir: t.TempDir(), Logf: func(string, ...any) {}}
	path := filepath.Join(l.Dir, statusFileName)
	s := Status{State: stateConnected, Peer: "cloud", Direct: true, PingMs: 12}
	l.setStatus(s)
	first, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}

	time.Sleep(10 * time.Millisecond)
	l.setStatus(s)
	second, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(first, second) {
		t.Fatalf("status file rewritten for time alone: %s -> %s", first, second)
	}

	l.setStatus(Status{State: stateConnected, Peer: "cloud", Direct: true, PingMs: 99})
	changed, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Equal(first, changed) {
		t.Fatal("changed status was not written")
	}
}

func TestHTTPServerTimeLimitsFitTheLongestAnswer(t *testing.T) {
	s := gamesHTTPServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	if s.ReadTimeout <= 0 || s.ReadTimeout > 30*time.Second {
		t.Errorf("read timeout %v does not fit a small body without holding a connection", s.ReadTimeout)
	}
	if s.WriteTimeout <= s.ReadTimeout || s.WriteTimeout < 2*time.Minute {
		t.Errorf("write timeout %v is too short for the pairing question", s.WriteTimeout)
	}
	if s.ReadHeaderTimeout <= 0 || s.IdleTimeout <= 0 {
		t.Errorf("header or idle timeout missing: %v %v", s.ReadHeaderTimeout, s.IdleTimeout)
	}
}

// A sender whose check is still running must not hold up the UDP loop, and a
// refused sender is not asked again for 30 seconds.
func TestUDPChecksDoNotHoldUpTheLoop(t *testing.T) {
	if udpRefusedFor != 30*time.Second {
		t.Fatalf("refused UDP sender remembered for %v, want 30 s", udpRefusedFor)
	}
	pc, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	c1, err := net.Dial("udp", pc.LocalAddr().String())
	if err != nil {
		pc.Close()
		t.Fatal(err)
	}
	c2, err := net.Dial("udp", pc.LocalAddr().String())
	if err != nil {
		pc.Close()
		c1.Close()
		t.Fatal(err)
	}
	a2 := c2.LocalAddr().String()
	started2 := make(chan struct{}, 1)
	block2 := make(chan struct{})
	finished2 := make(chan struct{}, 4)
	var allowCalls atomic.Int32
	allow := func(addr net.Addr) bool {
		allowCalls.Add(1)
		if addr.String() == a2 {
			select {
			case started2 <- struct{}{}:
			default:
			}
			<-block2
			select {
			case finished2 <- struct{}{}:
			default:
			}
			return false
		}
		return true
	}
	dials := make(chan net.Conn, 4)
	dial := func(context.Context) (net.Conn, error) {
		a, b := net.Pipe()
		dials <- b
		return a, nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		serveUDP(ctx, pc, allow, dial, func(string, ...any) {})
		close(done)
	}()
	t.Cleanup(func() {
		cancel()
		pc.Close()
		select {
		case <-done:
		case <-time.After(2 * time.Second):
		}
		c1.Close()
		c2.Close()
		for {
			select {
			case p := <-dials:
				p.Close()
			default:
				return
			}
		}
	})
	send := func(c net.Conn, s string) { _, _ = c.Write([]byte(s)) }

	send(c1, "knock") // the first packet only starts the check
	var peer1 net.Conn
	select {
	case peer1 = <-dials:
	case <-time.After(3 * time.Second):
		t.Fatal("sender 1 was never allowed and dialed")
	}
	got := ""
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		send(c1, "hello")
		_ = peer1.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
		b := make([]byte, 32)
		n, err := peer1.Read(b)
		if err == nil {
			got = string(b[:n])
			break
		}
	}
	if got != "hello" {
		t.Fatalf("sender 1 packet was %q, want hello (a2 %s, allow %d)", got, a2, allowCalls.Load())
	}

	send(c2, "first")
	select {
	case <-started2:
	case <-time.After(3 * time.Second):
		t.Fatal("sender 2 check never started")
	}
	send(c2, "second")
	send(c1, "during")
	_ = peer1.SetReadDeadline(time.Now().Add(1 * time.Second))
	b := make([]byte, 32)
	n, err := peer1.Read(b)
	if err != nil || string(b[:n]) != "during" {
		t.Fatalf("sender 1 while sender 2 was checked: %q %v", b[:n], err)
	}
	if allowCalls.Load() != 2 {
		t.Fatalf("allow called %d times while sender 2 was pending, want 2", allowCalls.Load())
	}
	select {
	case p := <-dials:
		t.Fatalf("sender 2 was dialed while its check was running: %v", p.RemoteAddr())
	default:
	}

	close(block2)
	select {
	case <-finished2:
	case <-time.After(2 * time.Second):
		t.Fatal("sender 2 check did not finish")
	}
	time.Sleep(50 * time.Millisecond)
	for i := 0; i < 5; i++ {
		send(c2, "refused")
	}
	time.Sleep(150 * time.Millisecond)
	if allowCalls.Load() != 2 {
		t.Fatalf("refused sender was checked again within 30 s: allow called %d times", allowCalls.Load())
	}
	select {
	case p := <-dials:
		t.Fatalf("refused sender was dialed: %v", p.RemoteAddr())
	default:
	}
}

// holdConn blocks until closed; it stands in for the local program behind a
// raw TCP port so that the test can keep connections open.
type holdConn struct {
	closed chan struct{}
	done   atomic.Bool
}

func newHoldConn() *holdConn {
	return &holdConn{closed: make(chan struct{})}
}

func (h *holdConn) stop() {
	if !h.done.Swap(true) {
		close(h.closed)
	}
}
func (h *holdConn) Read([]byte) (int, error) {
	<-h.closed
	return 0, io.EOF
}

func (h *holdConn) Write(b []byte) (int, error) {
	return len(b), nil
}

func (h *holdConn) Close() error {
	h.stop()
	return nil
}

func (h *holdConn) CloseWrite() error {
	return h.Close()
}

func (h *holdConn) LocalAddr() net.Addr {
	return nil
}

func (h *holdConn) RemoteAddr() net.Addr {
	return nil
}

func (h *holdConn) SetDeadline(time.Time) error {
	return nil
}

func (h *holdConn) SetReadDeadline(time.Time) error {
	return nil
}

func (h *holdConn) SetWriteDeadline(time.Time) error {
	return nil
}

// Each listener handles at most 64 connections at once; a new one waits until
// one old connection ends.
func TestTCPListenerStopsAtSixtyFour(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	var allowed atomic.Int32
	var dialed atomic.Int32
	allow := func(net.Addr) bool { allowed.Add(1); return true }
	dial := func(context.Context) (net.Conn, error) {
		dialed.Add(1)
		return newHoldConn(), nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		serveTCP(ctx, ln, allow, dial, func(string, ...any) {})
		close(done)
	}()
	var clients []net.Conn
	t.Cleanup(func() {
		cancel()
		ln.Close()
		for _, c := range clients {
			c.Close()
		}
		select {
		case <-done:
		case <-time.After(2 * time.Second):
		}
	})
	for i := 0; i < tcpMaxConns+1; i++ {
		c, err := net.DialTimeout("tcp", ln.Addr().String(), 2*time.Second)
		if err != nil {
			t.Fatalf("connection %d: %v", i, err)
		}
		clients = append(clients, c)
	}
	waitCount := func(want int32) {
		t.Helper()
		for deadline := time.Now().Add(3 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
			if allowed.Load() == want {
				return
			}
			if allowed.Load() > want {
				t.Fatalf("allowed %d connections, want at most %d", allowed.Load(), want)
			}
		}
		t.Fatalf("allowed %d connections, want %d", allowed.Load(), want)
	}
	waitCount(tcpMaxConns)
	time.Sleep(100 * time.Millisecond)
	if allowed.Load() != tcpMaxConns || dialed.Load() != tcpMaxConns {
		t.Fatalf("over the limit: allowed %d dialed %d, want %d", allowed.Load(), dialed.Load(), tcpMaxConns)
	}
	clients[0].Close()
	waitCount(tcpMaxConns + 1)
}

func TestTheLinkStaysWithOneCloudPC(t *testing.T) {
	now := time.Now()
	pc := func(id string, online bool, age time.Duration) *ipnstate.PeerStatus {
		return &ipnstate.PeerStatus{ID: tailcfg.StableNodeID(id), HostName: hostNodeName, UserID: 7,
			Online: online, Created: now.Add(-age)}
	}
	status := func(peers ...*ipnstate.PeerStatus) *ipnstate.Status {
		st := &ipnstate.Status{Self: &ipnstate.PeerStatus{UserID: 7}, Peer: map[key.NodePublic]*ipnstate.PeerStatus{}}
		for _, p := range peers {
			st.Peer[key.NewNode().Public()] = p
		}
		return st
	}
	l := &Link{}
	for i, c := range []struct {
		st   *ipnstate.Status
		want tailcfg.StableNodeID
	}{
		{status(pc("a", true, 9*time.Hour), pc("b", false, time.Hour)), "a"},
		{status(pc("a", true, 9*time.Hour), pc("b", true, time.Hour)), "a"}, // the newer one does not take over
		{status(pc("a", false, 9*time.Hour), pc("b", true, time.Hour)), "b"},
		{status(pc("a", true, 9*time.Hour), pc("b", true, time.Hour)), "b"},
	} {
		if got := l.host(c.st); got == nil || got.ID != c.want {
			t.Fatalf("step %d: got %v, want %s", i, got, c.want)
		}
	}
}

func TestAStatusThatCouldNotBeWrittenIsWrittenLater(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "link")
	l := &Link{Dir: dir, Logf: t.Logf}
	waiting := Status{State: stateWaiting}
	l.setStatus(waiting) // no folder yet
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	l.setStatus(waiting)
	if b, err := os.ReadFile(filepath.Join(dir, statusFileName)); err != nil || !strings.Contains(string(b), stateWaiting) {
		t.Fatalf("%s %v", b, err)
	}
}

func TestTheLogGetsNoAddressesOrPaths(t *testing.T) {
	for _, err := range []error{
		&net.OpError{Op: "dial", Net: "tcp", Addr: &net.TCPAddr{IP: net.IPv4(100, 64, 1, 2), Port: 5}, Err: errors.New("refused by 100.64.1.2:5")},
		&os.PathError{Op: "open", Path: "/Users/someone/Secret.txt", Err: errors.New("refused")},
		errors.New("refused fd7a:115c:a1e0::1"),
	} {
		if s := safeErr(err); !strings.Contains(s, "refused") || strings.Contains(s, "100.64") ||
			strings.Contains(s, "Secret") || strings.Contains(s, "fd7a") {
			t.Errorf("%q", s)
		}
	}
}
