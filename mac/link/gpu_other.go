//go:build !windows

package main

import (
	"context"
	"os"
	"os/exec"
	"time"
)

func newGPU(logf func(string, ...any)) *GPU {
	return &GPU{Logf: logf, SMIPaths: gpuSMIPaths()}
}

func gpuSMIPaths() []string {
	return gpuSMIPathsFrom(os.Getenv("SystemRoot"), os.Getenv("ProgramFiles"))
}

func runCommand(ctx context.Context, exe string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, exe, args...)
	cmd.WaitDelay = 250 * time.Millisecond
	return cmd.Output()
}

func readRegistry() ([]gpuRegEntry, error) {
	return nil, os.ErrNotExist
}
