package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeNewsSource struct {
	mu      sync.Mutex
	windows []newsSeen
	scans   int
}

func (s *fakeNewsSource) set(w []newsSeen) {
	s.mu.Lock()
	s.windows = append([]newsSeen(nil), w...)
	s.mu.Unlock()
}

func (s *fakeNewsSource) add(w ...newsSeen) {
	s.mu.Lock()
	s.windows = append(s.windows, w...)
	s.mu.Unlock()
}

func (s *fakeNewsSource) scan() []newsSeen {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.scans++
	return append([]newsSeen(nil), s.windows...)
}

func (s *fakeNewsSource) scanCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.scans
}

func pcNewsWaitUntil(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(time.Millisecond)
	}
}

func pcNewsWaiters(f *newsFeed) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.waiters
}

func pcNewsRunning(f *newsFeed) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.running
}

func newNewsFixture(t *testing.T, timing bool) (*pcFixture, *fakeNewsSource, *newsFeed) {
	t.Helper()
	calls := pcCalls{answer: true}
	f := newPCFixture(t, &calls)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	src := &fakeNewsSource{}
	f.pc.NewsSource = src
	feed := f.pc.newsFeed()
	if timing {
		feed.setTiming(2*time.Millisecond, 60*time.Millisecond, 400*time.Millisecond, 30*time.Millisecond)
	}
	t.Cleanup(func() { f.pc.Close() })
	return f, src, feed
}

type newsResult struct {
	code int
	out  map[string]any
}

func pcNewsRequest(h http.Handler, ctx context.Context, path string) newsResult {
	r := httptest.NewRequest("GET", "http://127.0.0.1:47812"+path, nil).WithContext(ctx)
	r.Header.Set(gamesHeader, "1")
	r.Header.Set(pcKeyHeader, pcTestKey)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	var out map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &out)
	return newsResult{code: w.Code, out: out}
}

func pcNewsAsync(h http.Handler, ctx context.Context, path string) <-chan newsResult {
	ch := make(chan newsResult, 1)
	go func() { ch <- pcNewsRequest(h, ctx, path) }()
	return ch
}

func pcNewsOpened(t *testing.T, out map[string]any) []map[string]any {
	t.Helper()
	arr, ok := out["opened"].([]any)
	if !ok {
		t.Fatalf("opened is not a list: %v", out)
	}
	list := make([]map[string]any, 0, len(arr))
	for _, x := range arr {
		m, ok := x.(map[string]any)
		if !ok {
			t.Fatalf("opened entry is not an object: %v", x)
		}
		list = append(list, m)
	}
	return list
}

func TestPCNewsWithoutSinceOrBadSince(t *testing.T) {
	f, src, feed := newNewsFixture(t, true)
	for _, path := range []string{"/pc/news", "/pc/news?since=abc", "/pc/news?since=-1", "/pc/news?since="} {
		start := time.Now()
		res := pcNewsRequest(f.h, context.Background(), path)
		if res.code != 200 || res.out["mark"] != float64(0) || len(pcNewsOpened(t, res.out)) != 0 {
			t.Fatalf("%s: %d %v", path, res.code, res.out)
		}
		if time.Since(start) > 100*time.Millisecond {
			t.Fatalf("%s waited", path)
		}
	}
	if src.scanCount() != 0 || pcNewsWaiters(feed) != 0 {
		t.Fatalf("a request without since started watching: scans %d, waiters %d", src.scanCount(), pcNewsWaiters(feed))
	}
}

