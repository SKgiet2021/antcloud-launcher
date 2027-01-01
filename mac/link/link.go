// Package main is Antcloud Link: a small program that lets the PC reach a few
// ports on the cloud PC. It joins the user's private Tailscale network from
// inside this process only, so Windows gets no network adapter, no extra
// address, no route and no DNS change.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

const (
	modeHost   = "host"   // runs on the cloud PC, hands traffic to its local programs
	modeClient = "client" // runs on the user's PC, opens the same ports on 127.0.0.1

	hostNodeName   = "antcloud-link-host"
	clientNodeName = "antcloud-link-pc"

	offFileName    = "off"
	statusFileName = "status.json"

	udpIdle        = 2 * time.Minute
	udpMaxSessions = 64
	udpRefusedFor  = 30 * time.Second
	udpMaxChecks   = 8
	localUDPBuffer = 4 << 20
	dialTimeout    = 8 * time.Second
	checkEvery     = 10 * time.Second
	whoIsMax       = 8
	tcpMaxConns    = 64

	// The pairing question waits for a person, so writing its answer may take
	// minutes; reading a request body of 4 KB should not.
	httpReadTimeout  = 10 * time.Second
	httpWriteTimeout = 5 * time.Minute
)

// The second display (Apollo) and the clipboard agent. Apart from these and the
// list of games, nothing on the cloud PC can be reached through the link.
var (
	defaultTCP = []int{47811, 48984, 48989, 49010}
	defaultUDP = []int{48998, 48999, 49000, 49001}
)

const (
	stateOff       = "off"
	stateIdle      = "idle" // nothing opened: no stream is running
	stateStarting  = "starting"
	stateSignIn    = "sign-in"
	stateWaiting   = "waiting" // signed in, the other PC is not online
	stateConnected = "connected"
	stateError     = "error"
)

// Status is what the tray shows and what status.json holds.
type Status struct {
	State  string `json:"state"`
	Detail string `json:"detail,omitempty"`
	URL    string `json:"signInUrl,omitempty"`
	Peer   string `json:"peer,omitempty"`
	// The account this side is signed in to. Both sides need the same one.
	Account string    `json:"account,omitempty"`
	Direct  bool      `json:"direct"`
	PingMs  int       `json:"pingMs,omitempty"`
	At      time.Time `json:"at"`
}

// Link runs one side of the connection.
type Link struct {
	Mode       string
	Dir        string
	LocalAddr  string // host: where the programs listen; client: where ports are opened
	ControlURL string // empty means Tailscale's own server
	TCP, UDP   []int
	Games      *Library   // host only: answered from inside the link, on no local port
	Files      *Files     // host only: receives files from the Mac
	Outbox     *Outbox    // host only: hands files from the PC to the Mac
	Downloads  *Downloads // host only: says whether Steam or Epic is downloading
	GamesPort  int        // games list port for tests; 0 means gamesPort
	Logf       func(string, ...any)

	// Ready, when set, tells whether the main stream is running. Until it is,
	// the link opens nothing at all, so it cannot get in the way of a boot or
	// of anyone else working on the PC.
	Ready  func() bool
	Settle time.Duration // wait after the stream appears
	Quiet  time.Duration // keep going this long after it disappears

	force     atomic.Bool // the user chose not to wait
	lastReady time.Time   // only used by the Run goroutine

	mu     sync.Mutex
	status Status
	saved  bool                 // status.json holds this status
	pinned tailcfg.StableNodeID // client: the cloud PC in use
}

// StartNow skips the wait for the stream until the program closes.
func (l *Link) StartNow() { l.force.Store(true) }

// wanted tells whether the link may be up at this moment.
func (l *Link) wanted() bool {
	if l.IsOff() {
		return false
	}
	if l.Ready == nil || l.force.Load() {
		return true
	}
	if l.Ready() {
		l.lastReady = time.Now()
		return true
	}
	return !l.lastReady.IsZero() && time.Since(l.lastReady) < l.Quiet
}

func (l *Link) offPath() string { return filepath.Join(l.Dir, offFileName) }

