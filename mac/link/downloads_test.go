package main

import (
	"encoding/json"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestSteamFlags(t *testing.T) {
	for _, c := range []struct {
		flags int
		want  bool
	}{
		{0, false},
		{1, false},
		{4, false},
		{256, true},
		{4 | 2097152, true},
		{4 | 1048576, true},
		{2, true},
		{6, true},
		{8, true},
		{32, true},
		{64, true},
		{128, true},
		{512, true},
		{1024, true},
		{1026, true},
	} {
		if got := steamFlagsDownloading(c.flags); got != c.want {
			t.Errorf("flags %d: %v, want %v", c.flags, got, c.want)
		}
	}
}

func libraryFolders(t *testing.T, steam string, folders ...string) {
	t.Helper()
	var b strings.Builder
	b.WriteString("\"libraryfolders\"\n{\n")
	for i, folder := range folders {
		p := strings.ReplaceAll(folder, `\`, `\\`)
		b.WriteString("\"" + string(rune('0'+i)) + "\"\n\t{\n\t\t\"path\"\t\t\"" + p + "\"\n\t}\n")
	}
	b.WriteString("}\n")
	write(t, filepath.Join(steam, "steamapps", "libraryfolders.vdf"), b.String())
}

func TestSteamDownloadingInEveryLibrary(t *testing.T) {
	steam, second := t.TempDir(), t.TempDir()
	write(t, filepath.Join(steam, "steamapps", "appmanifest_730.acf"), acf("730", "CS", "4", "0"))
	libraryFolders(t, steam, steam, second)
	write(t, filepath.Join(second, "steamapps", "appmanifest_570.acf"), acf("570", "Dota", "1026", "0"))
	if got := steamDownloadState(steam); got != dlDownloading {
		t.Fatalf("second library downloading: %s", got)
	}

	write(t, filepath.Join(second, "steamapps", "appmanifest_570.acf"), acf("570", "Dota", "4", "0"))
	if got := steamDownloadState(steam); got != dlNone {
		t.Fatalf("finished: %s", got)
	}

	// The downloading folder is enough, even without a manifest flag.
	dl := filepath.Join(second, "steamapps", "downloading")
	write(t, filepath.Join(dl, "570", "chunk"), "x")
	if got := steamDownloadState(steam); got != dlDownloading {
		t.Fatalf("downloading folder: %s", got)
	}
	if err := os.RemoveAll(dl); err != nil {
		t.Fatal(err)
	}
	if got := steamDownloadState(steam); got != dlNone {
		t.Fatalf("after removing the folder: %s", got)
	}
}

func TestSteamUnclearStateIsUnknown(t *testing.T) {
	if got := steamDownloadState(""); got != dlNone {
		t.Fatalf("Steam not installed: %s", got)
	}
	steam, missing := t.TempDir(), filepath.Join(t.TempDir(), "gone")
	write(t, filepath.Join(steam, "steamapps", "appmanifest_1.acf"), acf("1", "A", "4", "0"))
	libraryFolders(t, steam, steam, missing)
	if got := steamDownloadState(steam); got != dlUnknown {
		t.Fatalf("missing library folder: %s", got)
	}

	broken := t.TempDir()
	write(t, filepath.Join(broken, "steamapps", "appmanifest_1.acf"), acf("1", "A", "nope", "0"))
	if got := steamDownloadState(broken); got != dlUnknown {
		t.Fatalf("broken flags: %s", got)
	}

	empty := t.TempDir()
	if err := os.MkdirAll(filepath.Join(empty, "steamapps"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := steamDownloadState(empty); got != dlUnknown {
		t.Fatalf("no list of libraries: %s", got)
	}
	libraryFolders(t, empty, empty)
	if got := steamDownloadState(empty); got != dlNone {
		t.Fatalf("empty library: %s", got)
	}
	write(t, filepath.Join(empty, "steamapps", "appmanifest_1.acf"), acf("1", "A", "33554436", "0"))
	if got := steamDownloadState(empty); got != dlUnknown {
		t.Fatalf("a state nobody knows: %s", got)
	}
	write(t, filepath.Join(empty, "steamapps", "appmanifest_1.acf"), acf("1", "A", "4", "0"))
	left := filepath.Join(empty, "steamapps", "downloading", "1")
	if err := os.MkdirAll(left, 0o755); err != nil {
		t.Fatal(err)
	}
	if got := steamDownloadState(empty); got != dlNone {
		t.Fatalf("an empty folder left behind: %s", got)
	}
	write(t, filepath.Join(left, "part.bin"), "x")
	if got := steamDownloadState(empty); got != dlDownloading {
		t.Fatalf("a folder with files in it: %s", got)
	}
}

func epicManifests(t *testing.T, programData string) string {
	dir := filepath.Join(programData, "Epic", "EpicGamesLauncher", "Data", "Manifests")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	return dir
}

func TestEpicDownloadState(t *testing.T) {
	programData := t.TempDir()
	if got := epicDownloadState(programData); got != dlNone {
		t.Fatalf("absent: %s", got)
	}
	dir := epicManifests(t, programData)
	write(t, filepath.Join(dir, "a.item"), `{"DisplayName":"Fortnite","bIsIncompleteInstall":false}`)
	if got := epicDownloadState(programData); got != dlNone {
		t.Fatalf("complete: %s", got)
	}
	write(t, filepath.Join(dir, "b.item"), `{"DisplayName":"Half","bIsIncompleteInstall":true}`)
	if got := epicDownloadState(programData); got != dlDownloading {
		t.Fatalf("incomplete: %s", got)
	}
	write(t, filepath.Join(dir, "b.item"), `not json`)
	if got := epicDownloadState(programData); got != dlUnknown {
		t.Fatalf("broken manifest: %s", got)
	}
	for _, half := range []string{`{}`, `{"bIsIncompleteInstall":null}`} {
		write(t, filepath.Join(dir, "b.item"), half)
		if got := epicDownloadState(programData); got != dlUnknown {
			t.Fatalf("no finished flag in %s: %s", half, got)
		}
	}
}

func TestDownloadsEndpointUsesTheSameGate(t *testing.T) {
	d := &Downloads{
		Steam:     func() (string, error) { return "", nil },
		Epic:      func() (string, error) { return "", nil },
		LastInput: func() (time.Duration, error) { return 90 * time.Second, nil },
	}
	allowed := true
	h := d.Handler(func(net.Addr) bool { return allowed }, gamesPort)
	ask := func(host, header string) int {
		r := httptest.NewRequest("GET", "http://"+host+"/downloads", nil)
		if header != "" {
			r.Header.Set(gamesHeader, header)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code == 200 {
			var answer downloadAnswer
			if err := json.Unmarshal(w.Body.Bytes(), &answer); err != nil {
				t.Fatal(err)
			}
			if answer.Version != 1 || answer.Steam != dlNone || answer.Epic != dlNone ||
				answer.LastInputSeconds == nil || *answer.LastInputSeconds != 90 {
				t.Fatalf("answer %s", w.Body.String())
			}
		}
		return w.Code
	}
	const here = "127.0.0.1:47812"
	if got := ask(here, "1"); got != 200 {
		t.Fatal(got)
	}
	if got := ask(here, ""); got != 403 {
		t.Fatal(got)
	}
	if got := ask("evil.example:47812", "1"); got != 403 {
		t.Fatal(got)
	}
	allowed = false
	if got := ask(here, "1"); got != 403 {
		t.Fatal(got)
	}
}
