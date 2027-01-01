package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"
)

// File actions for /pc/do: find, delete to the Recycle Bin, rename, move, and
// the Recycle Bin itself. All checks and answers are plain Go; the Windows
// calls are fields on PC so the tests need no Windows.

var (
	errPCNoRecycle   = errors.New("Windows cannot move it to the Recycle Bin")
	errPCGone        = errors.New("Windows deleted it for good")
	errPCBusy        = errors.New("the file is in use")
	errPCExists      = errors.New("the name is taken")
	errPCNotFound    = errors.New("the file is not there")
	errPCTimeout     = errors.New("Windows did not answer in time")
	errPCUncertain   = errors.New("it is not known whether Windows did it")
	errPCBinChanged  = errors.New("the Recycle Bin changed")
	errPCFileChanged = errors.New("the file changed")

	pcSayUncertain = "Windows did not answer in time. Look whether it did."
	pcBinChanged   = "The Recycle Bin has changed since you looked. Look again."
	pcBinNotRead   = "Windows could not show what is in the Recycle Bin, so nothing was emptied."
	pcFileChanged  = " has changed since you looked. Look again."
)

const (
	pcMaxFiles       = 10
	pcMaxNameLen     = 255
	pcMaxPathUnit    = 260 // MAX_PATH in UTF-16 units, with the ending zero
	pcMaxFolderParts = 8

	fofSilent            = 0x0004
	fofNoConfirmation    = 0x0010
	fofAllowUndo         = 0x0040
	fofNoErrorUI         = 0x0400
	fofWantNukeWarning   = 0x4000 // the person on the PC is asked before anything is deleted for good
	fofxRecycleOnDelete  = 0x00080000
	fofxEarlyFailure     = 0x00100000
	foMove               = 0x0001
	tsfRecycleIfPossible = 0x00000080
	driveFixed           = 3
	sherbNoConfirmation  = 0x0001
	sherbNoProgressUI    = 0x00000002
	sherbNoSound         = 0x00000004
)

// shFileOpStructW is SHFILEOPSTRUCTW from shellapi.h. Windows uses natural
// alignment for it, also on 64-bit, and Go lays these fields out the same way.
type shFileOpStructW struct {
	hwnd                  uintptr
	wFunc                 uint32
	pFrom                 *uint16
	pTo                   *uint16
	fFlags                uint16
	fAnyOperationsAborted int32
	hNameMappings         uintptr
	lpszProgressTitle     *uint16
}

// shQueryRbInfo is SHQUERYRBINFO from shellapi.h. The explicit padding keeps
// the 64-bit fields at the offsets Windows uses.
type shQueryRbInfo struct {
	cbSize   uint32
	_        uint32
	size     int64
	numItems int64
}

// pcFile is one answer of find_file.
type pcFile struct {
	Folder string `json:"folder"`
	Name   string `json:"name"`
	Dir    bool   `json:"dir"`
	ID     string `json:"id,omitempty"`
}

// pcShellBusy holds one shell call at a time, so a call that hangs leaves at
// most one goroutine waiting on Windows. Others time out and carry on.
var pcShellBusy = make(chan struct{}, 1)

// pcShellJob lets a running shell call see that its caller has given up.
type pcShellJob struct {
	ctx   context.Context
	mu    sync.Mutex
	state int // 0 not begun, 1 change begun, 2 given up before it, 3 given up during it
}

// check is asked between stages, before anything is changed.
func (j *pcShellJob) check() error {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.state >= 2 || (j.ctx != nil && j.ctx.Err() != nil) {
		return errPCTimeout
	}
	return nil
}

// begin is asked right before the change itself.
func (j *pcShellJob) begin() error {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.state >= 2 || (j.ctx != nil && j.ctx.Err() != nil) {
		return errPCTimeout
	}
	j.state = 1
	return nil
}

// giveUp is called when the time limit is reached.
func (j *pcShellJob) giveUp() error {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.state == 1 || j.state == 3 {
		j.state = 3
		return errPCUncertain
	}
	j.state = 2
	return errPCTimeout
}

// pcShellRun runs a Windows shell call with a time limit. The call is told
// when the caller gives up, so it stops before any change not yet begun; a
// change already begun answers that its outcome is not known.
func pcShellRun(limit time.Duration, f func(*pcShellJob) error) error {
	return pcShellRunCtx(context.Background(), pcShellBusy, limit, f)
}

func pcShellRunCtx(parent context.Context, slot chan struct{}, limit time.Duration, f func(*pcShellJob) error) error {
	ctx, cancel := context.WithTimeout(parent, limit)
	defer cancel()
	select {
	case slot <- struct{}{}:
	case <-ctx.Done():
		return errPCTimeout
	}
	job := &pcShellJob{ctx: ctx}
	done := make(chan error, 1)
	go func() {
		defer func() { <-slot }()
		var err error
		func() {
			defer func() {
				if r := recover(); r != nil {
					err = fmt.Errorf("shell call broke off: %v", r)
				}
			}()
			if err = job.check(); err == nil {
				err = f(job)
			}
		}()
		done <- err
	}()
	select {
	case err := <-done:
		return err
	case <-ctx.Done():
		select {
		case err := <-done:
			return err
		default:
		}
		return job.giveUp()
	}
}

// pcShellWithin is the simple form for a call that changes nothing.
func pcShellWithin(limit time.Duration, f func() error) error {
	return pcShellRun(limit, func(*pcShellJob) error { return f() })
}

func pcCheckFileID(path, id string) error {
	if id == "" {
		return nil
	}
	now, err := pcFileID(path)
	if err != nil || now != id {
		return errPCFileChanged
	}
	return nil
}

func (p *PC) changeFile(limit time.Duration, path, to, id string, change func() error) error {
	if id == "" {
		return change()
	}
	if err := pcCheckFileID(path, id); err != nil {
		return err
	}
	return pcShellRun(limit, func(job *pcShellJob) error {
		// Another file may have taken its place while we waited.
		if err := pcCheckFileID(path, id); err != nil {
			return err
		}
		if p.fileByID != nil {
			return p.fileByID(job, path, to, id)
		}
		if err := job.begin(); err != nil {
			return err
		}
		return change()
	})
}