// SetOff turns the link off or on. The choice survives a restart.
func (l *Link) SetOff(off bool) error {
	if off {
		return os.WriteFile(l.offPath(), []byte("off\r\n"), 0o600)
	}
	if err := os.Remove(l.offPath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

func (l *Link) IsOff() bool {
	_, err := os.Stat(l.offPath())
	return err == nil
}

func (l *Link) Status() Status {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.status
}

func (l *Link) setStatus(s Status) {
	s.At = time.Now()
	l.mu.Lock()
	old, saved := l.status, l.saved
	l.status = s
	l.mu.Unlock()
	old.At = s.At // the time always changes; compare everything else
	if old == s && saved {
		return
	}
	if old.State != s.State || old.Detail != s.Detail || old.Direct != s.Direct {
		l.Logf("state %s %s", s.State, s.Detail)
	}
	if b, err := json.MarshalIndent(s, "", "  "); err == nil {
		path := filepath.Join(l.Dir, statusFileName)
		// A file that could not be written is tried again with the next status:
		// an old sign-in link must not stay in it.
		ok := os.WriteFile(path+".tmp", b, 0o600) == nil && os.Rename(path+".tmp", path) == nil
		l.mu.Lock()
		l.saved = ok
		l.mu.Unlock()
	}
}

// Run keeps the link up until ctx ends, following the off switch.
func (l *Link) Run(ctx context.Context) error {
	defer func() {
		if l.Games != nil && l.Games.PC != nil {
			l.Games.PC.Close()
		}
	}()
	if err := os.MkdirAll(l.Dir, 0o700); err != nil {
		return err
	}
	var since time.Time // when the stream appeared
	for ctx.Err() == nil {
		if !l.wanted() {
			since = time.Time{}
			s := Status{State: stateIdle, Detail: "waiting for your stream"}
			if l.IsOff() {
				s = Status{State: stateOff}
			}
			if l.Status().State != s.State {
				l.setStatus(s)
			}
			sleep(ctx, time.Second)
			continue
		}
		if l.Ready != nil && !l.force.Load() {
			if since.IsZero() {
				since = time.Now()
				l.Logf("stream found")
			}
			if time.Since(since) < l.Settle {
				sleep(ctx, 500*time.Millisecond)
				continue
			}
		}
		l.setStatus(Status{State: stateStarting})
		if err := l.runOnce(ctx); err != nil && ctx.Err() == nil {
			l.setStatus(Status{State: stateError, Detail: err.Error()})
			sleep(ctx, 5*time.Second)
		}
	}
	l.setStatus(Status{State: stateOff, Detail: "closed"})
	return ctx.Err()
}

// runOnce holds one connection. It returns nil when the link is no longer wanted.
func (l *Link) runOnce(parent context.Context) error {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()

	name := hostNodeName
	if l.Mode == modeClient {
		name = clientNodeName
	}
	srv := &tsnet.Server{
		Dir:        filepath.Join(l.Dir, "node"),
		Hostname:   name,
		ControlURL: l.ControlURL,
		Logf:       func(string, ...any) {},
		UserLogf:   func(string, ...any) {}, // it would write the sign-in link to the log
	}
	if err := srv.Start(); err != nil {
		return fmt.Errorf("start: %w", err)
	}
	defer srv.Close()
	lc, err := srv.LocalClient()
	if err != nil {
		return err
	}
	lc.OmitAuth = true

	self, err := l.waitSignedIn(ctx, lc)
	if err != nil || self == nil {
		return err
	}

	var closers []io.Closer
	var closeOnce sync.Once
	closeAll := func() {
		closeOnce.Do(func() {
			for _, c := range closers {
				c.Close()
			}
		})
	}
	defer closeAll()
	keep := func(c io.Closer) { closers = append(closers, c) }

	if l.Mode == modeHost {
		err = l.openHost(ctx, srv, lc, keep)
	} else {
		err = l.openClient(ctx, srv, lc, keep)
	}
	if err != nil {
		return err
	}
	return l.watch(ctx, lc)
}

// waitSignedIn returns nil, nil if the link is no longer wanted.
func (l *Link) waitSignedIn(ctx context.Context, lc *local.Client) (*ipnstate.Status, error) {
	for {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if !l.wanted() {
			return nil, nil
		}
		st, err := lc.Status(ctx)
		if err == nil {
			switch {
			case st.BackendState == ipn.Running.String() && len(st.TailscaleIPs) > 0:
				return st, nil
			case st.BackendState == ipn.NeedsMachineAuth.String():
				l.setStatus(Status{State: stateSignIn, Detail: "approve this PC in the Tailscale admin page"})
			case st.AuthURL != "":
				if l.Status().URL != st.AuthURL {
					l.setStatus(Status{State: stateSignIn, Detail: "sign in needed", URL: st.AuthURL})
				}
			}
		}
		sleep(ctx, 2*time.Second)
	}
}

// watch reports who is connected and ends the run when the link is no longer wanted.
func (l *Link) watch(ctx context.Context, lc *local.Client) error {
	misses := 0
	next := time.Now()
	for {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if !l.wanted() {
			return nil
		}
		if time.Now().After(next) {
			next = time.Now().Add(checkEvery)
			st, err := lc.Status(ctx)
			switch {
			case err != nil:
				if misses++; misses >= 5 {
					return fmt.Errorf("status: %w", err)
				}
			case st.BackendState == ipn.NeedsLogin.String():
				return errors.New("signed out")
			default:
				misses = 0
				s := l.describe(ctx, lc, st)
				if st.Self != nil {
					s.Account = st.User[st.Self.UserID].LoginName
				}
				l.setStatus(s)
				if s.State != stateConnected {
					next = time.Now().Add(time.Second)
					if l.Mode == modeClient {
						if p := l.host(st); p == nil || !p.Online || len(p.TailscaleIPs) == 0 {
							// The cloud PC looks off: try every 5 seconds. Only the pace
							// depends on this, because "online" can also be unknown.
							next = time.Now().Add(5 * time.Second)
						}
					}
				}
			}
		}
		sleep(ctx, 500*time.Millisecond)
	}
}

// describe tells whether the other PC answers. The client side calls the cloud
// PC through the link itself, which also keeps the direct path open. The host
// side sees those calls as activity.
func (l *Link) describe(ctx context.Context, lc *local.Client, st *ipnstate.Status) Status {
	waiting := Status{State: stateWaiting, Detail: "the other PC does not answer"}
	if l.Mode == modeClient {
		p := l.host(st)
		if p == nil || len(p.TailscaleIPs) == 0 {
			return waiting
		}
		ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
		defer cancel()
		pr, err := lc.Ping(ctx, p.TailscaleIPs[0], tailcfg.PingTSMP)
		if err != nil || pr.Err != "" {
			return waiting
		}
		return Status{State: stateConnected, Peer: p.HostName, Direct: p.CurAddr != "",
			PingMs: int(pr.LatencySeconds*1000 + 0.5)}
	}
	for _, p := range st.Peer {
		// The PC may also come in through the normal Tailscale app, so any
		// active device of the same user counts.
		if p.Active && p.UserID == st.Self.UserID {
			return Status{State: stateConnected, Peer: p.HostName, Direct: p.CurAddr != ""}
		}
	}
	return waiting
}

// hostPeer picks the cloud PC. After a reinstall an old entry can remain in the
// list, so one that is online wins, then the newest one.
func hostPeer(st *ipnstate.Status) *ipnstate.PeerStatus {
	var best *ipnstate.PeerStatus
	for _, p := range st.Peer {
		if !isNode(p, hostNodeName) || p.UserID != st.Self.UserID {
			continue
		}
		if best == nil || (p.Online && !best.Online) ||
			(p.Online == best.Online && p.Created.After(best.Created)) {
			best = p
		}
	}
	return best
}

// host is the cloud PC this side talks to. While that one is online it stays
// the same: a second PC on the account must not get files or keys halfway.
func (l *Link) host(st *ipnstate.Status) *ipnstate.PeerStatus {
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, p := range st.Peer {
		if l.pinned != "" && p.ID == l.pinned && p.Online && isNode(p, hostNodeName) && p.UserID == st.Self.UserID {
			return p
		}
	}
	p := hostPeer(st)
	if p != nil && p.Online {
		l.pinned = p.ID
	}
	return p
}

// isNode matches the name even when the server added a number ("name-1").
func isNode(p *ipnstate.PeerStatus, want string) bool {
	return p.HostName == want || strings.HasPrefix(p.HostName, want+"-")
}

func (l *Link) openHost(ctx context.Context, srv *tsnet.Server, lc *local.Client, keep func(io.Closer)) error {
	allow := sameUser(ctx, lc)
	for _, port := range l.TCP {
		ln, err := srv.Listen("tcp", ":"+strconv.Itoa(port))
		if err != nil {
			return fmt.Errorf("tcp %d: %w", port, err)
		}
		keep(ln)
		target := net.JoinHostPort(l.LocalAddr, strconv.Itoa(port))
		go serveTCP(ctx, ln, allow, func(ctx context.Context) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "tcp", target)
		}, l.Logf)
	}
	for _, p := range sharedPrograms {
		ln, err := srv.Listen("tcp", ":"+strconv.Itoa(p.Port))
		if err != nil {
			l.Logf("shared %s port %d skipped: %s", p.ID, p.Port, safeErr(err))
			continue
		}
		keep(ln)
		target := net.JoinHostPort(l.LocalAddr, strconv.Itoa(p.Port))
		go serveTCP(ctx, ln, allow, func(ctx context.Context) (net.Conn, error) {
			dctx, cancel := context.WithTimeout(ctx, sharedDialWait)
			defer cancel()
			var d net.Dialer
			return d.DialContext(dctx, "tcp", target)
		}, l.Logf)
	}
	if l.Games != nil || l.Files != nil || l.Outbox != nil || l.Downloads != nil {
		port := l.GamesPort
		if port == 0 {
			port = gamesPort
		}
		ln, err := srv.Listen("tcp", ":"+strconv.Itoa(port))
		if err != nil {
			return fmt.Errorf("games: %w", err)
		}
		web := gamesHTTPServer(hostHandler(l, allow, port))
		web.BaseContext = func(net.Listener) context.Context { return ctx }
		keep(web)
		go web.Serve(limitListener(ln, tcpMaxConns))
	}
	ip4, _ := srv.TailscaleIPs()
	if !ip4.IsValid() {
		return errors.New("no address yet")
	}
	for _, port := range l.filterUDP(l.UDP, "host") {
		pc, err := srv.ListenPacket("udp", netip.AddrPortFrom(ip4, uint16(port)).String())
		if err != nil {
			return fmt.Errorf("udp %d: %w", port, err)
		}
		keep(pc)
		target := net.JoinHostPort(l.LocalAddr, strconv.Itoa(port))
		var gate *measureGate
		if port == measurePort && l.Games != nil && l.Games.PC != nil {
			gate = &l.Games.PC.measurement
		}
		go forwardUDP(ctx, pc, allow, func(ctx context.Context) (net.Conn, error) {
			c, err := net.Dial("udp", target)
			if err == nil {
				_ = c.(*net.UDPConn).SetReadBuffer(localUDPBuffer)
			}
			return c, err
		}, l.Logf, gate)
	}
	return nil
}

