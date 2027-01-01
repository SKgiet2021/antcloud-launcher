package main

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"sync"
	"time"
)

const (
	measurePort    = 48998
	measurePacket  = 1240
	measureFPS     = 60
	measureLimit   = 90 * time.Second
	measureMaxMbps = 40
	measureUpgrade = "antcloud-measure/1"
	measureMagic   = "Antcloud measure "
	measureHeader  = 20
)

// The PC chooses all six loads. Leave time for the clock checks and UDP setup.
var measureRates = [...]int{5, 10, 20, 5, 10, 20}

func measureSeconds(s string) (int, error) {
	n, err := strconv.Atoi(s)
	if err != nil || n < 1 || n > 14 {
		return 0, errors.New("choose 1 to 14 seconds per rate")
	}
	return n, nil
}

// Round the running total so the fractions of a packet carry over.
func measureUnits(frame, mbps, unit int) int {
	return int(int64(frame) * int64(mbps) * 1_000_000 / (8 * measureFPS * int64(unit)))
}

type measureGate struct {
	mu     sync.Mutex
	active *measureRun
}

type measureRun struct {
	peer, hello string
	ready       chan struct{}
	udp         net.Conn
}

// The forwarder drops the first packet during its account check. Further
// copies of the hello need no answer and must never hold up the video port.
type measureReturn struct{ net.Conn }

func (c measureReturn) Write(b []byte) (int, error) { return len(b), nil }

func isMeasureHello(b []byte) bool {
	return len(b) == len(measureMagic)+16 && string(b[:len(measureMagic)]) == measureMagic
}

// Called by the usual UDP forwarder after sameUser. Only the peer that
// opened the paired TCP connection gets a return path, once per run.
func (g *measureGate) attach(from net.Addr, hello string) (net.Conn, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	r := g.active
	ip, _, err := net.SplitHostPort(from.String())
	if err != nil || r == nil || r.peer != ip || r.hello != hello || r.udp != nil {
		return nil, errors.New("no matching measurement")
	}
	var back net.Conn
	r.udp, back = net.Pipe()
	close(r.ready)
	return measureReturn{back}, nil
}

func (g *measureGate) start(w http.ResponseWriter, req *http.Request) {
	seconds, err := measureSeconds(req.URL.Query().Get("seconds"))
	if err != nil || req.Header.Get("Upgrade") != measureUpgrade || req.ContentLength != 0 {
		pcSay(w, http.StatusBadRequest, "Check the measurement request.")
		return
	}
	var token [16]byte
	rand.Read(token[:])
	run := &measureRun{peer: pcSource(req), hello: measureMagic + string(token[:]), ready: make(chan struct{})}
	g.mu.Lock()
	if g.active != nil {
		g.mu.Unlock()
		pcSay(w, http.StatusConflict, "A measurement is already running.")
		return
	}
	g.active = run
	g.mu.Unlock()
	defer func() {
		g.mu.Lock()
		g.active = nil
		if run.udp != nil {
			run.udp.Close()
		}
		g.mu.Unlock()
	}()

	ctx, cancel := context.WithTimeout(req.Context(), measureLimit)
	defer cancel()
	conn, rw, err := http.NewResponseController(w).Hijack()
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Could not start the measurement.")
		return
	}
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	if conn.SetDeadline(deadline) != nil {
		return
	}
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	if _, err := fmt.Fprintf(conn, "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: %s\r\n\r\n%s", measureUpgrade, run.hello); err != nil {
		return
	}

	// The Mac asks for each next rate after it has drained the last one.
	// A separate reader also stops a UDP load when the Mac goes away.
	out := &measureWriter{conn: conn}
	next := make(chan struct{})
	go func() {
		defer cancel()
		var b [8]byte
		for range 512 { // more than five clock checks a second for the full run
			if _, err := io.ReadFull(rw.Reader, b[:]); err != nil {
				return
			}
			echo := binary.BigEndian.Uint64(b[:])
			if echo == 0 {
				select {
				case next <- struct{}{}:
				case <-ctx.Done():
					return
				}
			} else if out.send(make([]byte, measureHeader), echo) != nil {
				return
			}
		}
	}()
	for phase, rate := range measureRates {
		select {
		case <-ctx.Done():
			return
		case <-next:
		}
		if phase == 3 {
			select {
			case <-ctx.Done():
				return
			case <-time.After(5 * time.Second):
				return
			case <-run.ready:
			}
			if run.udp.SetWriteDeadline(deadline) != nil {
				return
			}
			defer context.AfterFunc(ctx, func() { run.udp.Close() })()
		}
		var udp net.Conn
		if phase >= 3 {
			udp = run.udp
		}
		if err := out.load(ctx, udp, token, phase, rate, seconds); err != nil {
			return
		}
	}
}

// Each TCP record starts with its size, PC time and the Mac time echoed
// for a clock check. Size zero ends a rate and carries the actual count.
type measureWriter struct {
	mu   sync.Mutex
	conn net.Conn
}

func (w *measureWriter) send(frame []byte, echo uint64) error {
	w.mu.Lock()
	defer w.mu.Unlock()
	n := len(frame)
	if frame == nil {
		frame = make([]byte, measureHeader)
	}
	binary.BigEndian.PutUint32(frame, uint32(n))
	binary.BigEndian.PutUint64(frame[4:], uint64(time.Now().UnixNano()))
	binary.BigEndian.PutUint64(frame[12:], echo)
	_, err := w.conn.Write(frame)
	return err
}

func measureSlot(elapsed time.Duration) int {
	return int(elapsed * measureFPS / time.Second)
}

func (w *measureWriter) load(ctx context.Context, udp net.Conn, token [16]byte, phase, rate, seconds int) error {
	if rate <= 0 || rate > measureMaxMbps {
		return errors.New("rate out of range")
	}
	unit := 1
	if udp != nil {
		unit = measurePacket
	}
	frame := make([]byte, measureUnits(1, rate, 1)+1)
	packet := make([]byte, measurePacket)
	copy(packet, token[:])
	packet[16] = byte(phase)
	if err := w.send(make([]byte, measureHeader), 0); err != nil {
		return err
	}
	start := time.Now()
	count := 0
	for i := 0; i < seconds*measureFPS; i++ {
		sleep(ctx, time.Until(start.Add(time.Duration(i)*time.Second/measureFPS)))
		if ctx.Err() != nil {
			return ctx.Err()
		}
		// Skip missed frames. Catching up after a stall would flood the relay.
		i = max(i, measureSlot(time.Since(start)))
		if i >= seconds*measureFPS {
			break
		}
		n := measureUnits(i+1, rate, unit) - measureUnits(i, rate, unit)
		if udp == nil {
			if err := w.send(frame[:n], 0); err != nil {
				return err
			}
			count++
			continue
		}
		for range n {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			binary.BigEndian.PutUint32(packet[17:], uint32(count))
			if _, err := udp.Write(packet); err != nil {
				return err
			}
			count++
		}
	}
	sleep(ctx, time.Until(start.Add(time.Duration(seconds)*time.Second)))
	return w.send(nil, uint64(count))
}
