//go:build windows

package main

import (
	"context"
	"encoding/binary"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"syscall"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const gpuCreateNoWindow = 0x08000000

func newGPU(logf func(string, ...any)) *GPU {
	return &GPU{Logf: logf, SMIPaths: gpuSMIPaths()}
}

func gpuSMIPaths() []string {
	root := os.Getenv("SystemRoot")
	if dir, err := windows.GetSystemDirectory(); err == nil && dir != "" {
		root = filepath.Dir(dir)
	}
	return gpuSMIPathsFrom(root, os.Getenv("ProgramFiles"))
}

// runCommand starts a program with no window of its own.
func runCommand(ctx context.Context, exe string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, exe, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: gpuCreateNoWindow}
	cmd.WaitDelay = 250 * time.Millisecond
	return cmd.Output()
}

// readRegistry reads the display adapters' names and memory. It needs no
// admin rights.
func readRegistry() ([]gpuRegEntry, error) {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, gpuRegClassKey, registry.QUERY_VALUE|registry.ENUMERATE_SUB_KEYS)
	if err != nil {
		return nil, err
	}
	names, err := k.ReadSubKeyNames(-1)
	k.Close()
	if err != nil {
		return nil, err
	}
	sort.Strings(names)
	entries := []gpuRegEntry{}
	for _, name := range names {
		if !gpuInstanceKey(name) {
			continue
		}
		sk, err := registry.OpenKey(registry.LOCAL_MACHINE, gpuRegClassKey+`\`+name, registry.QUERY_VALUE)
		if err != nil {
			continue
		}
		desc, _, err := sk.GetStringValue(gpuDriverDescValue)
		if err != nil {
			sk.Close()
			continue
		}
		entry := gpuRegEntry{DriverDesc: desc}
		if v, ok := gpuRegUint(sk, gpuHardwareQwSize); ok {
			entry.QwMemory = &v
		} else if v, ok := gpuRegUint(sk, gpuHardwareSize); ok {
			entry.MemorySize = &v
		}
		sk.Close()
		entries = append(entries, entry)
	}
	return entries, nil
}

// gpuRegUint reads a size; drivers save it as a number or as plain bytes.
func gpuRegUint(k registry.Key, name string) (uint64, bool) {
	if v, _, err := k.GetIntegerValue(name); err == nil {
		return v, v > 0
	}
	b, _, err := k.GetBinaryValue(name)
	if err != nil {
		return 0, false
	}
	switch len(b) {
	case 4:
		v := uint64(binary.LittleEndian.Uint32(b))
		return v, v > 0
	case 8:
		v := binary.LittleEndian.Uint64(b)
		return v, v > 0
	}
	return 0, false
}
