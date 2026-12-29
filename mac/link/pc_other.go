//go:build !windows

package main

import (
	"errors"
	"os"
	"os/exec"
	"strings"
)

var errPCWindows = errors.New("PC actions need Windows")

func askPC(string, bool) bool { return false }

func hideControlsWindow(*exec.Cmd) {}

func pcApps() ([]App, error) { return nil, errPCWindows }

func openPCApp(App) error { return errPCWindows }

func pcWindows() []Window { return nil }

func pcWindowsDetailed() []Window { return nil }

func showPCWindow(Window) error { return errPCWindows }

func placePCWindow(Window, string) (string, error) { return "", errPCWindows }

func pcFolder(string) (string, error) { return "", errPCWindows }

func pcOpen(string) error { return errPCWindows }

func pcVolume() (int, bool, error) { return 0, false, errPCWindows }

func pcSetVolume(int) error { return errPCWindows }

func pcMute(bool) error { return errPCWindows }

func pcDark(bool) error { return errPCWindows }

func pcControls() (ControlView, error) { return ControlView{}, errPCWindows }

func pcVersion() int { return 0 }

func pcIsReparse(info os.FileInfo) bool { return info.Mode()&os.ModeSymlink != 0 }

func pcHidden(info os.FileInfo) bool { return strings.HasPrefix(info.Name(), ".") }

func pcBinCount() (int, error) { return 0, errPCWindows }

func pcEmptyBin() error { return errPCWindows }

func pcRecycle(string) error { return errPCWindows }

func pcMoveFile(string, string) error { return errPCWindows }

func pcRenameFile(string, string) error { return errPCWindows }
