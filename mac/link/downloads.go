package main

import (
	"encoding/json"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	downloadsVersion = 1
	dlDownloading    = "downloading"
	dlNone           = "none"
	dlUnknown        = "unknown"
)

// Downloads reports whether Steam or Epic is downloading and how long since
// somebody used the PC. Anything it cannot read is unknown, never "none".
type Downloads struct {
	Steam     func() (string, error) // empty means Steam is not installed
	Epic      func() (string, error) // ProgramData; empty means no Epic
	LastInput func() (time.Duration, error)
	Logf      func(string, ...any)
}

type downloadAnswer struct {
	Version          int    `json:"version"`
	Steam            string `json:"steam"`
	Epic             string `json:"epic"`
	LastInputSeconds *int   `json:"lastInputSeconds"`
}

func (d *Downloads) Status() downloadAnswer {
	answer := downloadAnswer{Version: downloadsVersion, Steam: dlUnknown, Epic: dlUnknown}
	if d.Steam != nil {
		if dir, err := d.Steam(); err == nil {
			answer.Steam = steamDownloadState(dir)
		}
	}
	if d.Epic != nil {
		if dir, err := d.Epic(); err == nil {
			answer.Epic = epicDownloadState(dir)
		}
	}
	if d.LastInput != nil {
		if idle, err := d.LastInput(); err == nil {
			seconds := int(idle / time.Second)
			if seconds < 0 {
				seconds = 0
			}
			answer.LastInputSeconds = &seconds
		}
	}
	return answer
}

// Handler answers GET /downloads through the link, with the same gate as games.
func (d *Downloads) Handler(allow func(net.Addr) bool, port int) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /downloads", func(w http.ResponseWriter, r *http.Request) {
		answer := d.Status()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(answer)
	})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get(gamesHeader) != "1" || r.Host != "127.0.0.1:"+strconv.Itoa(port) ||
			!allow(textAddr(r.RemoteAddr)) {
			http.Error(w, "not allowed", http.StatusForbidden)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

// steamFlagsDownloading covers updates required, queued, paused, started or
// running, and every step of one: checking, making room, loading, unpacking and
// moving into place. Not a finished game.
func steamFlagsDownloading(flags int) bool {
	if flags&1 != 0 { // uninstalled
		return false
	}
	const required = 2 | 8 | 16 | 32 | 64 | 128
	const update = 256 | 512 | 1024 | 8388608
	const steps = 65536 | 131072 | 262144 | 524288 | 1048576 | 2097152 | 4194304
	return flags&(required|update|steps) != 0
}

// steamFlagsKnown is false for a state nobody knows the meaning of: that must
// not count as finished.
func steamFlagsKnown(flags int) bool { return flags >= 0 && flags < 1<<24 }

// steamDownloadState reads every Steam library: appmanifest StateFlags and a
// non-empty steamapps\downloading folder in each one.
func steamDownloadState(steam string) string {
	if steam == "" {
		return dlNone
	}
	folders, foldersState := steamLibraries(steam)
	state := foldersState
	for _, folder := range folders {
		switch steamLibraryState(folder) {
		case dlDownloading:
			return dlDownloading
		case dlUnknown:
			state = dlUnknown
		}
	}
	if state == dlUnknown {
		return dlUnknown
	}
	return dlNone
}

func steamLibraries(steam string) ([]string, string) {
	folders := []string{steam}
	data, err := os.ReadFile(filepath.Join(steam, "steamapps", "libraryfolders.vdf"))
	if err != nil {
		// Steam always has this list. Without it a second drive could still be loading.
		return folders, dlUnknown
	}
	v, err := parseVDF(string(data))
	if err != nil {
		return folders, dlUnknown
	}
	root := v.child("libraryfolders")
	if root == noVDF || len(root.kids) == 0 {
		return folders, dlUnknown
	}
	state := dlNone
	libraries := 0
	for _, entry := range root.kids {
		if !steamLibraryKey(entry.name) {
			continue
		}
		libraries++
		p := entry.child("path").text
		if p == "" {
			p = entry.text // the old format: "1" "D:\Games"
		}
		p = filepath.FromSlash(p)
		if p == "" || !filepath.IsAbs(p) {
			state = dlUnknown
			continue
		}
		folders = append(folders, p)
	}
	if libraries == 0 {
		state = dlUnknown
	}
	return folders, state
}

// steamLibraryKey is true for a library's key: digits only. Steam also writes
// other keys into the list, such as contentstatsid and TimeNextStatsReport.
func steamLibraryKey(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func steamLibraryState(folder string) string {
	steamapps := filepath.Join(folder, "steamapps")
	entries, err := os.ReadDir(steamapps)
	if err != nil {
		return dlUnknown
	}
	state := dlNone
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		lower := strings.ToLower(e.Name())
		if !strings.HasPrefix(lower, "appmanifest_") || !strings.HasSuffix(lower, ".acf") {
			continue
		}
		v, err := readVDF(filepath.Join(steamapps, e.Name()))
		if err != nil {
			state = dlUnknown
			continue
		}
		text := v.child("appstate").child("stateflags").text
		flags, err := strconv.Atoi(text)
		if err != nil {
			state = dlUnknown
			continue
		}
		if steamFlagsDownloading(flags) {
			return dlDownloading
		}
		if !steamFlagsKnown(flags) {
			state = dlUnknown
		}
	}
	downloading := filepath.Join(steamapps, "downloading")
	if entries, err := os.ReadDir(downloading); err == nil {
		for _, e := range entries {
			// Steam sometimes leaves an empty folder behind after a download.
			if e.IsDir() {
				if inside, err := os.ReadDir(filepath.Join(downloading, e.Name())); err == nil && len(inside) == 0 {
					continue
				}
			}
			return dlDownloading
		}
	} else if !os.IsNotExist(err) {
		state = dlUnknown
	}
	return state
}

// epicDownloadState reads Epic's manifests for an install that is not finished.
func epicDownloadState(programData string) string {
	if programData == "" {
		return dlNone
	}
	dir := filepath.Join(programData, "Epic", "EpicGamesLauncher", "Data", "Manifests")
	entries, err := os.ReadDir(dir)
	if err != nil {
		if os.IsNotExist(err) {
			return dlNone
		}
		return dlUnknown
	}
	state := dlNone
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(strings.ToLower(e.Name()), ".item") {
			continue
		}
		data, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			state = dlUnknown
			continue
		}
		var m struct {
			Incomplete *bool `json:"bIsIncompleteInstall"`
		}
		if err := json.Unmarshal(data, &m); err != nil {
			state = dlUnknown
			continue
		}
		if m.Incomplete == nil {
			// Half written, or a new format: not known is not the same as finished.
			state = dlUnknown
			continue
		}
		if *m.Incomplete {
			return dlDownloading
		}
	}
	return state
}