func (l *Link) openClient(ctx context.Context, srv *tsnet.Server, lc *local.Client, keep func(io.Closer)) error {
	// Local programs and other users on this PC can reach 127.0.0.1; they are
	// trusted for the clipboard and the game list, as the Mac app always has.
	anyone := func(net.Addr) bool { return true }
	dial := func(network string, port int) func(context.Context) (net.Conn, error) {
		return func(ctx context.Context) (net.Conn, error) {
			host, err := l.findHost(ctx, lc)
			if err != nil {
				return nil, err
			}
			return srv.Dial(ctx, network, netip.AddrPortFrom(host, uint16(port)).String())
		}
	}
	for _, port := range l.TCP {
		ln, err := net.Listen("tcp", net.JoinHostPort(l.LocalAddr, strconv.Itoa(port)))
		if err != nil {
			if requiredClientPort(port) {
				return fmt.Errorf("tcp %d: %w", port, err)
			}
			l.Logf("tcp %d skipped: %s", port, safeErr(err))
			continue
		}
		keep(ln)
		go serveTCP(ctx, ln, anyone, dial("tcp", port), l.Logf)
	}
	for _, port := range l.filterUDP(l.UDP, "client") {
		pc, err := net.ListenPacket("udp", net.JoinHostPort(l.LocalAddr, strconv.Itoa(port)))
		if err != nil {
			l.Logf("udp %d skipped: %s", port, safeErr(err))
			continue
		}
		_ = pc.(*net.UDPConn).SetReadBuffer(localUDPBuffer)
		_ = pc.(*net.UDPConn).SetWriteBuffer(localUDPBuffer)
		keep(pc)
		go serveUDP(ctx, pc, anyone, dial("udp", port), l.Logf)
	}
	gpu := newGPUShare(l, func(port int) dialFunc { return dial("tcp", port) })
	keep(gpu)
	gpu.start(ctx)
	return nil
}

