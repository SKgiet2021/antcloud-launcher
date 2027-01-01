package main

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	outboxFolderName = "To Mac"
	outboxSentName   = "Sent"
	outboxMaxFiles   = 200
	outboxWaitMax    = 30 * time.Second
	outboxSendLimit  = int64(20) << 30 // the assistant sends nothing bigger
	outboxHeadroom   = uint64(64) << 20
)

// How long a file must keep its size and time before it is offered, and how
// often the folder is looked at while somebody waits.
var (
	outboxStableFor = 2 * time.Second
	outboxLookEvery = time.Second
)

var (
	errOutboxGone    = errors.New("gone")
	errOutboxChanged = errors.New("changed")
)

// Outbox hands files from Downloads\To Mac on the PC to the Mac. Nothing named
// in a request is used as a path: only files by an id made when they were seen.
type Outbox struct {
	Root     func() (string, error)
	LinkFile func(string, string) error
	Logf     func(string, ...any)

	mu       sync.Mutex
	scanning bool
	scanCh   chan struct{}
	lastScan time.Time
	haveSnap bool
	snap     outboxSnapshot
	lastErr  error

	seen   map[string]time.Time // id -> first look without a change
	moveMu sync.Mutex
}

func (o *Outbox) logf(format string, args ...any) {
	if o.Logf != nil {
		o.Logf(format, args...)
	}
}

func newOutbox(logf func(string, ...any)) *Outbox {
	o := &Outbox{Root: toMacRoot, Logf: logf}
	// Make the folder at start if it is not there yet, and nothing else in it.
	_, _ = o.prepareRoot()
	return o
}

// outboxRef is everything an id is made of. It never holds a path.
type outboxRef struct {
	name   string
	size   int64
	mod    int64 // Unix nanoseconds
	fileID string
}

func (r outboxRef) id() string {
	return base64.RawURLEncoding.EncodeToString([]byte(r.name)) + "." +
		strconv.FormatInt(r.size, 10) + "." +
		strconv.FormatInt(r.mod, 10) + "." + r.fileID
}

func parseOutboxID(id string) (outboxRef, bool) {
	parts := strings.Split(id, ".")
	if len(parts) != 4 {
		return outboxRef{}, false
	}
	raw, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return outboxRef{}, false
	}
	name := string(raw)
	if !outboxRequestName(name) {
		return outboxRef{}, false
	}
	size, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || size < 0 {
		return outboxRef{}, false
	}
	mod, err := strconv.ParseInt(parts[2], 10, 64)
	if err != nil {
		return outboxRef{}, false
	}
	return outboxRef{name: name, size: size, mod: mod, fileID: parts[3]}, true
}

// outboxRequestName is a plain single name as an id can carry it.
func outboxRequestName(name string) bool {
	if name == "" || name == "." || name == ".." || !utf8.ValidString(name) {
		return false
	}
	if strings.ContainsAny(name, "/\\\x00") || filepath.Base(name) != name {
		return false
	}
	for _, r := range name {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

func outboxNameAllowed(name string, info os.FileInfo) bool {
	if !outboxRequestName(name) {
		return false
	}
	lower := strings.ToLower(name)
	if strings.HasPrefix(name, ".") {
		return false
	}
	// A file called Sent would stand where the folder for sent files goes.
	if lower == "desktop.ini" || lower == "thumbs.db" || strings.EqualFold(name, outboxSentName) {
		return false
	}
	if strings.HasPrefix(lower, partPrefix) {
		return false
	}
	if strings.HasSuffix(lower, ".part") || strings.HasSuffix(lower, ".crdownload") || strings.HasSuffix(lower, ".tmp") {
		return false
	}
	return !outboxHiddenFile(info)
}

func outboxRefFor(path, name string, info os.FileInfo) outboxRef {
	fileID := ""
	if id, err := pcFileID(path); err == nil {
		fileID = id
	}
	return outboxRef{name: name, size: info.Size(), mod: info.ModTime().UnixNano(), fileID: fileID}
}

func outboxHandleRef(name string, f *os.File) (outboxRef, error) {
	info, err := f.Stat()
	if err != nil {
		return outboxRef{}, err
	}
	fileID, err := outboxHandleFileID(f)
	if err != nil {
		return outboxRef{}, err
	}
	return outboxRef{name: name, size: info.Size(), mod: info.ModTime().UnixNano(), fileID: fileID}, nil
}

// outboxEnsureDir makes sure dir is there and is a plain folder, never a link
// or a reparse point.
func outboxEnsureDir(dir string) (string, error) {
	info, err := os.Lstat(dir)
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			return "", err
		}
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return "", err
		}
		info, err = os.Lstat(dir)
		if err != nil {
			return "", err
		}
	}
	if !outboxPlainDir(dir, info) {
		return "", errors.New("not a plain folder")
	}
	return dir, nil
}