func (p *PC) binNow() (int, int64, bool, error) {
	if p.BinInfo != nil {
		count, bytes, err := p.BinInfo()
		return count, bytes, true, err
	}
	if p.BinCount != nil {
		count, err := p.BinCount()
		return count, 0, false, err
	}
	return 0, 0, false, errors.New("no Recycle Bin reader")
}

// The final check runs inside a shell job, so snapshots need their own slot.
var pcSnapshotBusy = make(chan struct{}, 1)

func pcReadBinSnapshot(ctx context.Context, read func(context.Context) (string, error)) (string, error) {
	var snap string
	err := pcShellRunCtx(ctx, pcSnapshotBusy, 5*time.Second, func(job *pcShellJob) error {
		var err error
		snap, err = read(job.ctx)
		if err != nil {
			return err
		}
		return job.check()
	})
	if err != nil {
		return "", err
	}
	return snap, nil
}

// binSnap reads the list of the bin's own entries, as a hex SHA-256.
func (p *PC) binSnap(ctx context.Context) (string, bool) {
	read := p.binSnapCtx
	if f := p.BinSnapshot; f != nil {
		read = func(context.Context) (string, error) { return f() }
	}
	if read == nil {
		return "", false
	}
	s, err := pcReadBinSnapshot(ctx, read)
	if err != nil || s == "" {
		return "", false
	}
	return s, true
}

// pcBinSnapshotFolders hashes the $I entries of the given Recycle Bin folders:
// name, size and time of last change, sorted, never the names themselves.
func pcBinSnapshotFolders(folders []string) (string, error) {
	return pcBinSnapshotFoldersCtx(context.Background(), folders)
}

func pcBinSnapshotFoldersCtx(ctx context.Context, folders []string) (string, error) {
	type binEntry struct {
		folder string
		name   string
		size   int64
		mod    int64
	}
	var all []binEntry
	for _, folder := range folders {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		entries, err := os.ReadDir(folder)
		if err != nil {
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			return "", errors.New("could not read the Recycle Bin")
		}
		for _, e := range entries {
			if err := ctx.Err(); err != nil {
				return "", err
			}
			name := e.Name()
			if len(name) < 2 || !strings.EqualFold(name[:2], "$I") {
				continue
			}
			info, err := e.Info()
			if err != nil {
				return "", errors.New("could not read the Recycle Bin")
			}
			all = append(all, binEntry{folder: folder, name: name, size: info.Size(), mod: info.ModTime().UnixNano()})
		}
	}
	sort.Slice(all, func(i, j int) bool {
		if all[i].folder != all[j].folder {
			return all[i].folder < all[j].folder
		}
		return all[i].name < all[j].name
	})
	h := sha256.New()
	for _, e := range all {
		fmt.Fprintf(h, "%d:%s\n%d:%s\n%d %d\n", len(e.folder), e.folder, len(e.name), e.name, e.size, e.mod)
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// pcCheckBinSnapshot reads the bin again right before it is emptied and stops
// when it changed or cannot be read.
func pcCheckBinSnapshot(want string, read func() (string, error)) error {
	if want == "" {
		return nil
	}
	now, err := read()
	if err != nil || now != want {
		return errPCBinChanged
	}
	return nil
}

// pcValidFileName says whether a plain file name is safe to join under a known
// folder on Windows. It is never a path.
func pcValidFileName(name string) bool {
	if name == "" || !utf8.ValidString(name) || utf8.RuneCountInString(name) > pcMaxNameLen {
		return false
	}
	if name == "." || name == ".." || strings.Contains(name, "..") {
		return false
	}
	if strings.HasSuffix(name, ".") || strings.HasSuffix(name, " ") {
		return false
	}
	for _, r := range name {
		if r < 0x20 || r == 0x7f || unicode.IsControl(r) {
			return false
		}
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|':
			return false
		}
	}
	upper := strings.ToUpper(name)
	base := upper
	if i := strings.IndexByte(base, '.'); i >= 0 {
		base = base[:i]
	}
	base = strings.TrimRight(base, " ")
	switch base {
	case "CON", "PRN", "AUX", "NUL", "CLOCK$", "CONIN$", "CONOUT$":
		return false
	}
	if strings.HasPrefix(base, "COM") || strings.HasPrefix(base, "LPT") {
		rest := base[3:]
		if len(rest) == 1 && rest[0] >= '1' && rest[0] <= '9' {
			return false
		}
		if rest == "¹" || rest == "²" || rest == "³" {
			return false
		}
	}
	return true
}

// pcNameForbidden is a name that must never be touched or offered.
func pcNameForbidden(name string) bool {
	return pcVendor(name) || strings.EqualFold(name, "desktop.ini")
}

// pcStem is the name without its last extension.
func pcStem(name string) string {
	return strings.TrimSuffix(name, filepath.Ext(name))
}

// pcWords splits a name into its runs of letters and digits, in lower case.
func pcWords(name string) []string {
	var out []string
	var word []rune
	flush := func() {
		if len(word) > 0 {
			out = append(out, string(word))
			word = word[:0]
		}
	}
	for _, r := range strings.ToLower(name) {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			word = append(word, r)
		} else {
			flush()
		}
	}
	flush()
	return out
}

// pcNorm3 is rung 3: letters and digits only, without the words file, folder
// and the, so "Chrome setup file" and "ChromeSetup" become the same.
func pcNorm3(name string) string {
	var b strings.Builder
	for _, w := range pcWords(name) {
		if w == "file" || w == "folder" || w == "the" {
			continue
		}
		b.WriteString(w)
	}
	return b.String()
}

// pcSearchWords are the words rung 4 looks for.
func pcSearchWords(name string) []string {
	all := pcWords(name)
	if len(all) == 0 {
		return nil
	}
	keep := make([]string, 0, len(all))
	for _, w := range all {
		if w != "file" && w != "folder" && w != "the" {
			keep = append(keep, w)
		}
	}
	if len(keep) == 0 {
		return all
	}
	return keep
}