// findHost returns the cloud PC's private address.
func (l *Link) findHost(ctx context.Context, lc *local.Client) (netip.Addr, error) {
	st, err := lc.Status(ctx)
	if err != nil {
		return netip.Addr{}, err
	}
	if p := l.host(st); p != nil {
		for _, ip := range p.TailscaleIPs {
			if ip.Is4() {
				return ip, nil
			}
		}
	}
	return netip.Addr{}, errors.New("the cloud PC is not on this account")
}

// sameUser accepts only devices signed in to the same account as this one.
func sameUser(ctx context.Context, lc *local.Client) func(net.Addr) bool {
	checks := make(chan struct{}, whoIsMax)
	return func(addr net.Addr) bool {
		select {
		case checks <- struct{}{}:
		case <-ctx.Done():
			return false
		}
		defer func() { <-checks }()
		cctx, cancel := context.WithTimeout(ctx, 3*time.Second)
		defer cancel()
		who, err := lc.WhoIs(cctx, addr.String())
		if err != nil || who.UserProfile == nil || who.Node == nil || len(who.Node.Tags) > 0 {
			return false
		}
		st, err := lc.StatusWithoutPeers(cctx)
		return err == nil && st.Self != nil && who.UserProfile.ID == st.Self.UserID
	}
}

