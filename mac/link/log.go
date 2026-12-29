package main

import (
	"errors"
	"fmt"
	"io/fs"
	"net"
	"os"
	"regexp"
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

var logAddress = regexp.MustCompile(`(\d{1,3}\.){3}\d{1,3}|(?i:fd7a:[0-9a-f:]+)`)

// safeErr is what went wrong, without the file names, folders and private
// addresses that an error can carry.
func safeErr(err error) string {
	if err == nil {
		return "too short"
	}
	var path *fs.PathError
	var link *os.LinkError
	var call *net.OpError
	switch {
	case errors.As(err, &path):
		err = path.Err
	case errors.As(err, &link):
		err = link.Err
	case errors.As(err, &call) && call.Err != nil:
		err = call.Err
	}
	return logAddress.ReplaceAllString(err.Error(), "...")
}

func portOf(addr net.Addr) string {
	_, port, err := net.SplitHostPort(addr.String())
	if err != nil {
		return "?"
	}
	return port
}