func TestPCNewsOneWindow(t *testing.T) {
	f, src, feed := newNewsFixture(t, true)
	src.set([]newsSeen{{Handle: 10, Title: "Desktop"}})
	res := pcNewsAsync(f.h, context.Background(), "/pc/news?since=0")
	pcNewsWaitUntil(t, "baseline scan", func() bool { return src.scanCount() >= 1 })
	pcNewsWaitUntil(t, "more polls", func() bool { return src.scanCount() >= 3 })
	select {
	case got := <-res:
		t.Fatalf("baseline was news: %v", got)
	default:
	}
	src.add(newsSeen{Handle: 11, Title: "Untitled - Notepad", Program: `C:\Windows\notepad.exe`, Dialog: false, Front: true})
	select {
	case got := <-res:
		if got.code != 200 || got.out["mark"] != float64(1) {
			t.Fatalf("one window: %d %v", got.code, got.out)
		}
		list := pcNewsOpened(t, got.out)
		if len(list) != 1 || list[0]["title"] != "Untitled - Notepad" || list[0]["program"] != "notepad" ||
			list[0]["dialog"] != false || list[0]["front"] != true {
			t.Fatalf("one window entries: %v", list)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("long poll did not answer when a window opened")
	}
	if pcNewsWaiters(feed) != 0 {
		t.Fatalf("waiters left: %d", pcNewsWaiters(feed))
	}
}

func TestPCNewsTwoCallers(t *testing.T) {
	f, src, feed := newNewsFixture(t, true)
	res1 := pcNewsAsync(f.h, context.Background(), "/pc/news?since=0")
	res2 := pcNewsAsync(f.h, context.Background(), "/pc/news?since=0")
	pcNewsWaitUntil(t, "two waiters", func() bool { return pcNewsWaiters(feed) == 2 && src.scanCount() >= 1 })
	src.add(newsSeen{Handle: 21, Title: "Save As", Program: "notepad", Dialog: true, Front: true})
	for i, ch := range []<-chan newsResult{res1, res2} {
		select {
		case got := <-ch:
			if got.code != 200 || got.out["mark"] != float64(1) {
				t.Fatalf("caller %d: %d %v", i, got.code, got.out)
			}
			list := pcNewsOpened(t, got.out)
			if len(list) != 1 || list[0]["title"] != "Save As" || list[0]["dialog"] != true {
				t.Fatalf("caller %d entries: %v", i, list)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("caller %d did not wake", i)
		}
	}
}

func TestPCNewsSinceTooLarge(t *testing.T) {
	f, src, feed := newNewsFixture(t, false)
	feed.scanOnce() // baseline
	src.set([]newsSeen{{Handle: 31, Title: "One"}})
	feed.scanOnce()
	if feed.currentMark() != 1 {
		t.Fatalf("mark %d", feed.currentMark())
	}
	start := time.Now()
	res := pcNewsRequest(f.h, context.Background(), "/pc/news?since=99")
	if res.code != 200 || res.out["mark"] != float64(1) || len(pcNewsOpened(t, res.out)) != 0 {
		t.Fatalf("since too large: %d %v", res.code, res.out)
	}
	if time.Since(start) > 100*time.Millisecond {
		t.Fatal("since too large waited")
	}
}

func TestPCNewsKeepsFifty(t *testing.T) {
	src := &fakeNewsSource{}
	feed := newNewsFeed(src, nil)
	defer feed.Close()
	feed.scanOnce() // baseline, empty
	windows := make([]newsSeen, 55)
	for i := range windows {
		windows[i] = newsSeen{Handle: uintptr(100 + i), Title: fmt.Sprintf("W%d", i+1), Front: i == 54}
	}
	src.set(windows)
	feed.scanOnce()
	if feed.currentMark() != 55 {
		t.Fatalf("mark %d, want 55", feed.currentMark())
	}
	ans, busy, cancelled := feed.wait(context.Background(), 0, true)
	if busy || cancelled || ans.Mark != 55 || len(ans.Opened) != 50 {
		t.Fatalf("since 0: mark %d, %d opened, busy %v cancelled %v", ans.Mark, len(ans.Opened), busy, cancelled)
	}
	if ans.Opened[0].Title != "W6" || ans.Opened[49].Title != "W55" {
		t.Fatalf("kept %q .. %q", ans.Opened[0].Title, ans.Opened[49].Title)
	}
	ans, _, _ = feed.wait(context.Background(), 10, true)
	if len(ans.Opened) != 45 || ans.Opened[0].Title != "W11" {
		t.Fatalf("since 10: %d opened", len(ans.Opened))
	}
}

func TestPCNewsHangUpEndsWait(t *testing.T) {
	f, src, feed := newNewsFixture(t, true)
	ctx, cancel := context.WithCancel(context.Background())
	res := pcNewsAsync(f.h, ctx, "/pc/news?since=0")
	pcNewsWaitUntil(t, "waiter", func() bool { return pcNewsWaiters(feed) == 1 && src.scanCount() >= 1 })
	cancel()
	start := time.Now()
	select {
	case <-res:
		if time.Since(start) > 200*time.Millisecond {
			t.Fatalf("hang-up took %v", time.Since(start))
		}
	case <-time.After(2 * time.Second):
		t.Fatal("wait did not end when the caller hung up")
	}
	pcNewsWaitUntil(t, "waiter gone", func() bool { return pcNewsWaiters(feed) == 0 })
}

func TestPCNewsFifthWaiterGets429(t *testing.T) {
	f, src, feed := newNewsFixture(t, true)
	cancels := make([]context.CancelFunc, 4)
	results := make([]<-chan newsResult, 4)
	for i := range 4 {
		ctx, cancel := context.WithCancel(context.Background())
		cancels[i] = cancel
		results[i] = pcNewsAsync(f.h, ctx, "/pc/news?since=0")
	}
	pcNewsWaitUntil(t, "four waiters", func() bool { return pcNewsWaiters(feed) == 4 && src.scanCount() >= 1 })
	res := pcNewsRequest(f.h, context.Background(), "/pc/news?since=0")
	if res.code != 429 {
		t.Fatalf("fifth waiter: %d %v, want 429", res.code, res.out)
	}
	if say, _ := res.out["say"].(string); say == "" {
		t.Fatalf("429 has no say: %v", res.out)
	}
	for i, cancel := range cancels {
		cancel()
		select {
		case <-results[i]:
		case <-time.After(2 * time.Second):
			t.Fatalf("waiter %d did not end", i)
		}
	}
	pcNewsWaitUntil(t, "waiters gone", func() bool { return pcNewsWaiters(feed) == 0 })
}

func TestPCNewsVendorNeverReportedAndTitleRules(t *testing.T) {
	src := &fakeNewsSource{}
	feed := newNewsFeed(src, nil)
	defer feed.Close()
	feed.scanOnce() // baseline
	long := strings.Repeat("é", 100)
	src.set([]newsSeen{
		{Handle: 1, Title: "Antcloud Link", Program: "antcloud-link", Dialog: true},
		{Handle: 2, Title: "Apollo", Program: "apollo", Dialog: true},
		{Handle: 3, Title: "Sunshine Host", Program: "sunshine", Dialog: true},
		{Handle: 4, Title: "VMAuth", Program: "vmauth", Dialog: true},
		{Handle: 5, Title: "Normal", Program: "Antcloud Agent", Dialog: true},
		{Handle: 6, Title: "Hello\nWorld", Program: "notepad.exe", Front: true},
		{Handle: 7, Title: long, Program: "word"},
	})
	feed.scanOnce()
	ans, _, _ := feed.wait(context.Background(), 0, true)
	if ans.Mark != 2 || len(ans.Opened) != 2 {
		t.Fatalf("vendor windows reported: mark %d, %v", ans.Mark, ans.Opened)
	}
	byTitle := map[string]newsItem{}
	for _, e := range ans.Opened {
		if pcVendor(e.Title) || pcVendor(e.Program) {
			t.Fatalf("vendor entry %+v", e)
		}
		byTitle[e.Title] = e
	}
	if e, ok := byTitle["HelloWorld"]; !ok || e.Program != "notepad" || !e.Front {
		t.Fatalf("cleaned title: %v", ans.Opened)
	}
	for _, e := range ans.Opened {
		if e.Program == "word" && len([]rune(e.Title)) != pcNewsTitleMax {
			t.Fatalf("long title kept %d letters", len([]rune(e.Title)))
		}
	}
}

func TestPCNewsTitleWait(t *testing.T) {
	src := &fakeNewsSource{}
	now := time.Unix(1_800_000_000, 0)
	feed := newNewsFeed(src, func() time.Time { return now })
	defer feed.Close()
	feed.setTiming(time.Millisecond, time.Second, time.Second, 600*time.Millisecond)
	feed.scanOnce() // baseline

	// No title and not a dialog: wait, then drop.
	src.set([]newsSeen{{Handle: 41, Program: "notepad"}})
	feed.scanOnce()
	if feed.currentMark() != 0 {
		t.Fatal("a window without a title was reported")
	}
	now = now.Add(599 * time.Millisecond)
	feed.scanOnce()
	if feed.currentMark() != 0 {
		t.Fatal("waited less than 600 ms")
	}
	now = now.Add(time.Millisecond)
	feed.scanOnce()
	if feed.currentMark() != 0 {
		t.Fatal("a window without a title was reported after the wait")
	}

	// A dialog without a title is reported after the wait, with an empty title.
	src.set([]newsSeen{{Handle: 42, Program: "notepad", Dialog: true}})
	feed.scanOnce() // starts waiting at this time
	feed.scanOnce()
	if feed.currentMark() != 0 {
		t.Fatal("a dialog was reported at once")
	}
	now = now.Add(600 * time.Millisecond)
	feed.scanOnce()
	ans, _, _ := feed.wait(context.Background(), 0, true)
	if ans.Mark != 1 || len(ans.Opened) != 1 || ans.Opened[0].Title != "" || !ans.Opened[0].Dialog {
		t.Fatalf("dialog without title: %+v", ans)
	}

	// A title that arrives before the wait ends is reported with the title.
	src.add(newsSeen{Handle: 43, Program: "notepad"})
	feed.scanOnce()
	now = now.Add(100 * time.Millisecond)
	src.set([]newsSeen{{Handle: 43, Title: "Late title", Program: "notepad"}})
	feed.scanOnce()
	ans, _, _ = feed.wait(context.Background(), 1, true)
	if ans.Mark != 2 || len(ans.Opened) != 1 || ans.Opened[0].Title != "Late title" {
		t.Fatalf("late title: %+v", ans)
	}
}

func TestPCNewsLongPollThroughRealHTTPServer(t *testing.T) {
	f, src, feed := newNewsFixture(t, false)
	feed.setTiming(2*time.Millisecond, 200*time.Millisecond, 500*time.Millisecond, 30*time.Millisecond)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	srv := &http.Server{
		Handler:      f.lib.Handler(func(net.Addr) bool { return true }, port),
		ReadTimeout:  2 * time.Second,
		WriteTimeout: 10 * time.Millisecond, // the news route must stretch this
	}
	go func() { _ = srv.Serve(ln) }()
	defer srv.Close()

	client := &http.Client{Timeout: 2 * time.Second}
	req, err := http.NewRequest("GET", fmt.Sprintf("http://127.0.0.1:%d/pc/news?since=0", port), nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set(gamesHeader, "1")
	req.Header.Set(pcKeyHeader, pcTestKey)
	done := make(chan *http.Response, 1)
	errCh := make(chan error, 1)
	go func() {
		resp, err := client.Do(req)
		if err != nil {
			errCh <- err
			return
		}
		done <- resp
	}()
	pcNewsWaitUntil(t, "baseline over http", func() bool { return src.scanCount() >= 1 })
	time.Sleep(20 * time.Millisecond)
	src.add(newsSeen{Handle: 51, Title: "Opened Later", Program: "notepad"})
	select {
	case err := <-errCh:
		t.Fatalf("long poll over real server: %v", err)
	case resp := <-done:
		defer resp.Body.Close()
		if resp.StatusCode != 200 {
			t.Fatalf("status %d", resp.StatusCode)
		}
		var out map[string]any
		if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
			t.Fatal(err)
		}
		if out["mark"] != float64(1) || len(pcNewsOpened(t, out)) != 1 {
			t.Fatalf("answer %v", out)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("real server long poll did not answer")
	}
}

func TestPCNewsIdleAndCloseLeaveNoGoroutine(t *testing.T) {
	f, src, feed := newNewsFixture(t, false)
	feed.setTiming(2*time.Millisecond, 20*time.Millisecond, 500*time.Millisecond, 30*time.Millisecond)
	base := runtime.NumGoroutine()

	ctx, cancel := context.WithCancel(context.Background())
	res := pcNewsAsync(f.h, ctx, "/pc/news?since=0")
	pcNewsWaitUntil(t, "waiter", func() bool { return pcNewsWaiters(feed) == 1 && src.scanCount() >= 1 })
	cancel()
	<-res
	pcNewsWaitUntil(t, "idle stop", func() bool { return !pcNewsRunning(feed) && runtime.NumGoroutine() <= base })

	// Close while someone waits ends the wait and the watcher at once.
	res = pcNewsAsync(f.h, context.Background(), "/pc/news?since=0")
	pcNewsWaitUntil(t, "waiter before close", func() bool { return pcNewsWaiters(feed) == 1 && src.scanCount() >= 2 })
	f.pc.Close()
	select {
	case <-res:
	case <-time.After(2 * time.Second):
		t.Fatal("close did not end the wait")
	}
	pcNewsWaitUntil(t, "closed watcher", func() bool { return !pcNewsRunning(feed) && runtime.NumGoroutine() <= base })
}

func TestPCNewsReusedHandleIsNews(t *testing.T) {
	src := &fakeNewsSource{}
	feed := newNewsFeed(src, nil)
	defer feed.Close()
	feed.scanOnce() // baseline
	for i, title := range []string{"First", "Second"} {
		src.set([]newsSeen{{Handle: 61, Title: title}})
		feed.scanOnce()
		if feed.currentMark() != i+1 {
			t.Fatalf("%s: mark %d", title, feed.currentMark())
		}
		src.set(nil)
		feed.scanOnce()
	}
}
