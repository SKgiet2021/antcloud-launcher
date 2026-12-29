package main

import (
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// File actions for /pc/do: find, delete to the Recycle Bin, rename, move, and
// the Recycle Bin itself. All checks and answers are plain Go; the Windows
// calls are fields on PC so the tests need no Windows.

var (
	errPCNoRecycle = errors.New("Windows cannot move it to the Recycle Bin")
	errPCGone      = errors.New("Windows deleted it for good")
	errPCBusy      = errors.New("the file is in use")
	errPCExists    = errors.New("the name is taken")
	errPCNotFound  = errors.New("the file is not there")
	errPCTimeout   = errors.New("Windows did not answer in time")
)

const (
	pcMaxFiles   = 10
	pcMaxNameLen = 255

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
}

// pcShellBusy holds one shell call at a time, so a call that hangs leaves at
// most one goroutine waiting on Windows. Others time out and carry on.
var pcShellBusy = make(chan struct{}, 1)

// pcShellWithin runs a Windows shell call with a time limit. A call that does
// not answer in time is left behind and the helper carries on.
func pcShellWithin(limit time.Duration, f func() error) error {
	timer := time.NewTimer(limit)
	defer timer.Stop()
	select {
	case pcShellBusy <- struct{}{}:
	case <-timer.C:
		return errPCTimeout
	}
	done := make(chan error, 1)
	go func() {
		defer func() { <-pcShellBusy }()
		var err error
		func() {
			defer func() {
				if r := recover(); r != nil {
					err = fmt.Errorf("shell call broke off: %v", r)
				}
			}()
			err = f()
		}()
		done <- err
	}()
	select {
	case err := <-done:
		return err
	case <-timer.C:
		select {
		case err := <-done:
			return err
		default:
		}
		return errPCTimeout
	}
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

func (p *PC) folderForFile(w http.ResponseWriter, folderArg string) (string, string, bool) {
	folder, cand := pcFolderName(folderArg)
	if folder == "" {
		pcSay(w, http.StatusNotFound, pcMiss("folder", cand))
		return "", "", false
	}
	if p.Folder == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return "", "", false
	}
	path, err := p.Folder(folder)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return "", "", false
	}
	dir, err := pcResolveDir(path)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return "", "", false
	}
	return folder, dir, true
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
func checkSource(w http.ResponseWriter, dir, name, done string) (string, bool) {
	if pcNameForbidden(name) {
		pcSay(w, http.StatusForbidden, "That file cannot be "+done+".")
		return "", false
	}
	path, ok := pcChildPath(dir, name)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That file name is not allowed.")
		return "", false
	}
	info, err := os.Lstat(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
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
		pcSay(w, http.StatusNotFound, name+" is not there any more.")
		return "", false
	}
	if pcIsReparse(info) {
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
}

func (p *PC) findFile(w http.ResponseWriter, name, folderArg string) {
	if !pcCheckFileName(w, name) {
		return
	}
	var folders []string
	if folderArg != "" {
		folder, cand := pcFolderName(folderArg)
		if folder == "" {
			pcSay(w, http.StatusNotFound, pcMiss("folder", cand))
			return
		}
		folders = []string{folder}
	} else {
		folders = pcFolders
	}
	if p.Folder == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	var all []pcFileHit
	for _, folder := range folders {
		path, err := p.Folder(folder)
		if err != nil {
			if folderArg != "" {
				pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
				return
			}
			continue
		}
		dir, err := pcResolveDir(path)
		if err != nil {
			if folderArg != "" {
				pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
				return
			}
			continue
		}
		entries, err := os.ReadDir(dir)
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
			if pcHidden(info) || pcNameForbidden(n) || pcIsReparse(info) {
				continue
			}
			all = append(all, pcFileHit{folder: folder, name: n, dir: info.IsDir(), mod: info.ModTime()})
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
		files = append(files, pcFile{Folder: h.folder, Name: h.name, Dir: h.dir})
	}
	var say string
	switch {
	case len(files) == 0:
		if folderArg != "" {
			say = fmt.Sprintf("I could not find %q in %s.", name, folders[0])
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
		p.logAct("find_file", folders[0])
	} else {
		p.logAct("find_file", "")
	}
	pcWrite(w, http.StatusOK, map[string]any{"say": say, "files": files})
}

func (p *PC) deleteFile(w http.ResponseWriter, name, folderArg string) {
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
	folder, dir, ok := p.folderForFile(w, folderArg)
	if !ok {
		return
	}
	path, ok := checkSource(w, dir, name, "deleted")
	if !ok {
		return
	}
	if p.Recycle == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not delete that file.")
		return
	}
	err := p.Recycle(path)
	if err != nil {
		switch {
		case errors.Is(err, errPCBusy):
			pcSay(w, http.StatusConflict, name+" is in use, so it was not deleted.")
		case errors.Is(err, errPCNotFound), errors.Is(err, os.ErrNotExist):
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
		case errors.Is(err, errPCGone):
			pcSay(w, http.StatusInternalServerError, "Windows deleted "+name+" for good instead of moving it to the Recycle Bin.")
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
	p.logAct("delete_file", folder)
	pcWrite(w, http.StatusOK, map[string]any{"say": name + " is in the Recycle Bin.", "done": true})
}

func (p *PC) renameFile(w http.ResponseWriter, name, folderArg, to string) {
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
	folder, dir, ok := p.folderForFile(w, folderArg)
	if !ok {
		return
	}
	path, ok := checkSource(w, dir, name, "renamed")
	if !ok {
		return
	}
	if target == name {
		pcSay(w, http.StatusConflict, name+" already has that name.")
		return
	}
	dst, ok := pcChildPath(dir, target)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That new file name is not allowed.")
		return
	}
	taken, err := pcDirHasFoldOther(dir, target, name)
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
	if err := p.RenameFile(path, dst); err != nil {
		switch {
		case errors.Is(err, errPCExists):
			pcSay(w, http.StatusConflict, target+" is already there, so nothing was replaced.")
		case errors.Is(err, errPCBusy):
			pcSay(w, http.StatusConflict, name+" is in use, so it was not renamed.")
		case errors.Is(err, errPCNotFound), errors.Is(err, os.ErrNotExist):
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
		case errors.Is(err, errPCTimeout):
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
		default:
			pcSay(w, http.StatusInternalServerError, "Windows could not rename "+name+".")
		}
		return
	}
	oldThere, err := pcDirHas(dir, name)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check whether "+name+" was renamed.")
		return
	}
	newThere, err := pcDirHas(dir, target)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not check whether "+name+" was renamed.")
		return
	}
	if oldThere || !newThere {
		pcSay(w, http.StatusInternalServerError, "Windows did not rename "+name+" to "+target+".")
		return
	}
	p.logAct("rename_file", folder)
	pcWrite(w, http.StatusOK, map[string]any{"say": "Renamed " + name + " to " + target + ".", "done": true})
}

