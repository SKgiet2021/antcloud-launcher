package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"time"
)

type measureRecord struct {
	size  int
	stamp int64
	value int64
	at    time.Time
}

func readMeasure(r io.Reader) (measureRecord, error) {
	var h [measureHeader]byte
	var m measureRecord
	if _, err := io.ReadFull(r, h[:]); err != nil {
		return m, err
	}
	m.size = int(binary.BigEndian.Uint32(h[:]))
	m.stamp = int64(binary.BigEndian.Uint64(h[4:]))
	m.value = int64(binary.BigEndian.Uint64(h[12:]))
	if m.size != 0 && (m.size < measureHeader || m.size > measureUnits(1, measureMaxMbps, 1)+1) {
		return m, errors.New("bad frame size")
	}
	if m.size > measureHeader {
		if _, err := io.CopyN(io.Discard, r, int64(m.size-measureHeader)); err != nil {
			return m, err
		}
	}
	m.at = time.Now()
	return m, nil
}

func measureAsk(w io.Writer, stamp int64) error {
	var b [8]byte
	binary.BigEndian.PutUint64(b[:], uint64(stamp))
	_, err := w.Write(b[:])
	return err
}

// The least delayed trip gives the best estimate of the difference between clocks.
type measureClock struct {
	offset int64
	trips  []time.Duration
	best   time.Duration
}

func (c *measureClock) sample(sent, pc, received int64) {
	trip := time.Duration(received - sent)
	if len(c.trips) == 0 || trip < c.best {
		c.best = trip
		c.offset = pc - (sent + int64(trip)/2)
	}
	c.trips = append(c.trips, trip)
}

func measurePercentile(samples []time.Duration, p int) string {
	if len(samples) == 0 {
		return "-"
	}
	slices.Sort(samples)
	return fmt.Sprintf("%.1f", float64(samples[(len(samples)*p-1)/100])/float64(time.Millisecond))
}

type measureRow struct {
	start, last time.Time
	pcStart     int64
	bytes       int
	delays      []time.Duration
	trips       []time.Duration
	gaps        int
	longest     time.Duration
	seen        []bool
	got, late   int
	highest     int
}

func (r *measureRow) arrival(at time.Time) {
	if !r.last.IsZero() {
		gap := at.Sub(r.last)
		r.longest = max(r.longest, gap)
		if gap > 100*time.Millisecond {
			r.gaps++
		}
	}
	r.last = at
}

func (r *measureRow) frame(m measureRecord, offset int64) {
	r.arrival(m.at)
	r.bytes += m.size
	r.delays = append(r.delays, time.Duration(m.at.UnixNano()+offset-m.stamp))
}

func (r *measureRow) packet(seq int, at time.Time) {
	if seq < 0 || seq >= len(r.seen) || r.seen[seq] {
		return
	}
	r.seen[seq] = true
	if seq < r.highest {
		r.late++
	}
	r.highest = max(seq, r.highest)
	r.got++
	r.arrival(at)
}

func (r *measureRow) mbps(end time.Time) float64 {
	return float64(r.bytes*8) / end.Sub(r.start).Seconds() / 1e6
}

func (r *measureRow) loss(sent int) float64 {
	return 100 * float64(sent-r.got) / float64(sent)
}

func measurePath(dir string) string {
	var s Status
	b, err := os.ReadFile(filepath.Join(dir, statusFileName))
	if err != nil || json.Unmarshal(b, &s) != nil || s.State != stateConnected || time.Since(s.At) > 3*checkEvery {
		return "unknown"
	}
	if s.Direct {
		return "direct"
	}
	return "relay"
}

func measureLink(dir, key string, seconds int, out io.Writer) error {
	addr := fmt.Sprintf("127.0.0.1:%d", gamesPort)
	conn, err := net.DialTimeout("tcp", addr, dialTimeout)
	if err != nil {
		return errors.New("start the link in Antcloud first")
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(measureLimit + dialTimeout)); err != nil {
		return err
	}
	// Write straight to the running client. No proxy or redirect gets the key.
	req, err := http.NewRequest("POST", fmt.Sprintf("http://%s/pc/measure?seconds=%d", addr, seconds), nil)
	if err != nil {
		return err
	}
	req.Header.Set(gamesHeader, "1")
	req.Header.Set(pcKeyHeader, key)
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Upgrade", measureUpgrade)
	if err := req.Write(conn); err != nil {
		return err
	}
	reader := bufio.NewReader(conn)
	resp, err := http.ReadResponse(reader, req)
	if err != nil {
		return errors.New("the PC helper did not answer")
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusUnauthorized, http.StatusForbidden:
		return errors.New("check the account and pair this Mac with the PC helper")
	case http.StatusConflict:
		return errors.New("a measurement is already running")
	case http.StatusSwitchingProtocols:
		if resp.Header.Get("Upgrade") != measureUpgrade {
			return errors.New("unexpected answer from the PC helper")
		}
	default:
		return fmt.Errorf("the PC helper refused the measurement (%d), check its version", resp.StatusCode)
	}
	hello := make([]byte, len(measureMagic)+16)
	if _, err := io.ReadFull(reader, hello); err != nil || !isMeasureHello(hello) {
		return errors.New("the PC helper did not start the measurement")
	}

	var clock measureClock
	for range 7 {
		sent := time.Now().UnixNano()
		if err := measureAsk(conn, sent); err != nil {
			return err
		}
		m, err := readMeasure(reader)
		if err != nil || m.size != measureHeader || m.value != sent {
			return errors.New("could not check the PC clock")
		}
		clock.sample(sent, m.stamp, m.at.UnixNano())
	}
	fmt.Fprintf(out, "PC to Mac, %d s each. Times in ms. Median RTT before load %s\n", seconds, measurePercentile(clock.trips, 50))
	fmt.Fprintln(out, "TCP Mbit/s  arrived     p50     p95     p99   worst  gaps>100    RTT   path")

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	records := make(chan measureRecord)
	go func() {
		defer close(records)
		for {
			m, err := readMeasure(reader)
			if err != nil {
				return
			}
			select {
			case records <- m:
			case <-ctx.Done():
				return
			}
		}
	}()

	client := measureClient{conn: conn, records: records, hello: hello, offset: clock.offset, seconds: seconds}
	for phase, rate := range measureRates {
		if phase == 3 {
			fmt.Fprintln(out, "UDP Mbit/s     sent    loss %   out of order    longest gap      RTT   path")
			udp, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: measurePort})
			if err != nil {
				return err
			}
			defer udp.Close()
			_ = udp.SetReadBuffer(localUDPBuffer)
			client.udp = udp
			client.packets = make(chan measureDatagram, 4096)
			go measurePackets(ctx, udp, hello[len(measureMagic):], client.packets)
		}
		if err := client.phase(phase, out, dir); err != nil {
			return fmt.Errorf("%d Mbit/s: %w", rate, err)
		}
	}
	return nil
}

