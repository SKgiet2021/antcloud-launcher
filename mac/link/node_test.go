package main

import (
	"context"
	"testing"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/tsnet"
)

type testNode struct {
	srv *tsnet.Server
	lc  *local.Client
}

func newNode(t *testing.T, url, name string) testNode {
	t.Helper()
	srv := &tsnet.Server{Dir: t.TempDir(), Hostname: name, ControlURL: url,
		Logf: func(string, ...any) {}, UserLogf: func(string, ...any) {}}
	t.Cleanup(func() { srv.Close() })
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if _, err := srv.Up(ctx); err != nil {
		t.Fatal(err)
	}
	lc, err := srv.LocalClient()
	if err != nil {
		t.Fatal(err)
	}
	return testNode{srv, lc}
}
