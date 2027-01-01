package main

import (
	"bufio"
	"bytes"
	"errors"
	"net"
	"net/http"
	"net/url"
	"strings"
)

// The shared programs trust whoever reaches them. On the Mac that is every
// program of the owner, but it must not be a web page that happens to be open
// in the browser: a page may send requests to 127.0.0.1 as well. So the first
// request of every connection is looked at before anything goes to the PC.

const guardMostHead = 64 << 10

var errGuarded = errors.New("refused a web page's request")

type pageGuard struct {
	net.Conn
	checked bool
	held    []byte
}

func (g *pageGuard) CloseWrite() error {
	if cw, ok := g.Conn.(interface{ CloseWrite() error }); ok {
		return cw.CloseWrite()
	}
	return g.Conn.Close()
}

func (g *pageGuard) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	for !g.checked {
		buf := make([]byte, 4096)
		n, err := g.Conn.Read(buf)
		g.held = append(g.held, buf[:n]...)
		end := bytes.Index(g.held, []byte("\r\n\r\n"))
		switch {
		case !maybeHTTP(g.held):
			g.checked = true
		case end >= 0:
			if !allowedHead(g.held[:end+4]) {
				_, _ = g.Conn.Write([]byte("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
				g.held = nil
				return 0, errGuarded
			}
			g.checked = true
		case len(g.held) > guardMostHead:
			g.held = nil
			return 0, errGuarded
		case err != nil:
			// No whole request came: nothing goes to the PC.
			g.held = nil
			return 0, err
		}
	}
	if len(g.held) > 0 {
		n := copy(p, g.held)
		g.held = g.held[n:]
		return n, nil
	}
	return g.Conn.Read(p)
}

// maybeHTTP says whether the bytes so far may be the start of a web request.
func maybeHTTP(b []byte) bool {
	for _, m := range []string{"GET ", "POST ", "PUT ", "DELETE ", "HEAD ", "OPTIONS ", "PATCH ", "CONNECT ", "TRACE "} {
		n := min(len(m), len(b))
		if string(b[:n]) == m[:n] {
			return true
		}
	}
	return false
}

func allowedHead(head []byte) bool {
	req, err := http.ReadRequest(bufio.NewReader(bytes.NewReader(head)))
	if err != nil {
		return false
	}
	// A foreign name that leads to 127.0.0.1 is a page's trick.
	if !loopbackName(req.Host) {
		return false
	}
	if req.Header.Get("Sec-Fetch-Site") == "cross-site" && req.Header.Get("Sec-Fetch-Mode") != "navigate" {
		return false
	}
	origin := req.Header.Get("Origin")
	if origin == "" {
		return true
	}
	u, err := url.Parse(origin)
	if err != nil || origin == "null" {
		return false
	}
	// Apps on the Mac have an origin of their own kind, like app:// or tauri://.
	if u.Scheme != "http" && u.Scheme != "https" {
		return u.Scheme != ""
	}
	return loopbackName(u.Host)
}

func loopbackName(host string) bool {
	name := host
	if h, _, err := net.SplitHostPort(host); err == nil {
		name = h
	}
	name = strings.Trim(strings.ToLower(name), "[]")
	return name == "127.0.0.1" || name == "localhost" || name == "::1"
}
