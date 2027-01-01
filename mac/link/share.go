package main

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"
)

const (
	gpuOnFileName    = "gpu-on"
	gpuStatusFile    = "gpu.json"
	gpuListenHost    = "127.0.0.1" // never 0.0.0.0 on the Mac
	gpuCheckEvery    = time.Second
	gpuRetryEvery    = 10 * time.Second
	gpuActivitySpan  = 60 * time.Second
	gpuBusyBytes     = 4 << 10
	gpuSmallestAsk   = 32 // less than any HTTP request: a page's own "still here" is no work
	gpuPendingLimit  = 10 * time.Minute
	gpuPortTakenText = "portTaken"
	sharedDialWait   = 3 * time.Second
)

// gpuProgramStatus is one shared program in gpu.json.
type gpuProgramStatus struct {
	ID        string `json:"id"`
	LocalPort int    `json:"localPort"`
	Error     string `json:"error"`
}

// gpuStatus is the whole of gpu.json.
type gpuStatus struct {
	On       bool               `json:"on"`
	Busy     bool               `json:"busy"`
	Programs []gpuProgramStatus `json:"programs"`
}

// UDP 47998 to 48000 carry the main stream. They must never be opened by us.
func isMainStreamUDP(port int) bool {
	return port == 47998 || port == 47999 || port == 48000
}

// filterUDP drops the ports of the main stream and says so in the log.
func (l *Link) filterUDP(ports []int, side string) []int {
	out := make([]int, 0, len(ports))
	for _, port := range ports {
		if isMainStreamUDP(port) {
			if l.Logf != nil {
				l.Logf("%s: udp %d belongs to the main stream, skipped", side, port)
			}
			continue
		}
		out = append(out, port)
	}
	return out
}

// The clipboard and the game list must work for the link to be useful.
// Everything else (second display, shared programs) is optional.
func requiredClientPort(port int) bool {
	return port == 47811 || port == gamesPort
}

type gpuSample struct {
	at time.Time
	n  int64
}

// gpuActivity measures traffic on the shared connections only.
type gpuActivity struct {
	clock   func() time.Time
	mu      sync.Mutex
	samples []gpuSample
	pending map[*gpuConn]time.Time // request sent by the Mac, no answer byte yet
	active  map[*gpuConn]struct{}
}

func newGPUActivity(clock func() time.Time) *gpuActivity {
	if clock == nil {
		clock = time.Now
	}
	return &gpuActivity{
		clock:   clock,
		pending: map[*gpuConn]time.Time{},
		active:  map[*gpuConn]struct{}{},
	}
}

func (a *gpuActivity) moved(c *gpuConn, n int, fromMac bool) {
	if n <= 0 {
		return
	}
	t := a.clock()
	a.mu.Lock()
	defer a.mu.Unlock()
	if c.closed {
		return // a read or write finished while sharing was being turned off
	}
	a.samples = append(a.samples, gpuSample{at: t, n: int64(n)})
	if fromMac && n >= gpuSmallestAsk {
		// Keep the first unanswered request time: a small ping now and then
		// must not keep a connection busy for ever.
		if _, ok := a.pending[c]; !ok {
			a.pending[c] = t
		}
	} else if !fromMac {
		// An answer byte ends the wait.
		delete(a.pending, c)
	}
}

func (a *gpuActivity) busy() bool {
	t := a.clock()
	a.mu.Lock()
	defer a.mu.Unlock()
	cutoff := t.Add(-gpuActivitySpan)
	keep := 0
	var total int64
	for _, s := range a.samples {
		if s.at.After(cutoff) {
			a.samples[keep] = s
			keep++
			total += s.n
		}
	}
	a.samples = a.samples[:keep]
	if total >= gpuBusyBytes {
		return true
	}
	for _, since := range a.pending {
		if age := t.Sub(since); age >= 0 && age < gpuPendingLimit {
			return true
		}
	}
	return false
}

func (a *gpuActivity) register(c *gpuConn) {
	a.mu.Lock()
	a.active[c] = struct{}{}
	a.mu.Unlock()
}