func (o *Outbox) prepareRoot() (string, error) {
	if o.Root == nil {
		return "", errors.New("no folder")
	}
	root, err := o.Root()
	if err != nil {
		return "", err
	}
	return outboxEnsureDir(root)
}

type outboxEntry struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Size     int64  `json:"size"`
	Modified string `json:"modified"`

	ref  outboxRef
	path string
	mod  time.Time
}

type outboxSnapshot struct {
	Token   string        `json:"token"`
	Folder  string        `json:"folder"`
	Files   []outboxEntry `json:"files"`
	Skipped int           `json:"skipped"`
}

func outboxToken(s outboxSnapshot) string {
	h := sha256.New()
	fmt.Fprintf(h, "%d\n", s.Skipped)
	for _, f := range s.Files {
		fmt.Fprintf(h, "%s\n%s\n%d\n%s\n", f.ID, f.Name, f.Size, f.Modified)
	}
	return hex.EncodeToString(h.Sum(nil))[:32]
}

// scan looks at the folder once. Only a scan touches o.seen.
func (o *Outbox) scan() (outboxSnapshot, error) {
	snap := outboxSnapshot{Folder: outboxFolderName, Files: make([]outboxEntry, 0)}
	root, err := o.prepareRoot()
	if err != nil {
		return snap, err
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		return snap, err
	}
	now := time.Now()
	seen := make(map[string]time.Time)
	ready := make([]outboxEntry, 0)
	skipped := 0
	for _, e := range entries {
		name := e.Name()
		path := filepath.Join(root, name)
		info, err := e.Info()
		if err != nil {
			continue
		}
		if info.IsDir() {
			if !strings.EqualFold(name, outboxSentName) && outboxPlainDir(path, info) {
				skipped++
			}
			continue
		}
		if !outboxNameAllowed(name, info) || !outboxPlainFile(path, info) {
			continue
		}
		f, err := outboxOpenRead(path)
		if err != nil {
			continue // in use for writing, or not readable
		}
		_ = f.Close()
		ref := outboxRefFor(path, name, info)
		id := ref.id()
		first, ok := o.seen[id]
		if !ok {
			first = now
		}
		seen[id] = first
		if now.Sub(first) < outboxStableFor && now.Sub(info.ModTime()) < outboxStableFor {
			continue
		}
		ready = append(ready, outboxEntry{
			ID: id, Name: name, Size: ref.size,
			Modified: info.ModTime().UTC().Format(time.RFC3339Nano),
			ref:      ref, path: path, mod: info.ModTime(),
		})
	}
	o.seen = seen
	sort.SliceStable(ready, func(i, j int) bool {
		if !ready[i].mod.Equal(ready[j].mod) {
			return ready[i].mod.Before(ready[j].mod)
		}
		return ready[i].Name < ready[j].Name
	})
	if len(ready) > outboxMaxFiles {
		ready = ready[:outboxMaxFiles]
	}
	snap.Files = ready
	snap.Skipped = skipped
	snap.Token = outboxToken(snap)
	return snap, nil
}