type measureClient struct {
	conn    net.Conn
	records <-chan measureRecord
	hello   []byte
	offset  int64
	seconds int
	udp     *net.UDPConn
	packets chan measureDatagram
}

type measureDatagram struct {
	phase, seq int
	at         time.Time
}

func measurePackets(ctx context.Context, udp *net.UDPConn, token []byte, packets chan<- measureDatagram) {
	defer close(packets)
	var b [measurePacket + 1]byte
	for {
		n, err := udp.Read(b[:])
		if err != nil {
			return
		}
		if n != measurePacket || !bytes.Equal(b[:16], token) {
			continue
		}
		p := measureDatagram{int(b[16]), int(binary.BigEndian.Uint32(b[17:])), time.Now()}
		select {
		case packets <- p:
		case <-ctx.Done():
			return
		}
	}
}

func (c *measureClient) phase(phase int, out io.Writer, dir string) error {
	rate := measureRates[phase]
	records := c.records
	var row measureRow
	if c.udp != nil {
		row.seen = make([]bool, measureUnits(c.seconds*measureFPS, rate, measurePacket))
	}
	if err := measureAsk(c.conn, 0); err != nil {
		return err
	}
	tick := time.NewTicker(200 * time.Millisecond)
	defer tick.Stop()
	var drain <-chan time.Time
	var end measureRecord
	for {
		select {
		case <-tick.C:
			if row.start.IsZero() {
				// Both UDP forwarders drop packets while checking a new sender.
				if phase == 3 {
					if _, err := c.udp.Write(c.hello); err != nil {
						return err
					}
				}
			} else if drain == nil {
				if err := measureAsk(c.conn, time.Now().UnixNano()); err != nil {
					return err
				}
			}
		case p, ok := <-c.packets:
			if !ok {
				return errors.New("the video UDP port stopped answering")
			}
			if p.phase == phase {
				row.packet(p.seq, p.at)
			}
		case m, ok := <-records:
			if !ok {
				return errors.New("measurement stopped, check the link and the video UDP port")
			}
			switch {
			case m.size == 0:
				end = m
				records = nil
				// Late packets can arrive after the TCP count.
				drain = time.After(300 * time.Millisecond)
			case m.size > measureHeader:
				row.frame(m, c.offset)
			case m.value == 0:
				row.start = m.at
				row.pcStart = m.stamp
			case !row.start.IsZero() && m.value >= row.start.UnixNano():
				row.trips = append(row.trips, time.Duration(m.at.UnixNano()-m.value))
			}
		case <-drain:
			return row.print(out, rate, end, measurePath(dir))
		}
		if drain != nil && (c.udp == nil || int64(row.got) == end.value) {
			return row.print(out, rate, end, measurePath(dir))
		}
	}
}

func (r *measureRow) print(out io.Writer, rate int, end measureRecord, path string) error {
	if r.start.IsZero() || end.value <= 0 || !end.at.After(r.start) {
		return errors.New("no timed data arrived")
	}
	rtt := measurePercentile(r.trips, 50)
	if r.seen == nil {
		if int64(len(r.delays)) != end.value {
			return errors.New("incomplete TCP frames")
		}
		fmt.Fprintf(out, "%10d %8.2f %7s %7s %7s %7s %9d %6s   %s\n", rate, r.mbps(end.at),
			measurePercentile(r.delays, 50), measurePercentile(r.delays, 95),
			measurePercentile(r.delays, 99), measurePercentile(r.delays, 100), r.gaps, rtt, path)
	} else {
		if end.value > int64(len(r.seen)) || int64(r.highest) >= end.value || end.stamp <= r.pcStart {
			return errors.New("unexpected UDP count")
		}
		gap := "-"
		if r.got >= 2 {
			gap = fmt.Sprintf("%.1f", float64(r.longest)/float64(time.Millisecond))
		}
		sent := float64(end.value*measurePacket*8) / time.Duration(end.stamp-r.pcStart).Seconds() / 1e6
		fmt.Fprintf(out, "%10d %8.2f %9.2f %14d %14s   %6s   %s\n", rate, sent, r.loss(int(end.value)), r.late, gap, rtt, path)
	}
	return nil
}