func (a *gpuActivity) closed(c *gpuConn) {
	a.mu.Lock()
	c.closed = true
	delete(a.active, c)
	delete(a.pending, c)
	a.mu.Unlock()
}

func (a *gpuActivity) closeAll() {
	a.mu.Lock()
	conns := make([]*gpuConn, 0, len(a.active))
	for c := range a.active {
		conns = append(conns, c)
	}
	a.mu.Unlock()
	for _, c := range conns {
		_ = c.Close()
	}
}

func (a *gpuActivity) reset() {
	a.mu.Lock()
	a.samples = nil
	clear(a.pending)
	a.mu.Unlock()
}

// gpuConn counts what passes and notices when the whole connection closes.
type gpuConn struct {
	net.Conn
	act    *gpuActivity
	closed bool // protected by act.mu
}

func (c *gpuConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 {
		c.act.moved(c, n, true)
	}
	return n, err
}

func (c *gpuConn) Write(p []byte) (int, error) {
	n, err := c.Conn.Write(p)
	if n > 0 {
		c.act.moved(c, n, false)
	}
	return n, err
}

func (c *gpuConn) Close() error {
	c.act.closed(c)
	return c.Conn.Close()
}

func (c *gpuConn) CloseWrite() error {
	if cw, ok := c.Conn.(interface{ CloseWrite() error }); ok {
		return cw.CloseWrite()
	}
	return c.Conn.Close()
}

type gpuListener struct {
	net.Listener
	act *gpuActivity
}

func (l *gpuListener) Accept() (net.Conn, error) {
	c, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}
	gc := &gpuConn{Conn: c, act: l.act}
	l.act.register(gc)
	return &pageGuard{Conn: gc}, nil
}

type gpuProgramState struct {
	ln     net.Listener
	cancel context.CancelFunc
	port   int
}

// gpuShare runs the Mac side of "use my PC's graphics card".
type gpuShare struct {
	l        *Link
	dir      string
	programs []sharedProgram
	listen   func(port int) (net.Listener, error)
	dialFor  func(port int) dialFunc
	logf     func(string, ...any)
	now      func() time.Time
	check    time.Duration
	retry    time.Duration
	act      *gpuActivity

	cancel  context.CancelFunc
	done    chan struct{}
	started bool

	on        bool
	marker    os.FileInfo
	state     map[string]*gpuProgramState
	nextRetry time.Time
	last      string
	saved     bool
}

func newGPUShare(l *Link, dialFor func(port int) dialFunc) *gpuShare {
	s := &gpuShare{
		l:        l,
		dir:      l.Dir,
		programs: sharedPrograms,
		listen:   listenGPUPort,
		dialFor:  dialFor,
		logf:     l.Logf,
		now:      time.Now,
		check:    gpuCheckEvery,
		retry:    gpuRetryEvery,
	}
	if s.logf == nil {
		s.logf = func(string, ...any) {}
	}
	s.act = newGPUActivity(func() time.Time { return s.now() })
	return s
}

func listenGPUPort(port int) (net.Listener, error) {
	return net.Listen("tcp", net.JoinHostPort(gpuListenHost, strconv.Itoa(port)))
}

func (s *gpuShare) start(parent context.Context) {
	ctx, cancel := context.WithCancel(parent)
	s.cancel = cancel
	s.done = make(chan struct{})
	s.started = true
	go func() {
		defer close(s.done)
		s.run(ctx)
	}()
}

func (s *gpuShare) Close() error {
	if !s.started {
		return nil
	}
	s.cancel()
	<-s.done
	return nil
}