// look returns the folder as it is now, scanning at most once a look period and
// only when somebody asks.
func (o *Outbox) look(ctx context.Context) (outboxSnapshot, error) {
	for {
		o.mu.Lock()
		if o.scanning {
			ch := o.scanCh
			o.mu.Unlock()
			select {
			case <-ch:
				continue
			case <-ctx.Done():
				return outboxSnapshot{}, ctx.Err()
			}
		}
		if o.haveSnap && time.Since(o.lastScan) < outboxLookEvery {
			snap, err := o.snap, o.lastErr
			o.mu.Unlock()
			return snap, err
		}
		o.scanning = true
		o.scanCh = make(chan struct{})
		o.mu.Unlock()
		snap, err := o.scan()
		o.mu.Lock()
		o.snap, o.lastErr, o.haveSnap = snap, err, true
		o.lastScan = time.Now()
		o.scanning = false
		close(o.scanCh)
		o.mu.Unlock()
		return snap, err
	}
}

// Handler answers GET /outbox, GET /outbox/file and POST /outbox/done through
// the link only, with the same gate as the files route.
func (o *Outbox) Handler(allow func(net.Addr) bool, port int) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /outbox", o.list)
	mux.HandleFunc("GET /outbox/file", o.file)
	mux.HandleFunc("POST /outbox/done", o.done)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get(gamesHeader) != "1" || r.Host != "127.0.0.1:"+strconv.Itoa(port) ||
			!allow(textAddr(r.RemoteAddr)) {
			http.Error(w, "not allowed", http.StatusForbidden)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

func (o *Outbox) writeList(w http.ResponseWriter, snap outboxSnapshot) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(snap)
}

func (o *Outbox) list(w http.ResponseWriter, r *http.Request) {
	wait := 0
	if n, err := strconv.Atoi(r.URL.Query().Get("wait")); err == nil {
		wait = n
	}
	if wait < 0 {
		wait = 0
	}
	if maxWait := int(outboxWaitMax / time.Second); wait > maxWait {
		wait = maxWait
	}
	since := r.URL.Query().Get("since")
	deadline := time.Now().Add(time.Duration(wait) * time.Second)
	for {
		snap, err := o.look(r.Context())
		if err != nil {
			if r.Context().Err() != nil {
				return
			}
			o.logf("outbox list: %s", safeErr(err))
			writeFileError(w, http.StatusInternalServerError, "failed")
			return
		}
		if wait == 0 || since == "" || since != snap.Token {
			o.writeList(w, snap)
			return
		}
		remain := time.Until(deadline)
		if remain <= 0 {
			o.writeList(w, snap)
			return
		}
		o.mu.Lock()
		next := time.Until(o.lastScan.Add(outboxLookEvery))
		o.mu.Unlock()
		if next < 0 {
			next = 0
		}
		if next > remain {
			next = remain
		}
		timer := time.NewTimer(next)
		select {
		case <-timer.C:
		case <-r.Context().Done():
			timer.Stop()
			return
		}
	}
}

// findOutboxFile looks for the exact name of ref in root, never following a
// link. A different id for the same name is "changed"; no such file is "gone".
func findOutboxFile(root string, ref outboxRef, id string) (string, outboxRef, error) {
	entries, err := os.ReadDir(root)
	if err != nil {
		return "", outboxRef{}, err
	}
	found := false
	for _, e := range entries {
		if e.Name() == ref.name {
			found = true
			break
		}
	}
	if !found {
		return "", outboxRef{}, errOutboxGone
	}
	path := filepath.Join(root, ref.name)
	info, err := os.Lstat(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return "", outboxRef{}, errOutboxGone
		}
		return "", outboxRef{}, err
	}
	if info.IsDir() || !outboxNameAllowed(ref.name, info) || !outboxPlainFile(path, info) {
		return "", outboxRef{}, errOutboxGone
	}
	cur := outboxRefFor(path, ref.name, info)
	if cur.id() != id {
		return "", outboxRef{}, errOutboxChanged
	}
	return path, cur, nil
}

