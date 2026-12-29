package main

import (
	"bytes"
	"errors"
	"image"
	"image/png"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

// windowsCall runs one of Windows' functions by its address. The next line makes
// Go keep what the arguments point to on the heap: on the stack it could move
// while Windows still writes to the old place.
//
//go:uintptrescapes
func windowsCall(fn uintptr, args ...uintptr) uintptr {
	r, _, _ := syscall.SyscallN(fn, args...)
	return r
}

func newLibrary(logf func(string, ...any)) *Library {
	return &Library{Find: findGames, Open: openWithWindows, Logf: logf}
}

func findGames() []Game {
	steam := ""
	if k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Valve\Steam`, registry.QUERY_VALUE); err == nil {
		steam, _, _ = k.GetStringValue("SteamPath")
		k.Close()
	}
	games := steamGames(filepath.FromSlash(steam))
	if dir, err := windows.KnownFolderPath(windows.FOLDERID_ProgramData, 0); err == nil {
		games = append(games, epicGames(dir)...)
	}
	var desktops []string
	for _, id := range []*windows.KNOWNFOLDERID{windows.FOLDERID_Desktop, windows.FOLDERID_PublicDesktop} {
		if dir, err := windows.KnownFolderPath(id, 0); err == nil {
			desktops = append(desktops, dir)
		}
	}
	return append(games, shortcuts(desktops, games)...)
}

// onShellThread runs f the way Windows' shell functions expect it.
func onShellThread(f func() error) error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := windows.CoInitializeEx(0, windows.COINIT_APARTMENTTHREADED|windows.COINIT_DISABLE_OLE1DDE); err == nil ||
		errors.Is(err, windows.Errno(1)) { // S_FALSE: this thread was ready already
		defer windows.CoUninitialize()
	}
	return f()
}

// openWithWindows does what a double-click does.
func openWithWindows(target string) error {
	return onShellThread(func() error {
		verb, _ := windows.UTF16PtrFromString("open")
		file, err := windows.UTF16PtrFromString(target)
		if err != nil {
			return err
		}
		return windows.ShellExecute(0, verb, file, nil, nil, windows.SW_SHOWNORMAL)
	})
}

var (
	shCreateItem = windows.NewLazySystemDLL("shell32.dll").NewProc("SHCreateItemFromParsingName")
	gdi32        = windows.NewLazySystemDLL("gdi32.dll")
	getObject    = gdi32.NewProc("GetObjectW")
	getDIBits    = gdi32.NewProc("GetDIBits")
	deleteObject = gdi32.NewProc("DeleteObject")
	user32       = windows.NewLazySystemDLL("user32.dll")
	getDC        = user32.NewProc("GetDC")
	releaseDC    = user32.NewProc("ReleaseDC")

	iidImageFactory = windows.GUID{Data1: 0xbcc18b79, Data2: 0xba16, Data3: 0x442f,
		Data4: [8]byte{0x80, 0xc4, 0x8a, 0x59, 0xc3, 0x0c, 0x46, 0x3b}}
)

type imageFactory struct {
	vtbl *struct{ queryInterface, addRef, release, getImage uintptr }
}

// fileIcon returns the icon Explorer shows for a file, as a PNG.
func fileIcon(path string) (data []byte, err error) {
	const size = 128
	const iconOnly, biggerIsFine = 0x4, 0x1
	err = onShellThread(func() error {
		name, err := windows.UTF16PtrFromString(path)
		if err != nil {
			return err
		}
		var factory *imageFactory
		if hr, _, _ := shCreateItem.Call(uintptr(unsafe.Pointer(name)), 0,
			uintptr(unsafe.Pointer(&iidImageFactory)), uintptr(unsafe.Pointer(&factory))); int32(hr) < 0 || factory == nil {
			return windows.Errno(hr)
		}
		defer windowsCall(factory.vtbl.release, uintptr(unsafe.Pointer(factory)))
		var bitmap uintptr
		if hr := windowsCall(factory.vtbl.getImage, uintptr(unsafe.Pointer(factory)),
			uintptr(size|size<<32), iconOnly|biggerIsFine, uintptr(unsafe.Pointer(&bitmap))); int32(hr) < 0 || bitmap == 0 {
			return windows.Errno(hr)
		}
		defer deleteObject.Call(bitmap)
		img, err := readBitmap(bitmap)
		if err != nil {
			return err
		}
		var b bytes.Buffer
		if err := png.Encode(&b, img); err != nil {
			return err
		}
		data = b.Bytes()
		return nil
	})
	return data, err
}

func readBitmap(bitmap uintptr) (image.Image, error) {
	var info struct {
		kind, width, height, widthBytes int32
		planes, bitsPixel               uint16
		bits                            uintptr
	}
	if n, _, _ := getObject.Call(bitmap, unsafe.Sizeof(info), uintptr(unsafe.Pointer(&info))); n == 0 ||
		info.width <= 0 || info.height <= 0 || info.width > 1024 || info.height > 1024 {
		return nil, errors.New("no usable icon")
	}
	header := struct {
		size                        uint32
		width, height               int32
		planes, bitCount            uint16
		compression, sizeImage      uint32
		xPerMeter, yPerMeter        int32
		colorsUsed, colorsImportant uint32
		padding                     [4]uint32
	}{size: 40, width: info.width, height: -info.height, planes: 1, bitCount: 32}
	img := image.NewRGBA(image.Rect(0, 0, int(info.width), int(info.height)))
	dc, _, _ := getDC.Call(0)
	defer releaseDC.Call(0, dc)
	if n, _, _ := getDIBits.Call(dc, bitmap, 0, uintptr(info.height), uintptr(unsafe.Pointer(&img.Pix[0])),
		uintptr(unsafe.Pointer(&header)), 0); n == 0 {
		return nil, errors.New("icon not readable")
	}
	opaque := true
	for i := 0; i < len(img.Pix); i += 4 {
		img.Pix[i], img.Pix[i+2] = img.Pix[i+2], img.Pix[i]
		opaque = opaque && img.Pix[i+3] == 0
	}
	if opaque { // an old icon without transparency
		for i := 3; i < len(img.Pix); i += 4 {
			img.Pix[i] = 255
		}
	}
	return img, nil
}