// pcMatchRank returns which rung matches a file name, 1 being the first and 0
// no match at all.
func pcMatchRank(asked, name string) int {
	if strings.EqualFold(name, asked) {
		return 1
	}
	if strings.EqualFold(pcStem(name), asked) {
		return 2
	}
	if a, b := pcNorm3(asked), pcNorm3(pcStem(name)); a != "" && a == b {
		return 3
	}
	words := pcSearchWords(asked)
	if len(words) > 0 {
		lower := strings.ToLower(name)
		all := true
		for _, w := range words {
			if !strings.Contains(lower, w) {
				all = false
				break
			}
		}
		if all {
			return 4
		}
	}
	return 0
}

// pcRenameName is the new name: a name without an extension keeps the old one.
func pcRenameName(old, to string) string {
	if pcRealExt(to) != "" {
		return to
	}
	return to + pcRealExt(old)
}

// pcRealExt is the extension, or nothing where the dot belongs to the name
// itself, as in "Report 2.0" or "Mr. Smith".
func pcRealExt(name string) string {
	ext := filepath.Ext(name)
	if len(ext) < 2 || len(ext) > 9 {
		return ""
	}
	letter := false
	for _, r := range ext[1:] {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z':
			letter = true
		case r < '0' || r > '9':
			return ""
		}
	}
	if !letter {
		return ""
	}
	return ext
}

// pcResolveDir turns a folder into a clean, absolute path with any links
// resolved, so the final check is against the real folder.
func pcResolveDir(dir string) (string, error) {
	abs, err := filepath.Abs(dir)
	if err != nil {
		return "", err
	}
	resolved, err := filepath.EvalSymlinks(abs)
	if err != nil {
		return "", err
	}
	return filepath.Clean(resolved), nil
}

// pcChildPath joins one checked name directly under a resolved folder.
func pcChildPath(dir, name string) (string, bool) {
	if !pcValidFileName(name) {
		return "", false
	}
	path := filepath.Join(dir, name)
	if filepath.Dir(path) != dir || filepath.Base(path) != name {
		return "", false
	}
	if filepath.VolumeName(path) != filepath.VolumeName(dir) {
		return "", false
	}
	return path, true
}

// pcReparseTagAllowed says whether a reparse tag is a cloud file tag: OneDrive
// files that are only online or synced must count as plain files. Every other
// reparse tag stays a link.
func pcReparseTagAllowed(tag uint32) bool {
	return tag&0xFFFF0FFF == 0x9000001A
}

// pcPathTooLong says whether the plain Win32 calls refuse a full path. They
// count UTF-16 units, the ending zero included, up to MAX_PATH.
func pcPathTooLong(path string) bool {
	return len(utf16.Encode([]rune(path)))+1 > pcMaxPathUnit
}

func pcPathTooLongSay(name, done string) string {
	return "The path of " + name + " is too long for Windows, so it was not " + done + "."
}

// pcDirHas is whether the folder lists this exact name. Reading the folder
// sees the real letter case, also on Windows and other case-insensitive disks.
func pcDirHas(dir, name string) (bool, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false, err
	}
	for _, e := range entries {
		if e.Name() == name {
			return true, nil
		}
	}
	return false, nil
}

// pcDirHasFold is whether the folder has this name in any letter case.
func pcDirHasFold(dir, name string) (bool, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false, err
	}
	for _, e := range entries {
		if strings.EqualFold(e.Name(), name) {
			return true, nil
		}
	}
	return false, nil
}

// pcDirHasFoldOther is pcDirHasFold, leaving out one name (the file itself
// when only its letter case changes).
func pcDirHasFoldOther(dir, name, other string) (bool, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false, err
	}
	for _, e := range entries {
		if e.Name() != other && strings.EqualFold(e.Name(), name) {
			return true, nil
		}
	}
	return false, nil
}

// pcFld is a folder the person named: a known folder and the folders inside
// it, each checked on the way.
type pcFld struct {
	Root  string // known folder name, kept for logs
	Label string // known folder and the names inside it, as shown
	Dir   string // absolute path, with no link in any part inside the known folder
}

type pcFolderError struct {
	code int
	say  string
}

// pcFolderSplit cuts a folder argument at \ and / and trims outer spaces.
func pcFolderSplit(arg string) ([]string, bool) {
	var parts []string
	start := 0
	for i := 0; i <= len(arg); i++ {
		if i < len(arg) && arg[i] != '\\' && arg[i] != '/' {
			continue
		}
		part := strings.TrimSpace(arg[start:i])
		if part == "" {
			return nil, false
		}
		parts = append(parts, part)
		start = i + 1
	}
	return parts, true
}

func pcJoinWords(words []string) string {
	if len(words) == 0 {
		return ""
	}
	if len(words) == 1 {
		return words[0]
	}
	return strings.Join(words[:len(words)-1], ", ") + " and " + words[len(words)-1]
}

// pcPickEntry finds the one entry matching part by name, ignoring case and
// outer spaces. ambiguous is true when more than one entry fits.
func pcPickEntry(entries []os.DirEntry, part string) (e os.DirEntry, found, ambiguous bool) {
	var exact, fold []os.DirEntry
	for _, cand := range entries {
		n := cand.Name()
		if n == part {
			exact = append(exact, cand)
		}
		if strings.EqualFold(strings.TrimSpace(n), part) {
			fold = append(fold, cand)
		}
	}
	if len(exact) == 1 {
		return exact[0], true, false
	}
	if len(fold) == 1 {
		return fold[0], true, false
	}
	if len(fold) > 1 {
		return nil, false, true
	}
	return nil, false, false
}

// pcFolderChild checks one entry that is about to be entered as a folder.
// Every check that guards a file guards each folder part too.
func pcFolderChild(dir string, e os.DirEntry) (path string, isDir bool, ferr *pcFolderError) {
	name := e.Name()
	if !pcValidFileName(name) {
		return "", false, &pcFolderError{http.StatusBadRequest, "That folder name is not allowed."}
	}
	if pcNameForbidden(name) {
		return "", false, &pcFolderError{http.StatusForbidden, "That folder cannot be used."}
	}
	path, ok := pcChildPath(dir, name)
	if !ok {
		return "", false, &pcFolderError{http.StatusBadRequest, "That folder name is not allowed."}
	}
	info, err := e.Info()
	if err != nil {
		return "", false, &pcFolderError{http.StatusInternalServerError, "Windows could not find that folder."}
	}
	if pcIsReparse(path, info) {
		return "", false, &pcFolderError{http.StatusForbidden, "That folder is a link, so it cannot be used."}
	}
	if !info.IsDir() {
		return "", false, nil
	}
	if pcHidden(info) {
		return "", false, &pcFolderError{http.StatusForbidden, "That folder cannot be used."}
	}
	return path, true, nil
}