type dialFunc func(context.Context) (net.Conn, error)

func serveTCP(ctx context.Context, ln net.Listener, allow func(net.Addr) bool, dial dialFunc, logf func(string, ...any)) {
	slots := make(chan struct{}, tcpMaxConns)
	for {
		select {
		case slots <- struct{}{}:
		case <-ctx.Done():
			return
		}
		c, err := ln.Accept()
		if err != nil {
			<-slots
			if ctx.Err() != nil || errors.Is(err, net.ErrClosed) {
				return
			}
			sleep(ctx, 100*time.Millisecond)
			continue
		}
		go func() {
			defer func() {
				c.Close()
				<-slots
			}()
			if !allow(c.RemoteAddr()) {
				logf("refused tcp from another account or program")
				return
			}
			dctx, cancel := context.WithTimeout(ctx, dialTimeout)
			out, err := dial(dctx)
			cancel()
			if err != nil {
				logf("tcp %s: %s", portOf(ln.Addr()), safeErr(err))
				return
			}
			defer out.Close()
			stop := context.AfterFunc(ctx, func() { c.Close(); out.Close() })
			defer stop()
			pipe(c, out)
		}()
	}
}

type cappedListener struct {
	net.Listener
	slots chan struct{}
}

func limitListener(ln net.Listener, n int) net.Listener {
	return &cappedListener{Listener: ln, slots: make(chan struct{}, n)}
}

func (l *cappedListener) Accept() (net.Conn, error) {
	l.slots <- struct{}{}
	c, err := l.Listener.Accept()
	if err != nil {
		<-l.slots
		return nil, err
	}
	return &limitConn{Conn: c, slots: l.slots}, nil
}

type limitConn struct {
	net.Conn
	slots chan struct{}
	once  sync.Once
}

func (c *limitConn) Close() error {
	err := c.Conn.Close()
	c.once.Do(func() { <-c.slots })
	return err
}

// pipeRest is how long an answer may still take after the asking side closed.
// Without an end, a program that hangs would keep its connection for ever.
var pipeRest = 15 * time.Minute

// pipe copies both ways and passes on a one-sided close.
func pipe(a, b net.Conn) {
	var wg sync.WaitGroup
	half := func(dst, src net.Conn) {
		defer wg.Done()
		_, err := io.Copy(dst, src)
		cw, ok := dst.(interface{ CloseWrite() error })
		if err != nil || !ok || cw.CloseWrite() != nil {
			dst.Close()
			src.Close()
			return
		}
		_ = dst.SetReadDeadline(time.Now().Add(pipeRest))
	}
	wg.Add(2)
	go half(a, b)
	go half(b, a)
	wg.Wait()
}

type udpSession struct {
	conn net.Conn
	last time.Time
}

// serveUDP gives every sender its own onward connection, so replies find
// their way back to the right one. A new sender is checked in the background:
// its packets are dropped until the check is done, so the loop never waits.
func serveUDP(ctx context.Context, pc net.PacketConn, allow func(net.Addr) bool, dial dialFunc, logf func(string, ...any)) {
	forwardUDP(ctx, pc, allow, dial, logf, nil)
}

