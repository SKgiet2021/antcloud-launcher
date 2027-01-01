//go:build windows

package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestOutboxDoneKeepsTheCheckedFileUntilMoved(t *testing.T) {
	root := t.TempDir()
	outboxWriteOld(t, root, "report.txt", "old", time.Minute)
	id := outboxListNow(t, root).Files[0].ID
	o := testOutboxFor(root)
	o.LinkFile = func(src, dst string) error {
		if err := os.Rename(src, src+".old"); err == nil {
			t.Fatal("the checked file could be replaced during the move")
		}
		return os.ErrPermission
	}
	w := outboxRequest(o, true, "POST", "/outbox/done?id="+id+"&size=3")
	if w.Code != 500 {
		t.Fatalf("failed move: %d %s", w.Code, w.Body.String())
	}
	if err := os.Chmod(filepath.Join(root, "report.txt"), 0o444); err != nil {
		t.Fatal(err)
	}
	o.LinkFile = nil
	w = outboxRequest(o, true, "POST", "/outbox/done?id="+id+"&size=3")
	if w.Code != 200 {
		t.Fatalf("move: %d %s", w.Code, w.Body.String())
	}
	info, err := os.Stat(filepath.Join(root, outboxSentName, "report.txt"))
	if err != nil || info.Mode().Perm()&0o200 != 0 {
		t.Fatalf("lost read-only file or changed its permissions: %v %v", info, err)
	}
}