func (o *Outbox) file(w http.ResponseWriter, r *http.Request) {
	id := r.URL.Query().Get("id")
	ref, ok := parseOutboxID(id)
	if !ok {
		writeFileError(w, http.StatusNotFound, "gone")
		return
	}
	root, err := o.prepareRoot()
	if err != nil {
		o.logf("outbox file folder: %s", safeErr(err))
		writeFileError(w, http.StatusInternalServerError, "failed")
		return
	}
	path, _, err := findOutboxFile(root, ref, id)
	if err != nil {
		switch {
		case errors.Is(err, errOutboxGone):
			writeFileError(w, http.StatusNotFound, "gone")
		case errors.Is(err, errOutboxChanged):
			writeFileError(w, http.StatusConflict, "changed")
		default:
			o.logf("outbox file: %s", safeErr(err))
			writeFileError(w, http.StatusInternalServerError, "failed")
		}
		return
	}
	f, err := outboxOpenRead(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeFileError(w, http.StatusNotFound, "gone")
			return
		}
		if outboxBusyError(err) {
			// Another program is writing it: it comes again when that is over.
			writeFileError(w, http.StatusServiceUnavailable, "busy")
			return
		}
		writeFileError(w, http.StatusConflict, "changed")
		return
	}
	defer f.Close()
	live, err := outboxHandleRef(ref.name, f)
	if err != nil || live.id() != id {
		writeFileError(w, http.StatusConflict, "changed")
		return
	}
	size := live.size
	start := int64(0)
	status := http.StatusOK
	if rh := strings.TrimSpace(r.Header.Get("Range")); rh != "" {
		rest, ok := strings.CutPrefix(rh, "bytes=")
		rest = strings.TrimSpace(rest)
		if !ok || !strings.HasSuffix(rest, "-") || strings.Contains(rest, ",") {
			writeFileError(w, http.StatusRequestedRangeNotSatisfiable, "range")
			return
		}
		n, err := strconv.ParseInt(strings.TrimSuffix(rest, "-"), 10, 64)
		if err != nil || n < 0 || n >= size {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
			writeFileError(w, http.StatusRequestedRangeNotSatisfiable, "range")
			return
		}
		start = n
		status = http.StatusPartialContent
	}
	if start > 0 {
		if _, err := f.Seek(start, io.SeekStart); err != nil {
			o.logf("outbox seek: %s", safeErr(err))
			writeFileError(w, http.StatusInternalServerError, "failed")
			return
		}
	}
	h := w.Header()
	h.Set("Content-Type", "application/octet-stream")
	h.Set("Accept-Ranges", "bytes")
	h.Set("Content-Length", strconv.FormatInt(size-start, 10))
	if status == http.StatusPartialContent {
		h.Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, size-1, size))
	}
	// The server's time limits are short; only a receiver that stops reading
	// is cut off, not a long file.
	rc := http.NewResponseController(w)
	_ = rc.SetWriteDeadline(time.Now().Add(fileStall))
	w.WriteHeader(status)
	buf := make([]byte, 64<<10)
	for {
		if r.Context().Err() != nil {
			return
		}
		n, rerr := f.Read(buf)
		if n > 0 {
			_ = rc.SetWriteDeadline(time.Now().Add(fileStall))
			if _, werr := w.Write(buf[:n]); werr != nil {
				return
			}
		}
		if rerr != nil {
			if !errors.Is(rerr, io.EOF) {
				o.logf("outbox send broke off: %s", safeErr(rerr))
			}
			return
		}
	}
}

