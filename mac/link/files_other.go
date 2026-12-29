//go:build !windows

package main

import (
	"errors"
	"syscall"
)

func diskFullError(err error) bool { return errors.Is(err, syscall.ENOSPC) }
