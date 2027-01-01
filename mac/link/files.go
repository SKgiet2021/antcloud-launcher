package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

const partPrefix = ".antcloud-"

// Files receives files from the paired Mac and writes them into one folder on
// the cloud PC. Nothing named in a request can reach outside that folder.
type Files struct {
	Root     func() (string, error)
	Free     func(string) (uint64, error)
	LinkFile func(string, string) error
	Logf     func(string, ...any)

	prep  sync.Mutex
	clean string // the folder whose abandoned parts are gone
	mu    sync.Mutex
}

func (f *Files) logf(format string, args ...any) {
	if f.Logf != nil {
		f.Logf(format, args...)
	}
}

// prepare looks at the folder for every file, so a full disk or a folder that
// was deleted is only in the way for as long as it lasts. What an interrupted
// transfer left behind goes once, before the first file.
func (f *Files) prepare() (string, error) {
	f.prep.Lock()
	defer f.prep.Unlock()
	if f.Root == nil {
		return "", errors.New("no folder")
	}
	root, err := f.Root()
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(root, 0o700); err != nil {
		return "", err
	}
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return "", errors.New("not a plain folder")
	}
	if f.clean != root {
		entries, _ := os.ReadDir(root)
		for _, e := range entries {
			if !e.IsDir() && isPart(e.Name()) {
				_ = os.Remove(filepath.Join(root, e.Name()))
			}
		}
		f.clean = root
	}
	return root, nil
}

func isPart(name string) bool {
	return strings.HasPrefix(name, partPrefix) && strings.HasSuffix(name, ".part")
}

// refuse answers for a file that could not be written. The log gets no names.
func (f *Files) refuse(w http.ResponseWriter, stage string, err error) {
	f.logf("file %s: %s", stage, safeErr(err))
	if diskFullError(err) {
		writeFileError(w, http.StatusInsufficientStorage, "noRoom")
		return
	}
	writeFileError(w, http.StatusInternalServerError, "failed")
}

// Handler answers PUT /files?name=... only through the link and only for the
// same Tailscale account as this PC, with the same gate as the games routes.
func (f *Files) Handler(allow func(net.Addr) bool, port int) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("PUT /files", f.put)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get(gamesHeader) != "1" || r.Host != "127.0.0.1:"+strconv.Itoa(port) ||
			!allow(textAddr(r.RemoteAddr)) {
			http.Error(w, "not allowed", http.StatusForbidden)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

func (f *Files) put(w http.ResponseWriter, r *http.Request) {
	name := r.URL.Query().Get("name")
	if strings.TrimSpace(name) == "" {
		writeFileError(w, http.StatusBadRequest, "badName")
		return
	}
	size := r.ContentLength
	if size < 0 {
		writeFileError(w, http.StatusLengthRequired, "badLength")
		return
	}

	root, err := f.prepare()
	if err != nil {
		f.refuse(w, "folder", err)
		return
	}
	if f.Free != nil {
		if free, err := f.Free(root); err == nil && size > 0 && uint64(size) > free {
			writeFileError(w, http.StatusInsufficientStorage, "noRoom")
			return
		}
	}

	temp, err := os.CreateTemp(root, partPrefix+"*.part")
	if err != nil {
		f.refuse(w, "start", err)
		return
	}
	tempPath := temp.Name()
	final := false
	defer func() {
		if !final {
			_ = temp.Close()
			_ = os.Remove(tempPath)
		}
	}()

	// The server's time limits are for short questions. A file may take hours: only a sender
	// that stops sending is cut off.
	rc := http.NewResponseController(w)
	written, err := io.CopyN(temp, &patientReader{r.Body, func() {
		_ = rc.SetReadDeadline(time.Now().Add(fileStall))
	}}, size)
	_ = rc.SetWriteDeadline(time.Now().Add(fileStall))
	if err != nil || written != size {
		if diskFullError(err) {
			f.refuse(w, "write", err)
			return
		}
		f.logf("file broke off: %s", safeErr(err))
		writeFileError(w, http.StatusBadRequest, "incomplete")
		return
	}
	if err := temp.Close(); err != nil {
		f.refuse(w, "close", err)
		return
	}

	saved, err := f.finalize(tempPath, safeFileName(name))
	if err != nil {
		f.refuse(w, "save", err)
		return
	}
	final = true
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusCreated)
	_ = json.NewEncoder(w).Encode(map[string]string{"name": saved})
}