func (p *PC) moveFile(w http.ResponseWriter, name, folderArg, to string) {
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
	destFolder, _ := pcFolderName(to)
	if destFolder == "" {
		pcSay(w, http.StatusBadRequest, "That is not a folder I can move it to.")
		return
	}
	folder, dir, ok := p.folderForFile(w, folderArg)
	if !ok {
		return
	}
	if destFolder == folder {
		pcSay(w, http.StatusBadRequest, name+" is already in "+folder+".")
		return
	}
	path, ok := checkSource(w, dir, name, "moved")
	if !ok {
		return
	}
	if p.Folder == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	destPath, err := p.Folder(destFolder)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	destDir, err := pcResolveDir(destPath)
	if err != nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not find that folder.")
		return
	}
	if destDir == dir {
		pcSay(w, http.StatusBadRequest, name+" is already in "+destFolder+".")
		return
	}
	dst, ok := pcChildPath(destDir, name)
	if !ok {
		pcSay(w, http.StatusBadRequest, "That file name is not allowed.")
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
	if err := p.MoveFile(path, dst); err != nil {
		switch {
		case errors.Is(err, errPCExists):
			pcSay(w, http.StatusConflict, name+" is already in "+destFolder+", so nothing was replaced.")
		case errors.Is(err, errPCBusy):
			pcSay(w, http.StatusConflict, name+" is in use, so it was not moved.")
		case errors.Is(err, errPCNotFound), errors.Is(err, os.ErrNotExist):
			pcSay(w, http.StatusNotFound, name+" is not there any more.")
		case errors.Is(err, errPCTimeout):
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
		default:
			pcSay(w, http.StatusInternalServerError, "Windows could not move "+name+".")
		}
		return
	}
	oldThere, err := pcDirHas(dir, name)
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
	p.logAct("move_file", folder)
	pcWrite(w, http.StatusOK, map[string]any{"say": "Moved " + name + " to " + destFolder + ".", "done": true})
}

func (p *PC) binInfo(w http.ResponseWriter) {
	if p.BinCount == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not read the Recycle Bin.")
		return
	}
	count, err := p.BinCount()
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
	say := "The Recycle Bin is empty."
	switch {
	case count == 1:
		say = "There is 1 item in the Recycle Bin."
	case count > 1:
		say = fmt.Sprintf("There are %d items in the Recycle Bin.", count)
	}
	p.logAct("bin_info", "")
	pcWrite(w, http.StatusOK, map[string]any{"say": say, "count": count})
}

func (p *PC) emptyBin(w http.ResponseWriter) {
	if p.BinCount == nil || p.EmptyBin == nil {
		pcSay(w, http.StatusInternalServerError, "Windows could not empty the Recycle Bin.")
		return
	}
	before, err := p.BinCount()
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
	var emptyErr error
	if before > 0 {
		emptyErr = p.EmptyBin()
		if emptyErr != nil && errors.Is(emptyErr, errPCTimeout) {
			pcSay(w, http.StatusInternalServerError, "Windows did not answer in time.")
			return
		}
	}
	after, err := p.BinCount()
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