func (s *gpuShare) run(ctx context.Context) {
	defer s.finish()
	ticker := time.NewTicker(s.check)
	defer ticker.Stop()
	for {
		if ctx.Err() != nil {
			return
		}
		s.step(ctx)
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (s *gpuShare) finish() {
	s.stopAll()
	s.act.reset()
	s.on = false
	s.writeStatus(gpuStatus{On: false, Busy: false, Programs: []gpuProgramStatus{}})
}

func (s *gpuShare) step(ctx context.Context) {
	if ctx.Err() != nil {
		return
	}
	marker, err := os.Stat(filepath.Join(s.dir, gpuOnFileName))
	// Off and back on can both happen between two looks.
	if s.on && (err != nil || !os.SameFile(s.marker, marker) || !s.marker.ModTime().Equal(marker.ModTime())) {
		s.stopAll()
		s.act.reset()
		s.on = false
		s.nextRetry = time.Time{}
	}
	if err != nil {
		s.writeStatus(gpuStatus{On: false, Busy: false, Programs: []gpuProgramStatus{}})
		return
	}
	now := s.now()
	if !s.on {
		s.on = true
		s.marker = marker
		s.act.reset()
		s.state = map[string]*gpuProgramState{}
		s.nextRetry = time.Time{}
		s.openMissing(ctx, now)
	} else if s.needsRetry() && !now.Before(s.nextRetry) {
		s.openMissing(ctx, now)
	}
	programs := make([]gpuProgramStatus, 0, len(s.programs))
	for _, p := range s.programs {
		ps := gpuProgramStatus{ID: p.ID, Error: gpuPortTakenText}
		if st := s.state[p.ID]; st != nil && st.ln != nil {
			ps.LocalPort = st.port
			ps.Error = ""
		}
		programs = append(programs, ps)
	}
	s.writeStatus(gpuStatus{On: true, Busy: s.act.busy(), Programs: programs})
}

func (s *gpuShare) needsRetry() bool {
	for _, p := range s.programs {
		if st := s.state[p.ID]; st == nil || st.ln == nil {
			return true
		}
	}
	return false
}

func (s *gpuShare) openMissing(ctx context.Context, now time.Time) {
	missing := false
	for _, p := range s.programs {
		if st := s.state[p.ID]; st != nil && st.ln != nil {
			continue
		}
		st := s.openProgram(ctx, p)
		s.state[p.ID] = st
		if st.ln == nil {
			missing = true
		}
	}
	if missing {
		s.nextRetry = now.Add(s.retry)
	} else {
		s.nextRetry = time.Time{}
	}
}

func (s *gpuShare) openProgram(ctx context.Context, p sharedProgram) *gpuProgramState {
	ports := []int{p.Port}
	if p.Spare != 0 && p.Spare != p.Port {
		ports = append(ports, p.Spare)
	}
	for _, port := range ports {
		ln, err := s.listen(port)
		if err != nil {
			continue
		}
		child, cancel := context.WithCancel(ctx)
		gl := &gpuListener{Listener: ln, act: s.act}
		go serveTCP(child, gl, func(net.Addr) bool { return true }, s.dialFor(p.Port), s.logf)
		return &gpuProgramState{ln: ln, cancel: cancel, port: port}
	}
	s.logf("gpu %s: ports %d and %d are both taken", p.ID, p.Port, p.Spare)
	return &gpuProgramState{}
}

func (s *gpuShare) stopAll() {
	for _, st := range s.state {
		if st.cancel != nil {
			st.cancel()
		}
		if st.ln != nil {
			_ = st.ln.Close()
		}
	}
	s.act.closeAll()
	s.state = nil
}

func (s *gpuShare) writeStatus(st gpuStatus) {
	if st.Programs == nil {
		st.Programs = []gpuProgramStatus{}
	}
	b, err := json.Marshal(st)
	if err != nil {
		return
	}
	content := string(b)
	if s.saved && content == s.last {
		return
	}
	// The first answer of a link is always written, even when the file says the
	// same: the launcher only believes a file that is newer than this link.
	path := filepath.Join(s.dir, gpuStatusFile)
	tmp := path + ".tmp"
	err = os.WriteFile(tmp, b, 0o600)
	if err == nil {
		err = os.Chmod(tmp, 0o600)
	}
	if err == nil {
		err = os.Rename(tmp, path)
	}
	if err != nil {
		s.logf("gpu.json: %s", safeErr(err))
		s.saved = false
		return
	}
	s.last = content
	s.saved = true
}