// How long a sender may send nothing in the middle of a file.
var fileStall = 60 * time.Second

// patientReader starts the time limit anew before each piece.
type patientReader struct {
	r     io.Reader
	again func()
}

func (p *patientReader) Read(b []byte) (int, error) {
	p.again()
	return p.r.Read(b)
}

func writeFileError(w http.ResponseWriter, status int, code string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": code})
}

// finalize gives the finished part a free name in the folder, adding a number
// when the name is taken. It never replaces an existing file or follows a link.
func (f *Files) finalize(tempPath, base string) (string, error) {
	link := f.LinkFile
	if link == nil {
		link = os.Link
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	root := filepath.Dir(tempPath)
	for n := 1; n <= 100000; n++ {
		candidate := base
		if n > 1 {
			candidate = numberedName(base, n)
		}
		err := link(tempPath, filepath.Join(root, candidate))
		if err == nil {
			_ = os.Remove(tempPath)
			return candidate, nil
		}
		if os.IsExist(err) {
			continue
		}
		if _, statErr := os.Lstat(filepath.Join(root, candidate)); statErr == nil {
			continue
		}
		return "", err
	}
	return "", errors.New("no free name")
}

func numberedName(base string, n int) string {
	suffix := fmt.Sprintf(" (%d)", n)
	base = truncateFileName(base, 255-len(suffix))
	ext := filepath.Ext(base)
	stem := strings.TrimSuffix(base, ext)
	if stem == "" {
		stem, ext = base, ""
	}
	return stem + suffix + ext
}

const maxNameUnits = 240

var reservedNames = map[string]bool{
	"CON": true, "PRN": true, "AUX": true, "NUL": true,
}

// safeFileName keeps every file a normal name in the one folder on Windows:
// no separators or other invalid characters, no trailing dots or spaces, no
// reserved device name, and not too long.
func safeFileName(raw string) string {
	var b strings.Builder
	for _, r := range raw {
		switch {
		case r < 0x20 || r == 0x7f || strings.ContainsRune(`<>:"/\|?*`, r):
			b.WriteRune('_')
		default:
			b.WriteRune(r)
		}
	}
	name := strings.TrimRight(b.String(), " .")
	if name == "" {
		return "file"
	}
	// A name like that of an unfinished transfer would be cleared away later.
	if isReservedName(name) || isPart(name) {
		name = "_" + name
	}
	return truncateFileName(name, maxNameUnits)
}

func isReservedName(name string) bool {
	base := name
	if i := strings.IndexByte(base, '.'); i >= 0 {
		base = base[:i]
	}
	base = strings.ToUpper(strings.TrimRight(base, " "))
	if reservedNames[base] {
		return true
	}
	if len(base) == 4 && (strings.HasPrefix(base, "COM") || strings.HasPrefix(base, "LPT")) &&
		base[3] >= '1' && base[3] <= '9' {
		return true
	}
	return false
}

func truncateFileName(name string, maxUnits int) string {
	if utf16Len(name) <= maxUnits {
		return name
	}
	ext := filepath.Ext(name)
	if utf16Len(ext) >= maxUnits/2 {
		ext = ""
	}
	stem := strings.TrimSuffix(name, ext)
	keep := maxUnits - utf16Len(ext)
	stem = strings.TrimRight(trimToUnits(stem, keep), " .")
	if stem == "" {
		stem = "file"
	}
	return stem + ext
}

func utf16Len(s string) int {
	n := 0
	for _, r := range s {
		if r > 0xFFFF {
			n += 2
		} else {
			n++
		}
	}
	return n
}

func trimToUnits(s string, max int) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		u := 1
		if r > 0xFFFF {
			u = 2
		}
		if n+u > max {
			break
		}
		b.WriteRune(r)
		n += u
	}
	return b.String()
}