func (o *Outbox) done(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	id := q.Get("id")
	ref, ok := parseOutboxID(id)
	if !ok {
		writeFileError(w, http.StatusNotFound, "gone")
		return
	}
	size, err := strconv.ParseInt(q.Get("size"), 10, 64)
	if err != nil || size < 0 || size != ref.size {
		writeFileError(w, http.StatusConflict, "changed")
		return
	}
	root, err := o.prepareRoot()
	if err != nil {
		o.logf("outbox done folder: %s", safeErr(err))
		writeFileError(w, http.StatusInternalServerError, "failed")
		return
	}
	path, cur, err := findOutboxFile(root, ref, id)
	if err != nil {
		switch {
		case errors.Is(err, errOutboxGone):
			writeFileError(w, http.StatusNotFound, "gone")
		case errors.Is(err, errOutboxChanged):
			writeFileError(w, http.StatusConflict, "changed")
		default:
			o.logf("outbox done find: %s", safeErr(err))
			writeFileError(w, http.StatusInternalServerError, "failed")
		}
		return
	}
	if cur.size != size {
		writeFileError(w, http.StatusConflict, "changed")
		return
	}
	f, err := outboxOpenForMove(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeFileError(w, http.StatusNotFound, "gone")
			return
		}
		if outboxBusyError(err) {
			// Another program is writing it: it comes again when that is over.
			writeFileError(w, http.StatusServiceUnavailable, "busy")
			return
		}
		writeFileError(w, http.StatusConflict, "changed")
		return
	}
	defer f.Close()
	live, err := outboxHandleRef(ref.name, f)
	if err != nil || live.id() != id || live.size != size {
		writeFileError(w, http.StatusConflict, "changed")
		return
	}
	sentDir, err := outboxEnsureDir(filepath.Join(root, outboxSentName))
	if err != nil {
		o.logf("outbox sent folder: %s", safeErr(err))
		writeFileError(w, http.StatusInternalServerError, "failed")
		return
	}
	saved, err := o.moveToSent(f, sentDir, ref.name)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeFileError(w, http.StatusNotFound, "gone")
		} else if errors.Is(err, errOutboxChanged) {
			writeFileError(w, http.StatusConflict, "changed")
		} else {
			o.logf("outbox done move: %s", safeErr(err))
			writeFileError(w, http.StatusInternalServerError, "failed")
		}
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]string{"name": saved})
}

// moveToSent moves the file under a free name into Sent, never replacing or
// deleting anything. A taken name gets " (2)" and so on.
func (o *Outbox) moveToSent(f *os.File, sentDir, base string) (string, error) {
	src := f.Name()
	info, err := os.Lstat(src)
	if err != nil {
		return "", err
	}
	if info.IsDir() || !outboxNameAllowed(base, info) || !outboxPlainFile(src, info) {
		return "", errOutboxChanged
	}
	o.moveMu.Lock()
	defer o.moveMu.Unlock()
	for n := 1; n <= 100000; n++ {
		candidate := base
		if n > 1 {
			candidate = numberedName(base, n)
		}
		dst := filepath.Join(sentDir, candidate)
		if o.LinkFile != nil {
			err = o.LinkFile(src, dst)
		} else {
			err = outboxRename(f, dst)
		}
		if err == nil {
			return candidate, nil
		}
		if os.IsExist(err) {
			continue
		}
		if _, statErr := os.Lstat(dst); statErr == nil {
			continue
		}
		return "", err
	}
	return "", errors.New("no free name")
}

// outboxLinkInto gives a finished part a free name in dir and removes the part.
// It never replaces anything.
func outboxLinkInto(tempPath, dir, base string, link func(string, string) error) (string, error) {
	if link == nil {
		link = os.Link
	}
	for n := 1; n <= 100000; n++ {
		// Keep the Sent folder free even before the first file arrives.
		if n == 1 && strings.EqualFold(base, outboxSentName) {
			continue
		}
		candidate := base
		if n > 1 {
			candidate = numberedName(base, n)
		}
		dst := filepath.Join(dir, candidate)
		err := link(tempPath, dst)
		if err == nil {
			_ = os.Remove(tempPath)
			return candidate, nil
		}
		if os.IsExist(err) {
			continue
		}
		if _, statErr := os.Lstat(dst); statErr == nil {
			continue
		}
		return "", err
	}
	return "", errors.New("no free name")
}
