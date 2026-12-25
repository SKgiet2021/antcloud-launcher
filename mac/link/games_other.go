//go:build !windows

package main

import "errors"

func fileIcon(string) ([]byte, error) { return nil, errors.New("icons need Windows") }
