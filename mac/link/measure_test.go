package main

import (
	"bufio"
	"encoding/binary"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestMeasureArrivals(t *testing.T) {
	ms := int64(time.Millisecond)
	var clock measureClock
	clock.sample(0, 5020*ms, 80*ms)
	clock.sample(100*ms, 5110*ms, 120*ms)
	clock.sample(200*ms, 5250*ms, 260*ms)
	if clock.offset != 5000*ms || measurePercentile(clock.trips, 50) != "60.0" {
		t.Fatalf("clock: %+v", clock)
	}

	start := time.Unix(10, 0)
	row := measureRow{start: start}
	at := start
	for i := range 100 {
		step := 10 * time.Millisecond
		if i == 1 {
			step = 100 * time.Millisecond
		}
		if i == 50 {
			step = 101 * time.Millisecond
		}
		at = at.Add(step)
		stamp := at.UnixNano() + 5000*ms - int64(100-i)*ms
		row.frame(measureRecord{at: at, stamp: stamp, size: 12500}, clock.offset)
	}
	if row.gaps != 1 || row.mbps(start.Add(2*time.Second)) != 5 {
		t.Fatalf("gaps %d, bytes %d", row.gaps, row.bytes)
	}
	for p, want := range map[int]string{50: "50.0", 95: "95.0", 99: "99.0", 100: "100.0"} {
		if got := measurePercentile(row.delays, p); got != want {
			t.Errorf("p%d = %s, want %s", p, got, want)
		}
	}

	udp := measureRow{seen: make([]bool, 10)}
	for i, seq := range []int{0, 4, 2, 3, 3, 10, 6, 7} {
		udp.packet(seq, start.Add(time.Duration(i)*40*time.Millisecond))
	}
	if udp.loss(10) != 40 || udp.late != 2 || udp.longest != 120*time.Millisecond {
		t.Fatalf("UDP: %+v", udp)
	}
}

func measureRequest(seconds string) *http.Request {
	req := httptest.NewRequest("POST", "http://127.0.0.1:47812/pc/measure?seconds="+seconds, nil)
	req.Header.Set(gamesHeader, "1")
	req.Header.Set(pcKeyHeader, pcTestKey)
	req.Header.Set("Upgrade", measureUpgrade)
	return req
}

func TestMeasureOwnerAndLimits(t *testing.T) {
	f := newPCFixture(t, &pcCalls{answer: true})
	check := func(r *http.Request, want int) {
		t.Helper()
		w := httptest.NewRecorder()
		f.h.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("got %d, want %d", w.Code, want)
		}
	}
	check(measureRequest("10"), 401)
	if code, _ := pcPairReq(f.h, pcTestKey, "Mac"); code != 200 {
		t.Fatal("pair:", code)
	}
	f.allow = false
	check(measureRequest("10"), 403)
	f.allow = true
	req := measureRequest("10")
	req.Host = "example.com"
	check(req, 403)
	req = measureRequest("10")
	req.Header.Del(gamesHeader)
	check(req, 403)
	for _, key := range []string{"", strings.Repeat("z", 43)} {
		req = measureRequest("10")
		req.Header.Set(pcKeyHeader, key)
		check(req, 401)
	}
	for _, s := range []string{"", "-1", "0", "15", "90", "999999999999999999999"} {
		check(measureRequest(s), 400)
	}
	f.pc.measurement.active = &measureRun{}
	check(measureRequest("14"), 409)

	var w measureWriter
	for _, rate := range []int{-1, 0, 41} {
		if w.load(t.Context(), nil, [16]byte{}, 0, rate, 1) == nil {
			t.Fatalf("accepted %d Mbit/s", rate)
		}
	}
}

type measureTestHTTP struct {
	*httptest.ResponseRecorder
	server net.Conn
}

func (h measureTestHTTP) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	return h.server, bufio.NewReadWriter(bufio.NewReader(h.server), bufio.NewWriter(h.server)), nil
}

// Use the real sender and a fake clock, so a slow test machine cannot lose frames.
func TestMeasurePacing(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var gate measureGate
		client, server := net.Pipe()
		defer client.Close()
		req := measureRequest("1")
		go gate.start(measureTestHTTP{httptest.NewRecorder(), server}, req)
		reader := bufio.NewReader(client)
		resp, err := http.ReadResponse(reader, req)
		if err != nil || resp.StatusCode != 101 {
			t.Fatalf("upgrade: %v %v", resp, err)
		}
		defer resp.Body.Close()
		hello := make([]byte, len(measureMagic)+16)
		if _, err := io.ReadFull(reader, hello); err != nil || !isMeasureHello(hello) {
			t.Fatal("hello:", err)
		}
		peer := textAddr(req.RemoteAddr)
		if _, err := gate.attach(textAddr("192.0.2.99:1234"), string(hello)); err == nil {
			t.Fatal("another peer took the UDP stream")
		}
		if _, err := gate.attach(peer, "wrong"); err == nil {
			t.Fatal("wrong token accepted")
		}
		udp, err := gate.attach(peer, string(hello))
		if err != nil {
			t.Fatal(err)
		}
		defer udp.Close()
		if _, err := gate.attach(peer, string(hello)); err == nil {
			t.Fatal("second UDP stream")
		}
		read := func() measureRecord {
			t.Helper()
			m, err := readMeasure(reader)
			if err != nil {
				t.Fatal(err)
			}
			return m
		}
		ask := func(n int64) {
			t.Helper()
			if err := measureAsk(client, n); err != nil {
				t.Fatal(err)
			}
		}
		ask(123)
		if read().value != 123 {
			t.Fatal("wrong clock reply")
		}
		for phase, rate := range []int{5, 10, 20, 5, 10, 20} {
			ask(0)
			start := read()
			if start.size != measureHeader || start.value != 0 {
				t.Fatalf("start: %+v", start)
			}
			count := 60
			if phase < 3 {
				total := 0
				for i := range count {
					m := read()
					total += m.size
					if m.at.Sub(start.at) != time.Duration(i)*time.Second/60 {
						t.Fatalf("frame %d at %v", i, m.at.Sub(start.at))
					}
				}
				if total*8 != rate*1_000_000 {
					t.Fatalf("%d Mbit/s: %d bytes", rate, total)
				}
			} else {
				count = rate * 1_000_000 / (8 * measurePacket)
				var b [measurePacket]byte
				for seq := range count {
					n, err := udp.Read(b[:])
					if err != nil || n != len(b) || int(b[16]) != phase || int(binary.BigEndian.Uint32(b[17:])) != seq {
						t.Fatalf("packet %d: %d bytes, %v", seq, n, err)
					}
				}
			}
			end := read()
			if end.size != 0 || int(end.value) != count || end.at.Sub(start.at) != time.Second {
				t.Fatalf("end: %+v", end)
			}
		}
		synctest.Wait()
		if gate.active != nil {
			t.Fatal("measurement still active")
		}
		if _, err := gate.attach(peer, string(hello)); err == nil {
			t.Fatal("UDP accepted after the run")
		}
	})
}

func TestMeasureStopsWhenBlocked(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var gate measureGate
		client, server := net.Pipe()
		defer client.Close()
		start := time.Now()
		gate.start(measureTestHTTP{httptest.NewRecorder(), server}, measureRequest("14"))
		if gate.active != nil || time.Since(start) != 90*time.Second {
			t.Fatalf("blocked write lasted %v", time.Since(start))
		}
	})
}