// pcFindBareFolder looks for a folder that is no known folder as a direct
// sub-folder of the known folders.
func (p *PC) pcFindBareFolder(part string) ([]pcFld, *pcFolderError) {
	if !pcValidFileName(part) {
		return nil, &pcFolderError{http.StatusBadRequest, "That folder name is not allowed."}
	}
	if pcNameForbidden(part) {
		return nil, &pcFolderError{http.StatusForbidden, "That folder cannot be used."}
	}
	if p.Folder == nil {
		return nil, &pcFolderError{http.StatusInternalServerError, "Windows could not find that folder."}
	}
	var hits []pcFld
	for _, root := range pcFolders {
		path, err := p.Folder(root)
		if err != nil {
			continue
		}
		dir, err := pcResolveDir(path)
		if err != nil {
			continue
		}
		entries, err := os.ReadDir(dir)
		if err != nil {
			continue
		}
		e, found, ambiguous := pcPickEntry(entries, part)
		if ambiguous {
			return nil, &pcFolderError{http.StatusConflict,
				fmt.Sprintf("There is more than one folder called %q in %s. Say which one.", part, root)}
		}
		if !found {
			continue
		}
		child, isDir, ferr := pcFolderChild(dir, e)
		if ferr != nil {
			return nil, ferr
		}
		if !isDir {
			continue
		}
		hits = append(hits, pcFld{Root: root, Label: root + `\` + e.Name(), Dir: child})
	}
	return hits, nil
}

// resolveFolder turns "Downloads\From Mac" or "From Mac" into a checked
// folder path. Each part is checked; no link is followed.
func (p *PC) resolveFolder(folderArg string) (pcFld, *pcFolderError) {
	parts, ok := pcFolderSplit(folderArg)
	if !ok {
		return pcFld{}, &pcFolderError{http.StatusBadRequest, "That folder name is not allowed."}
	}
	if len(parts) > pcMaxFolderParts {
		return pcFld{}, &pcFolderError{http.StatusBadRequest, "That folder is too deep."}
	}
	var cur pcFld
	if known, _ := pcFolderName(parts[0]); known != "" {
		if p.Folder == nil {
			return pcFld{}, &pcFolderError{http.StatusInternalServerError, "Windows could not find that folder."}
		}
		path, err := p.Folder(known)
		if err != nil {
			return pcFld{}, &pcFolderError{http.StatusInternalServerError, "Windows could not find that folder."}
		}
		dir, err := pcResolveDir(path)
		if err != nil {
			return pcFld{}, &pcFolderError{http.StatusInternalServerError, "Windows could not find that folder."}
		}
		cur = pcFld{Root: known, Label: known, Dir: dir}
	} else {
		hits, ferr := p.pcFindBareFolder(parts[0])
		if ferr != nil {
			return pcFld{}, ferr
		}
		switch len(hits) {
		case 0:
			return pcFld{}, &pcFolderError{http.StatusNotFound, pcMiss("folder", nil)}
		case 1:
			cur = hits[0]
		default:
			roots := make([]string, 0, len(hits))
			for _, h := range hits {
				if len(roots) == 0 || roots[len(roots)-1] != h.Root {
					roots = append(roots, h.Root)
				}
			}
			return pcFld{}, &pcFolderError{http.StatusConflict,
				fmt.Sprintf("There is more than one folder called %q: in %s. Say which one.", parts[0], pcJoinWords(roots))}
		}
	}
	for _, part := range parts[1:] {
		if !pcValidFileName(part) {
			return pcFld{}, &pcFolderError{http.StatusBadRequest, "That folder name is not allowed."}
		}
		if pcNameForbidden(part) {
			return pcFld{}, &pcFolderError{http.StatusForbidden, "That folder cannot be used."}
		}
		entries, err := os.ReadDir(cur.Dir)
		if err != nil {
			return pcFld{}, &pcFolderError{http.StatusInternalServerError, "Windows could not find that folder."}
		}
		e, found, ambiguous := pcPickEntry(entries, part)
		if ambiguous {
			return pcFld{}, &pcFolderError{http.StatusConflict,
				fmt.Sprintf("There is more than one folder called %q in %s. Say which one.", part, cur.Label)}
		}
		if !found {
			return pcFld{}, &pcFolderError{http.StatusNotFound, pcMiss("folder", nil)}
		}
		child, isDir, ferr := pcFolderChild(cur.Dir, e)
		if ferr != nil {
			return pcFld{}, ferr
		}
		if !isDir {
			return pcFld{}, &pcFolderError{http.StatusNotFound, pcMiss("folder", nil)}
		}
		cur.Dir = child
		cur.Label = cur.Label + `\` + e.Name()
	}
	return cur, nil
}

func (p *PC) folderForFile(w http.ResponseWriter, folderArg string) (pcFld, bool) {
	fld, ferr := p.resolveFolder(folderArg)
	if ferr != nil {
		pcSay(w, ferr.code, ferr.say)
		return pcFld{}, false
	}
	return fld, true
}

func pcCheckFileName(w http.ResponseWriter, name string) bool {
	if name == "" {
		pcSay(w, http.StatusBadRequest, "Say which file you mean.")
		return false
	}
	if !pcValidFileName(name) {
		pcSay(w, http.StatusBadRequest, "That file name is not allowed.")
		return false
	}
	return true
}

// checkSource checks the named entry inside the resolved folder and returns
// its path. It refuses links and names that must not be touched.
func checkSource(w http.ResponseWriter, dir, name, done, id string) (string, bool) {
	if pcNameForbidden(name) {
		pcSay(w, http.StatusForbidden, "That file cannot be "+done+".")
		return "", false
	}
	path, ok := pcChildPath(dir, name)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That file name is not allowed.")
		return "", false
	}
	if pcPathTooLong(path) {
		pcSay(w, http.StatusBadRequest, pcPathTooLongSay(name, done))
		return "", false
	}
	info, err := os.Lstat(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			if id != "" {
				pcDoneError(w, http.StatusConflict, name+pcFileChanged)
			} else {
				pcSay(w, http.StatusNotFound, name+" is not there any more.")
			}
			return "", false
		}
		pcSay(w, http.StatusInternalServerError, "Windows could not check "+name+".")
		return "", false
	}
	// The name must be exactly as find_file gave it, also on disks that
	// ignore letter case.
	there, err := pcDirHas(dir, name)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check "+name+".")
		return "", false
	}
	if !there {
		if id != "" {
			pcDoneError(w, http.StatusConflict, name+pcFileChanged)
		} else {
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
		}
		return "", false
	}
	if pcIsReparse(path, info) {
		pcSay(w, http.StatusForbidden, name+" is a link, so it was not "+done+".")
		return "", false
	}
	if pcHidden(info) {
		pcSay(w, http.StatusForbidden, "That file cannot be "+done+".")
		return "", false
	}
	return path, true
}

type pcFileHit struct {
	folder string
	name   string
	dir    bool
	mod    time.Time
	path   string
}

func (p *PC) findFile(w http.ResponseWriter, name, folderArg string) {
	if !pcCheckFileName(w, name) {
		return
	}
	var targets []pcFld
	if folderArg != "" {
		fld, ferr := p.resolveFolder(folderArg)
		if ferr != nil {
			pcSay(w, ferr.code, ferr.say)
			return
		}
		targets = []pcFld{fld}
	} else {
		if p.Folder == nil {
			pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
			return
		}
		for _, folder := range pcFolders {
			path, err := p.Folder(folder)
			if err != nil {
				continue
			}
			dir, err := pcResolveDir(path)
			if err != nil {
				continue
			}
			targets = append(targets, pcFld{Root: folder, Label: folder, Dir: dir})
		}
	}
	var all []pcFileHit
	for _, t := range targets {
		entries, err := os.ReadDir(t.Dir)
		if err != nil {
			if folderArg != "" {
				pcSay(w, http.StatusInternalServerError, "I could not read that folder.")
				return
			}
			continue
		}
		for _, e := range entries {
			n := e.Name()
			if !pcValidFileName(n) {
				continue
			}
			info, err := e.Info()
			if err != nil {
				continue
			}
			if pcHidden(info) || pcNameForbidden(n) || pcIsReparse(filepath.Join(t.Dir, n), info) {
				continue
			}
			all = append(all, pcFileHit{folder: t.Label, name: n, dir: info.IsDir(), mod: info.ModTime(), path: filepath.Join(t.Dir, n)})
		}
	}

	best := 0
	var hits []pcFileHit
	for _, c := range all {
		r := pcMatchRank(name, c.name)
		if r == 0 {
			continue
		}
		if best == 0 || r < best {
			best = r
			hits = hits[:0]
		}
		if r == best {
			hits = append(hits, c)
		}
	}
	sort.SliceStable(hits, func(i, j int) bool {
		return hits[i].mod.After(hits[j].mod)
	})
	total := len(hits)
	if total > pcMaxFiles {
		total = pcMaxFiles
	}
	files := make([]pcFile, 0, total)
	for _, h := range hits[:total] {
		f := pcFile{Folder: h.folder, Name: h.name, Dir: h.dir}
		if id, err := pcFileID(h.path); err == nil {
			f.ID = id
		}
		files = append(files, f)
	}
	var say string
	switch {
	case len(files) == 0:
		if folderArg != "" {
			say = fmt.Sprintf("I could not find %q in %s.", name, targets[0].Label)
		} else {
			say = fmt.Sprintf("I could not find %q in your folders.", name)
		}
	case len(hits) > pcMaxFiles:
		say = fmt.Sprintf("Found %d files; the %d newest are shown.", len(hits), pcMaxFiles)
	case len(files) == 1:
		say = fmt.Sprintf("Found %s in %s.", files[0].Name, files[0].Folder)
	default:
		parts := make([]string, len(files))
		for i, f := range files {
			parts[i] = f.Name + " in " + f.Folder
		}
		say = fmt.Sprintf("Found %d files: %s.", len(files), strings.Join(parts, ", "))
	}
	if folderArg != "" {
		p.logAct("find_file", targets[0].Root)
	} else {
		p.logAct("find_file", "")
	}
	pcWrite(w, http.StatusOK, map[string]any{"say": say, "files": files})
}

func (p *PC) deleteFile(w http.ResponseWriter, name, folderArg, id string) {
	if !pcCheckFileName(w, name) {
		return
	}
	if pcNameForbidden(name) {
		pcSay(w, http.StatusForbidden, "That file cannot be deleted.")
		return
	}
	if folderArg == "" {
		pcSay(w, http.StatusBadRequest, "Say which folder the file is in.")
		return
	}
	fld, ok := p.folderForFile(w, folderArg)
	if !ok {
		return
	}
	path, ok := checkSource(w, fld.Dir, name, "deleted", id)
	if !ok {
		return
	}
	if pcPathTooLong(path) {
		pcSay(w, http.StatusBadRequest, pcPathTooLongSay(name, "deleted"))
		return
	}
	if p.Recycle == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not delete that file.")
		return
	}
	err := p.changeFile(20*time.Second, path, "", id, func() error { return p.Recycle(path) })
	if err != nil {
		switch {
		case errors.Is(err, errPCFileChanged):
			pcDoneError(w, http.StatusConflict, name+pcFileChanged)
		case errors.Is(err, errPCBusy):
			pcSay(w, http.StatusConflict, name+" is in use, so it was not deleted.")
		case errors.Is(err, errPCNotFound), errors.Is(err, os.ErrNotExist):
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
		case errors.Is(err, errPCGone):
			pcSay(w, http.StatusInternalServerError, "Windows deleted "+name+" for good instead of moving it to the Recycle Bin.")
		case errors.Is(err, errPCUncertain):
			pcSay(w, http.StatusInternalServerError, pcSayUncertain)
		case errors.Is(err, errPCTimeout):
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
		default:
			pcSay(w, http.StatusForbidden, "Windows cannot move "+name+" to the Recycle Bin, so it was not deleted.")
		}
		return
	}
	if _, err := os.Lstat(path); err == nil {
		pcSay(w, http.StatusInternalServerError, "Windows did not move "+name+" to the Recycle Bin, and it is still there.")
		return
	} else if !errors.Is(err, os.ErrNotExist) {
		pcSay(w, http.StatusInternalServerError, "Windows could not check whether "+name+" was moved.")
		return
	}
	p.logAct("delete_file", fld.Root)
	pcWrite(w, http.StatusOK, map[string]any{"say": name + " is in the Recycle Bin.", "done": true})
}

func (p *PC) renameFile(w http.ResponseWriter, name, folderArg, to, id string) {
	if !pcCheckFileName(w, name) {
		return
	}
	if to == "" {
		pcSay(w, http.StatusBadRequest, "Say what to call the file.")
		return
	}
	if !pcValidFileName(to) {
		pcSay(w, http.StatusBadRequest, "That new file name is not allowed.")
		return
	}
	if pcNameForbidden(name) {
		pcSay(w, http.StatusForbidden, "That file cannot be renamed.")
		return
	}
	target := pcRenameName(name, to)
	if !pcValidFileName(target) {
		pcSay(w, http.StatusBadRequest, "That new file name is not allowed.")
		return
	}
	if pcNameForbidden(target) {
		pcSay(w, http.StatusForbidden, "That new name cannot be used.")
		return
	}
	if folderArg == "" {
		pcSay(w, http.StatusBadRequest, "Say which folder the file is in.")
		return
	}
	fld, ok := p.folderForFile(w, folderArg)
	if !ok {
		return
	}
	path, ok := checkSource(w, fld.Dir, name, "renamed", id)
	if !ok {
		return
	}
	if target == name {
		pcSay(w, http.StatusConflict, name+" already has that name.")
		return
	}
	dst, ok := pcChildPath(fld.Dir, target)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That new file name is not allowed.")
		return
	}
	if pcPathTooLong(path) || pcPathTooLong(dst) {
		pcSay(w, http.StatusBadRequest, pcPathTooLongSay(name, "renamed"))
		return
	}
	taken, err := pcDirHasFoldOther(fld.Dir, target, name)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check the folder.")
		return
	}
	if taken {
		pcSay(w, http.StatusConflict, target+" is already there, so nothing was replaced.")
		return
	}
	if p.RenameFile == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not rename that file.")
		return
	}
	if err := p.changeFile(10*time.Second, path, dst, id, func() error { return p.RenameFile(path, dst) }); err != nil {
		switch {
		case errors.Is(err, errPCFileChanged):
			pcDoneError(w, http.StatusConflict, name+pcFileChanged)
		case errors.Is(err, errPCExists):
			pcSay(w, http.StatusConflict, target+" is already there, so nothing was replaced.")
		case errors.Is(err, errPCBusy):
			pcSay(w, http.StatusConflict, name+" is in use, so it was not renamed.")
		case errors.Is(err, errPCNotFound), errors.Is(err, os.ErrNotExist):
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
		case errors.Is(err, errPCUncertain):
			pcSay(w, http.StatusInternalServerError, pcSayUncertain)
		case errors.Is(err, errPCTimeout):
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
		default:
			pcSay(w, http.StatusInternalServerError, "Windows could not rename "+name+".")
		}
		return
	}
	oldThere, err := pcDirHas(fld.Dir, name)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check whether "+name+" was renamed.")
		return
	}
	newThere, err := pcDirHas(fld.Dir, target)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check whether "+name+" was renamed.")
		return
	}
	if oldThere || !newThere {
		pcSay(w, http.StatusInternalServerError, "Windows did not rename "+name+" to "+target+".")
		return
	}
	p.logAct("rename_file", fld.Root)
	pcWrite(w, http.StatusOK, map[string]any{"say": "Renamed " + name + " to " + target + ".", "done": true})
}

func (p *PC) moveFile(w http.ResponseWriter, name, folderArg, to, id string) {
	if !pcCheckFileName(w, name) {
		return
	}
	if pcNameForbidden(name) {
		pcSay(w, http.StatusForbidden, "That file cannot be moved.")
		return
	}
	if folderArg == "" {
		pcSay(w, http.StatusBadRequest, "Say which folder the file is in.")
		return
	}
	if to == "" {
		pcSay(w, http.StatusBadRequest, "Say which folder to move it to.")
		return
	}
	fld, ok := p.folderForFile(w, folderArg)
	if !ok {
		return
	}
	destFld, ferr := p.resolveFolder(to)
	if ferr != nil {
		if ferr.code == http.StatusNotFound {
			pcSay(w, http.StatusBadRequest, "That is not a folder I can move it to.")
		} else {
			pcSay(w, ferr.code, ferr.say)
		}
		return
	}
	destDir, destFolder := destFld.Dir, destFld.Label
	if destDir == fld.Dir {
		pcSay(w, http.StatusBadRequest, name+" is already in "+fld.Label+".")
		return
	}
	path, ok := checkSource(w, fld.Dir, name, "moved", id)
	if !ok {
		return
	}
	dst, ok := pcChildPath(destDir, name)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That file name is not allowed.")
		return
	}
	if pcPathTooLong(path) || pcPathTooLong(dst) {
		pcSay(w, http.StatusBadRequest, pcPathTooLongSay(name, "moved"))
		return
	}
	taken, err := pcDirHasFold(destDir, name)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "I could not read that folder.")
		return
	}
	if taken {
		pcSay(w, http.StatusConflict, name+" is already in "+destFolder+", so nothing was replaced.")
		return
	}
	if p.MoveFile == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not move that file.")
		return
	}
	if err := p.changeFile(30*time.Second, path, dst, id, func() error { return p.MoveFile(path, dst) }); err != nil {
		switch {
		case errors.Is(err, errPCFileChanged):
			pcDoneError(w, http.StatusConflict, name+pcFileChanged)
		case errors.Is(err, errPCExists):
			pcSay(w, http.StatusConflict, name+" is already in "+destFolder+", so nothing was replaced.")
		case errors.Is(err, errPCBusy):
			pcSay(w, http.StatusConflict, name+" is in use, so it was not moved.")
		case errors.Is(err, errPCNotFound), errors.Is(err, os.ErrNotExist):
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
		case errors.Is(err, errPCUncertain):
			pcSay(w, http.StatusInternalServerError, pcSayUncertain)
		case errors.Is(err, errPCTimeout):
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
		default:
			pcSay(w, http.StatusInternalServerError, "Windows could not move "+name+".")
		}
		return
	}
	oldThere, err := pcDirHas(fld.Dir, name)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check whether "+name+" was moved.")
		return
	}
	newThere, err := pcDirHas(destDir, name)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check whether "+name+" was moved.")
		return
	}
	if oldThere || !newThere {
		pcSay(w, http.StatusInternalServerError, "Windows did not move "+name+" to "+destFolder+".")
		return
	}
	p.logAct("move_file", fld.Root)
	pcWrite(w, http.StatusOK, map[string]any{"say": "Moved " + name + " to " + destFolder + ".", "done": true})
}

func (p *PC) sendLog(stage string, err error) {
	if p.Logf != nil {
		p.Logf("pc send_to_mac %s: %s", stage, safeErr(err))
	}
}

func (p *PC) sendSpace(dir string, size int64) bool {
	if p.Free == nil {
		return true
	}
	free, err := p.Free(dir)
	if err != nil {
		return true
	}
	if size < 0 {
		size = 0
	}
	need := uint64(size) + outboxHeadroom
	if need < uint64(size) {
		return false
	}
	return free >= need
}

func (p *PC) sendNoRoom(w http.ResponseWriter, name string) {
	pcSay(w, http.StatusInsufficientStorage, "There is not enough room on the PC for "+name+", so it was not sent to the Mac.")
}

// sendToMac copies one file from the owner's folders into Downloads\To Mac.
// The checks and answers are those of move_file; the original stays where it is.
func (p *PC) sendToMac(w http.ResponseWriter, ctx context.Context, name, folderArg, id string) {
	if !pcCheckFileName(w, name) {
		return
	}
	if pcNameForbidden(name) {
		pcSay(w, http.StatusForbidden, "That file cannot be sent to the Mac.")
		return
	}
	if folderArg == "" {
		pcSay(w, http.StatusBadRequest, "Say which folder the file is in.")
		return
	}
	fld, ok := p.folderForFile(w, folderArg)
	if !ok {
		return
	}
	path, ok := checkSource(w, fld.Dir, name, "sent to the Mac", id)
	if !ok {
		return
	}
	info, err := os.Lstat(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			if id != "" {
				pcDoneError(w, http.StatusConflict, name+pcFileChanged)
			} else {
				pcSay(w, http.StatusNotFound, name+" is not there any more.")
			}
			return
		}
		pcSay(w, http.StatusInternalServerError, "Windows could not check "+name+".")
		return
	}
	if info.IsDir() {
		pcSay(w, http.StatusBadRequest, name+" is a folder. Only files can be sent to the Mac.")
		return
	}
	if !info.Mode().IsRegular() || (!strings.EqualFold(name, outboxSentName) && !outboxNameAllowed(name, info)) {
		pcSay(w, http.StatusForbidden, "That file cannot be sent to the Mac.")
		return
	}
	if info.Size() > outboxSendLimit {
		pcSay(w, http.StatusRequestEntityTooLarge, name+" is bigger than 20 GB, so it was not sent to the Mac.")
		return
	}
	if p.Folder == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	downloads, err := p.Folder("Downloads")
	if err != nil || downloads == "" {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	outboxDir, err := outboxEnsureDir(filepath.Join(downloads, outboxFolderName))
	if err != nil {
		p.sendLog("folder", err)
		pcSay(w, http.StatusInternalServerError, "Windows could not find the folder for the Mac.")
		return
	}
	dst, ok := pcChildPath(outboxDir, name)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That file name is not allowed.")
		return
	}
	if pcPathTooLong(dst) {
		pcSay(w, http.StatusBadRequest, pcPathTooLongSay(name, "sent to the Mac"))
		return
	}
	if !p.sendSpace(outboxDir, info.Size()) {
		p.sendNoRoom(w, name)
		return
	}
	if id != "" {
		if err := pcCheckFileID(path, id); err != nil {
			pcDoneError(w, http.StatusConflict, name+pcFileChanged)
			return
		}
	}
	temp, err := os.CreateTemp(outboxDir, partPrefix+"*.part")
	if err != nil {
		p.sendLog("start", err)
		if diskFullError(err) {
			p.sendNoRoom(w, name)
		} else {
			pcSay(w, http.StatusInternalServerError, "Windows could not send "+name+" to the Mac.")
		}
		return
	}
	tempPath := temp.Name()
	defer func() {
		_ = temp.Close()
		_ = os.Remove(tempPath)
	}()
	src, err := outboxOpenRead(path)
	if err != nil {
		switch {
		case errors.Is(err, os.ErrNotExist):
			if id != "" {
				pcDoneError(w, http.StatusConflict, name+pcFileChanged)
			} else {
				pcSay(w, http.StatusNotFound, name+" is not there any more.")
			}
		case outboxBusyError(err):
			pcSay(w, http.StatusConflict, name+" is in use, so it was not sent to the Mac.")
		case diskFullError(err):
			p.sendNoRoom(w, name)
		default:
			p.sendLog("open", err)
			pcSay(w, http.StatusInternalServerError, "Windows could not send "+name+" to the Mac.")
		}
		return
	}
	// A big copy takes longer than the server's time limit for short answers.
	rc := http.NewResponseController(w)
	buf := make([]byte, 256<<10)
	var written int64
	for {
		if ctx.Err() != nil {
			_ = src.Close()
			return
		}
		_ = rc.SetWriteDeadline(time.Now().Add(fileStall))
		n, rerr := src.Read(buf)
		if n > 0 {
			if _, werr := temp.Write(buf[:n]); werr != nil {
				_ = src.Close()
				p.sendLog("write", werr)
				if diskFullError(werr) {
					p.sendNoRoom(w, name)
				} else {
					pcSay(w, http.StatusInternalServerError, "Windows could not send "+name+" to the Mac.")
				}
				return
			}
			written += int64(n)
			if written > outboxSendLimit {
				_ = src.Close()
				pcSay(w, http.StatusRequestEntityTooLarge, name+" is bigger than 20 GB, so it was not sent to the Mac.")
				return
			}
			if p.Free != nil && written%(4<<20) < int64(n) {
				if free, err := p.Free(outboxDir); err == nil && free < outboxHeadroom {
					_ = src.Close()
					p.sendNoRoom(w, name)
					return
				}
			}
		}
		if rerr != nil {
			if errors.Is(rerr, io.EOF) {
				break
			}
			_ = src.Close()
			p.sendLog("read", rerr)
			if diskFullError(rerr) {
				p.sendNoRoom(w, name)
			} else {
				pcSay(w, http.StatusInternalServerError, "Windows could not send "+name+" to the Mac.")
			}
			return
		}
	}
	_ = src.Close()
	if written != info.Size() {
		pcDoneError(w, http.StatusConflict, name+" changed while it was being sent, so it was not sent.")
		return
	}
	if id != "" {
		if err := pcCheckFileID(path, id); err != nil {
			pcDoneError(w, http.StatusConflict, name+pcFileChanged)
			return
		}
	}
	if err := temp.Close(); err != nil {
		p.sendLog("close", err)
		if diskFullError(err) {
			p.sendNoRoom(w, name)
		} else {
			pcSay(w, http.StatusInternalServerError, "Windows could not send "+name+" to the Mac.")
		}
		return
	}
	_ = os.Chtimes(tempPath, info.ModTime(), info.ModTime())
	if ctx.Err() != nil {
		return
	}
	saved, err := outboxLinkInto(tempPath, outboxDir, name, nil)
	if err != nil {
		p.sendLog("place", err)
		if diskFullError(err) {
			p.sendNoRoom(w, name)
		} else {
			pcSay(w, http.StatusInternalServerError, "Windows could not send "+name+" to the Mac.")
		}
		return
	}
	p.logAct("send_to_mac", fld.Root)
	pcWrite(w, http.StatusOK, map[string]any{"say": "Sent " + saved + " to the Mac.", "done": true})
}

func (p *PC) binInfo(w http.ResponseWriter, ctx context.Context) {
	if p.BinInfo == nil && p.BinCount == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not read the Recycle Bin.")
		return
	}
	count, bytes, haveBytes, err := p.binNow()
	if err != nil {
		if errors.Is(err, errPCTimeout) {
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
			return
		}
		pcSay(w, http.StatusInternalServerError, "Windows could not read the Recycle Bin.")
		return
	}
	if count < 0 {
		count = 0
	}
	if bytes < 0 {
		bytes = 0
	}
	say := "The Recycle Bin is empty."
	switch {
	case count == 1:
		say = "There is 1 item in the Recycle Bin."
	case count > 1:
		say = fmt.Sprintf("There are %d items in the Recycle Bin.", count)
	}
	out := map[string]any{"say": say, "count": count}
	if haveBytes {
		out["bytes"] = bytes
	}
	if snap, ok := p.binSnap(ctx); ok {
		out["snapshot"] = snap
	} else if count > 0 && (p.BinSnapshot != nil || p.binSnapCtx != nil) {
		// Older helpers omit the snapshot even when the read worked.
		out["done"] = false
		out["say"] = pcBinNotRead
	}
	p.logAct("bin_info", "")
	pcWrite(w, http.StatusOK, out)
}

func (p *PC) emptyBin(w http.ResponseWriter, ctx context.Context, items *int, bytes *int64, snapshot string) {
	if (p.BinInfo == nil && p.BinCount == nil) || (p.EmptyBin == nil && p.emptyBinCtx == nil) {
		pcSay(w, http.StatusInternalServerError, "Windows could not empty the Recycle Bin.")
		return
	}
	before, beforeBytes, haveBytes, err := p.binNow()
	if err != nil {
		if errors.Is(err, errPCTimeout) {
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
			return
		}
		pcSay(w, http.StatusInternalServerError, "Windows could not read the Recycle Bin.")
		return
	}
	if before < 0 {
		before = 0
	}
	if beforeBytes < 0 {
		beforeBytes = 0
	}
	if (items != nil && *items != before) || (bytes != nil && (!haveBytes || *bytes != beforeBytes)) {
		pcDoneError(w, http.StatusConflict, pcBinChanged)
		return
	}
	if before > 0 && snapshot == "" && (p.BinSnapshot != nil || p.binSnapCtx != nil) {
		pcDoneError(w, http.StatusConflict, pcBinNotRead)
		return
	}
	snap, _ := p.binSnap(ctx)
	if ctx.Err() != nil || (snapshot != "" && snap != snapshot) {
		pcDoneError(w, http.StatusConflict, pcBinChanged)
		return
	}
	var emptyErr error
	if before > 0 {
		if p.EmptyBin != nil {
			emptyErr = p.EmptyBin(snap)
		} else {
			emptyErr = p.emptyBinCtx(ctx, snap)
		}
		if emptyErr != nil {
			if errors.Is(emptyErr, errPCBinChanged) {
				pcDoneError(w, http.StatusConflict, pcBinChanged)
				return
			}
			if errors.Is(emptyErr, errPCUncertain) {
				pcSay(w, http.StatusInternalServerError, pcSayUncertain)
				return
			}
			if errors.Is(emptyErr, errPCTimeout) {
				pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
				return
			}
		}
	}
	after, _, _, err := p.binNow()
	if err != nil {
		if errors.Is(err, errPCTimeout) {
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
			return
		}
		pcSay(w, http.StatusInternalServerError, "Windows could not check the Recycle Bin.")
		return
	}
	if after != 0 {
		if emptyErr != nil {
			pcSay(w, http.StatusInternalServerError, "Windows could not empty the Recycle Bin.")
		} else {
			pcSay(w, http.StatusInternalServerError, "The Recycle Bin is not empty.")
		}
		return
	}
	p.logAct("empty_bin", "")
	pcWrite(w, http.StatusOK, map[string]any{"say": "The Recycle Bin is empty.", "done": true, "count": before})
}

func (p *PC) openBin(w http.ResponseWriter) {
	if p.Open == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open the Recycle Bin.")
		return
	}
	if err := p.Open("shell:RecycleBinFolder"); err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not open the Recycle Bin.")
		return
	}
	p.logAct("open_bin", "")
	pcSay(w, http.StatusOK, "Opened the Recycle Bin.")
}
