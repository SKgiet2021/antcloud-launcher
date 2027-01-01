package main

import (
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

func TestOnlyTheOwnersProgramsReachTheSharedPorts(t *testing.T) {
	head := func(lines ...string) string { return strings.Join(lines, "\r\n") + "\r\n\r\n" }
	cases := []struct {
		name, send string
		ok         bool
	}{
		{"program", head("POST /api/generate HTTP/1.1", "Host: 127.0.0.1:11434") + "{}", true},
		{"own page", head("POST /prompt HTTP/1.1", "Host: 127.0.0.1:8188", "Origin: http://127.0.0.1:8188", "Sec-Fetch-Site: same-origin"), true},
		{"page of a program here", head("GET / HTTP/1.1", "Host: localhost:8188", "Origin: http://localhost:3000"), true},
		{"app", head("POST / HTTP/1.1", "Host: localhost:11434", "Origin: app://obsidian.md"), true},
		{"opened from a link", head("GET / HTTP/1.1", "Host: 127.0.0.1:8188", "Sec-Fetch-Site: cross-site", "Sec-Fetch-Mode: navigate"), true},
		{"no web request", "hi", true},
		{"strange page", head("POST /prompt HTTP/1.1", "Host: 127.0.0.1:8188", "Origin: https://evil.example"), false},
		{"strange picture", head("GET /view HTTP/1.1", "Host: 127.0.0.1:8188", "Sec-Fetch-Site: cross-site", "Sec-Fetch-Mode: no-cors"), false},
		{"strange name", head("GET / HTTP/1.1", "Host: evil.example:8188"), false},
		{"hidden origin", head("POST / HTTP/1.1", "Host: 127.0.0.1:8188", "Origin: null"), false},
		{"broken head", "GET / HTTP/1.1\r\nHost", false},
		{"endless head", "GET / HTTP/1.1\r\nX: " + strings.Repeat("a", guardMostHead+8192), false},
	}
	for _, c := range cases {
		a, b := net.Pipe()
		_ = b.SetDeadline(time.Now().Add(3 * time.Second))
		_ = a.SetDeadline(time.Now().Add(3 * time.Second))
		go func() { _, _ = io.Copy(io.Discard, b) }()
		go func() {
			// In small pieces, as a slow line gives them.
			for s := c.send; s != ""; {
				n := min(700, len(s))
				if _, err := b.Write([]byte(s[:n])); err != nil {
					break
				}
				s = s[n:]
			}
			b.Close()
		}()
		got, _ := io.ReadAll(&pageGuard{Conn: a})
		a.Close()
		want := ""
		if c.ok {
			want = c.send
		}
		if string(got) != want {
			t.Errorf("%s: %d bytes went on, want %d", c.name, len(got), len(want))
		}
	}
}

func TestAHalfClosedConnectionEndsByItself(t *testing.T) {
	old := pipeRest
	pipeRest = 80 * time.Millisecond
	defer func() { pipeRest = old }()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Skip("no sockets here")
	}
	defer ln.Close()
	pair := func() (net.Conn, net.Conn) {
		c, err := net.Dial("tcp", ln.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		s, err := ln.Accept()
		if err != nil {
			t.Fatal(err)
		}
		return c, s
	}
	client, a := pair()
	b, stuck := pair()
	defer stuck.Close()
	done := make(chan struct{})
	go func() { pipe(a, b); close(done) }()
	client.Close()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("the connection to the stuck program never ended")
	}
}
