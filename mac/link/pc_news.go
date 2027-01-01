package main

import (
	"context"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Window news for GET /pc/news: a long poll that answers when a top-level
// window opens. Everything that decides what is new and who waits is pure; the
// reading of windows is behind newsSource.

const (
	pcNewsWait      = 20 * time.Second
	pcNewsPoll      = 200 * time.Millisecond
	pcNewsIdle      = 30 * time.Second
	pcNewsTitleWait = 600 * time.Millisecond
	pcNewsLateTitle = 10 * time.Second // a window without a title is watched this long
	pcNewsKeep      = 50
	pcNewsMost      = 4
	pcNewsTitleMax  = 80
	pcNewsSayBusy   = "Four requests already wait for new windows. Try again in a moment."
)

// newsSeen is one window as Windows saw it in a scan. Title is raw; the feed
// cleans, cuts and checks it.
type newsSeen struct {
	Handle  uintptr
	Title   string
	Program string
	Dialog  bool
	Front   bool
}

// newsSource lists the top-level windows that may be reported: visible, not
// cloaked, big enough, and not this program, the taskbar, a menu, a tooltip
// or the lock screen.
type newsSource interface {
	scan() []newsSeen
}

// newsItem is one opened window in the answer.
type newsItem struct {
	Title   string `json:"title"`
	Program string `json:"program"`
	Dialog  bool   `json:"dialog"`
	Front   bool   `json:"front"`
}

type newsAnswer struct {
	Mark   int        `json:"mark"`
	Opened []newsItem `json:"opened"`
}

type newsEntry struct {
	mark int
	item newsItem
}

type newsPending struct {
	firstAt time.Time
	seen    newsSeen
}

type newsFeed struct {
	src newsSource
	now func() time.Time

	pollEvery time.Duration
	idleAfter time.Duration
	waitMax   time.Duration
	titleWait time.Duration

	mu       sync.Mutex
	mark     int
	kept     []newsEntry
	known    map[uintptr]bool
	pending  map[uintptr]*newsPending
	haveBase bool

	waiters  int
	lastWait time.Time
	changed  chan struct{}

	running  bool
	stopping bool
	stop     chan struct{}
	wg       sync.WaitGroup
}

func pcNewsNow() time.Time { return time.Now() }

func newNewsFeed(src newsSource, now func() time.Time) *newsFeed {
	if now == nil {
		now = time.Now
	}
	return &newsFeed{
		src:       src,
		now:       now,
		pollEvery: pcNewsPoll,
		idleAfter: pcNewsIdle,
		waitMax:   pcNewsWait,
		titleWait: pcNewsTitleWait,
		changed:   make(chan struct{}),
		stop:      make(chan struct{}),
		pending:   map[uintptr]*newsPending{},
	}
}

// setTiming shortens the waits for tests. Call it before the first waiter.
func (f *newsFeed) setTiming(poll, idle, wait, titleWait time.Duration) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if poll > 0 {
		f.pollEvery = poll
	}
	if idle > 0 {
		f.idleAfter = idle
	}
	if wait > 0 {
		f.waitMax = wait
	}
	if titleWait >= 0 {
		f.titleWait = titleWait
	}
}

func (f *newsFeed) currentMark() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.mark
}

func (f *newsFeed) collectLocked(since int) []newsItem {
	out := []newsItem{}
	for _, e := range f.kept {
		if e.mark > since {
			out = append(out, e.item)
		}
	}
	return out
}

// wait answers one /pc/news request. Without a usable since, or with a since
// from before a restart or from the future, it answers at once. A since equal
// to the current mark waits for news; at most pcNewsMost wait at the same time.
func (f *newsFeed) wait(ctx context.Context, since int, hasSince bool) (ans newsAnswer, busy, cancelled bool) {
	if !hasSince || since < 0 {
		return newsAnswer{Mark: f.currentMark(), Opened: []newsItem{}}, false, false
	}
	f.mu.Lock()
	if since > f.mark {
		ans := newsAnswer{Mark: f.mark, Opened: []newsItem{}}
		f.mu.Unlock()
		return ans, false, false
	}
	if since < f.mark {
		ans := newsAnswer{Mark: f.mark, Opened: f.collectLocked(since)}
		f.mu.Unlock()
		return ans, false, false
	}
	if f.waiters >= pcNewsMost {
		f.mu.Unlock()
		return newsAnswer{}, true, false
	}
	if f.stopping {
		ans := newsAnswer{Mark: f.mark, Opened: []newsItem{}}
		f.mu.Unlock()
		return ans, false, false
	}
	f.waiters++
	f.lastWait = f.now()
	if !f.running {
		f.running = true
		f.wg.Add(1)
		go f.loop()
	}
	ch := f.changed
	waitFor := f.waitMax
	f.mu.Unlock()

	timer := time.NewTimer(waitFor)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return f.leave(since, true)
	case <-timer.C:
		return f.leave(since, false)
	case <-ch:
		return f.leave(since, false)
	}
}

// leave lets the waiter go and reads what came after its since.
func (f *newsFeed) leave(since int, cancelled bool) (newsAnswer, bool, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.waiters > 0 {
		f.waiters--
	}
	f.lastWait = f.now()
	if cancelled {
		return newsAnswer{Mark: f.mark, Opened: []newsItem{}}, false, true
	}
	return newsAnswer{Mark: f.mark, Opened: f.collectLocked(since)}, false, false
}

