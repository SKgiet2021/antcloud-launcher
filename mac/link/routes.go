package main

import (
	"net"
	"net/http"
)

// hostHandler puts the routes of the in-link HTTP server together on one port.
// Each part keeps its own gate; this only picks which one answers.
func hostHandler(l *Link, allow func(net.Addr) bool, port int) http.Handler {
	var games, files, downloads http.Handler
	if l.Games != nil {
		games = l.Games.Handler(allow, port)
	}
	if l.Files != nil {
		files = l.Files.Handler(allow, port)
	}
	if l.Downloads != nil {
		downloads = l.Downloads.Handler(allow, port)
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/files" && files != nil:
			files.ServeHTTP(w, r)
		case r.URL.Path == "/downloads" && downloads != nil:
			downloads.ServeHTTP(w, r)
		case games != nil:
			games.ServeHTTP(w, r) // and what the assistant on the Mac asks for; it knows its own paths
		default:
			http.NotFound(w, r)
		}
	})
}
