package main

import (
	"fmt"
	"os"
	"sync"
	"time"
)

const maxLogSize = 1 << 20

func fileLogger(path string) func(string, ...any) {
	var mu sync.Mutex
	return func(format string, args ...any) {
		mu.Lock()
		defer mu.Unlock()
		if fi, err := os.Stat(path); err == nil && fi.Size() > maxLogSize {
			_ = os.Rename(path, path+".old")
		}
		f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			return
		}
		defer f.Close()
		fmt.Fprintf(f, "%s %s\r\n", time.Now().Format(time.RFC3339), fmt.Sprintf(format, args...))
	}
}