func (f *newsFeed) loop() {
	defer f.wg.Done()
	f.mu.Lock()
	poll := f.pollEvery
	stop := f.stop
	f.mu.Unlock()

	f.scanOnce()
	timer := time.NewTimer(poll)
	defer timer.Stop()
	stopLoop := func() {
		f.mu.Lock()
		f.running = false
		f.mu.Unlock()
	}
	for {
		select {
		case <-stop:
			stopLoop()
			return
		case <-timer.C:
			f.scanOnce()
			f.mu.Lock()
			if f.stopping {
				f.running = false
				f.mu.Unlock()
				return
			}
			if f.waiters == 0 && f.now().Sub(f.lastWait) >= f.idleAfter {
				f.running = false
				f.haveBase = false
				f.known = nil
				f.pending = map[uintptr]*newsPending{}
				f.mu.Unlock()
				return
			}
			poll = f.pollEvery
			f.mu.Unlock()
			timer.Reset(poll)
		}
	}
}

func (f *newsFeed) scanOnce() {
	seen := f.src.scan()
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.stopping {
		return
	}
	now := f.now()
	if !f.haveBase {
		// The first list after a pause only says what was already open.
		f.known = make(map[uintptr]bool, len(seen))
		for _, s := range seen {
			f.known[s.Handle] = true
		}
		f.pending = map[uintptr]*newsPending{}
		f.haveBase = true
		return
	}
	if f.process(seen, now) {
		close(f.changed)
		f.changed = make(chan struct{})
	}
}

// process compares one list with the windows known before. It records every
// new window once and returns true when anything was added.
func (f *newsFeed) process(seen []newsSeen, now time.Time) bool {
	current := make(map[uintptr]newsSeen, len(seen))
	for _, s := range seen {
		current[s.Handle] = s
	}
	for h := range f.pending {
		if _, ok := current[h]; !ok {
			delete(f.pending, h)
		}
	}
	// Windows gives the number of a closed window to a new one later.
	for h := range f.known {
		if _, ok := current[h]; !ok {
			delete(f.known, h)
		}
	}
	added := false
	for _, s := range seen {
		title := pcCutNameN(s.Title, pcNewsTitleMax)
		program := pcNewsProgramName(s.Program)
		if pcVendor(s.Title) || pcVendor(program) {
			f.known[s.Handle] = true
			delete(f.pending, s.Handle)
			continue
		}
		if !f.known[s.Handle] {
			f.known[s.Handle] = true
			if title != "" {
				added = f.add(s, title, program) || added
				continue
			}
			if s.Dialog && f.titleWait <= 0 {
				added = f.add(s, "", program) || added
				continue
			}
			f.pending[s.Handle] = &newsPending{firstAt: now, seen: s}
			continue
		}
		p := f.pending[s.Handle]
		if p == nil {
			continue // already reported, or open before the pause
		}
		p.seen = s
		if title != "" {
			added = f.add(s, title, program) || added
			delete(f.pending, s.Handle)
			continue
		}
		if s.Dialog && now.Sub(p.firstAt) >= f.titleWait {
			added = f.add(s, "", program) || added
			delete(f.pending, s.Handle)
		} else if now.Sub(p.firstAt) >= pcNewsLateTitle {
			// A slow program names its window seconds later; after that it is news no more.
			delete(f.pending, s.Handle)
		}
	}
	return added
}

func (f *newsFeed) add(s newsSeen, title, program string) bool {
	if title == "" && !s.Dialog {
		return false
	}
	f.mark++
	f.kept = append(f.kept, newsEntry{
		mark: f.mark,
		item: newsItem{Title: title, Program: program, Dialog: s.Dialog, Front: s.Front},
	})
	if len(f.kept) > pcNewsKeep {
		f.kept = f.kept[len(f.kept)-pcNewsKeep:]
	}
	return true
}

// pcNewsProgramName turns a program's file name into the short lower-case
// name shown in the answer, without the folder or ".exe".
func pcNewsProgramName(s string) string {
	s = strings.TrimSpace(s)
	if i := strings.LastIndexAny(s, `\/`); i >= 0 {
		s = s[i+1:]
	}
	if len(s) > 4 && strings.EqualFold(s[len(s)-4:], ".exe") {
		s = s[:len(s)-4]
	}
	return strings.ToLower(s)
}

// Close stops the watcher and waits for its goroutine to end.
func (f *newsFeed) Close() {
	f.mu.Lock()
	if !f.stopping {
		f.stopping = true
		close(f.stop)
		close(f.changed)
		f.changed = make(chan struct{})
	}
	f.mu.Unlock()
	f.wg.Wait()
}

func (p *PC) newsFeed() *newsFeed {
	p.newsMu.Lock()
	defer p.newsMu.Unlock()
	if p.newsWatcher == nil {
		src := p.NewsSource
		if src == nil {
			src = pcNewsSource()
		}
		p.newsWatcher = newNewsFeed(src, p.nowTime)
	}
	return p.newsWatcher
}

func (p *PC) news(w http.ResponseWriter, r *http.Request) {
	since, hasSince := 0, false
	if raw := r.URL.Query().Get("since"); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil {
			since, hasSince = n, true
		}
	}
	// A long poll outlives the server's usual write timeout; this route alone
	// gets a longer one. Other routes keep the server's timeout.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(pcNewsWait + 5*time.Second))
	ans, busy, cancelled := p.newsFeed().wait(r.Context(), since, hasSince)
	if busy {
		pcSay(w, http.StatusTooManyRequests, pcNewsSayBusy)
		return
	}
	if cancelled {
		return
	}
	pcWrite(w, http.StatusOK, ans)
}