func forwardUDP(ctx context.Context, pc net.PacketConn, allow func(net.Addr) bool, dial dialFunc, logf func(string, ...any), gate *measureGate) {
	ctx, cancel := context.WithCancel(ctx)
	var mu sync.Mutex
	sessions := map[string]*udpSession{}
	refused := map[string]time.Time{}
	pending := map[string]bool{}
	drop := func(key string, s *udpSession) {
		s.conn.Close()
		mu.Lock()
		if sessions[key] == s {
			delete(sessions, key)
		}
		mu.Unlock()
	}
	defer func() {
		cancel()
		mu.Lock()
		defer mu.Unlock()
		for _, s := range sessions {
			s.conn.Close()
		}
	}()
	rememberRefused := func(key string) { // mu held
		if len(refused) > 1000 {
			clear(refused)
		}
		refused[key] = time.Now()
	}

	start := func(key string, from net.Addr, dial dialFunc) {
		mu.Lock()
		if pending[key] {
			mu.Unlock()
			return
		}
		if t, ok := refused[key]; ok {
			if time.Since(t) < udpRefusedFor {
				mu.Unlock()
				return
			}
			delete(refused, key)
		}
		if len(sessions) >= udpMaxSessions {
			rememberRefused(key)
			mu.Unlock()
			logf("refused udp from another account or program")
			return
		}
		if len(pending) >= udpMaxChecks {
			mu.Unlock()
			return
		}
		pending[key] = true
		mu.Unlock()
		go func() {
			ok := allow(from)
			mu.Lock()
			if !ok {
				delete(pending, key)
				rememberRefused(key)
				mu.Unlock()
				logf("refused udp from another account or program")
				return
			}
			if len(sessions) >= udpMaxSessions || ctx.Err() != nil {
				delete(pending, key)
				if ctx.Err() == nil {
					rememberRefused(key)
					mu.Unlock()
					logf("refused udp from another account or program")
					return
				}
				mu.Unlock()
				return
			}
			mu.Unlock()
			dctx, dcancel := context.WithTimeout(ctx, dialTimeout)
			conn, err := dial(dctx)
			dcancel()
			if err != nil {
				mu.Lock()
				delete(pending, key)
				rememberRefused(key)
				mu.Unlock()
				if ctx.Err() == nil {
					logf("udp %s: %s", portOf(pc.LocalAddr()), safeErr(err))
				}
				return
			}
			s := &udpSession{conn: conn, last: time.Now()}
			mu.Lock()
			if len(sessions) >= udpMaxSessions || ctx.Err() != nil {
				delete(pending, key)
				if ctx.Err() == nil {
					rememberRefused(key)
				}
				mu.Unlock()
				conn.Close()
				return
			}
			delete(pending, key)
			sessions[key] = s
			mu.Unlock()
			go func() {
				defer drop(key, s)
				buf := make([]byte, 65535)
				for {
					_ = conn.SetReadDeadline(time.Now().Add(udpIdle))
					n, err := conn.Read(buf)
					if err != nil {
						mu.Lock()
						idle := time.Since(s.last)
						mu.Unlock()
						var ne net.Error
						if errors.As(err, &ne) && ne.Timeout() && idle < udpIdle {
							continue // still used in the other direction
						}
						return
					}
					if _, err := pc.WriteTo(buf[:n], from); errors.Is(err, net.ErrClosed) {
						return
					}
				}
			}()
		}()
	}

	buf := make([]byte, 65535)
	for {
		n, from, err := pc.ReadFrom(buf)
		if err != nil {
			if ctx.Err() != nil || errors.Is(err, net.ErrClosed) {
				return
			}
			// Windows reports an earlier unanswered packet here; the socket is fine.
			sleep(ctx, time.Millisecond)
			continue
		}
		key := from.String()
		mu.Lock()
		s := sessions[key]
		if s != nil {
			s.last = time.Now()
		}
		waiting := pending[key]
		refusedAt, wasRefused := refused[key]
		mu.Unlock()
		if s == nil {
			if waiting || (wasRefused && time.Since(refusedAt) < udpRefusedFor) {
				continue // dropped until its check is done, or for 30 s
			}
			open := dial
			if gate != nil && isMeasureHello(buf[:n]) {
				token := string(buf[:n])
				open = func(context.Context) (net.Conn, error) { return gate.attach(from, token) }
			}
			start(key, from, open)
			continue
		}
		if _, err := s.conn.Write(buf[:n]); errors.Is(err, net.ErrClosed) {
			drop(key, s)
		}
	}
}

func gamesHTTPServer(handler http.Handler) *http.Server {
	return &http.Server{Handler: handler, ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout: httpReadTimeout, WriteTimeout: httpWriteTimeout,
		IdleTimeout: 30 * time.Second, ErrorLog: log.New(io.Discard, "", 0)}
}

func sleep(ctx context.Context, d time.Duration) {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
	case <-t.C:
	}
}
