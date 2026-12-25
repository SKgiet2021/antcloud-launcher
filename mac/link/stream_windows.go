package main

import (
	"encoding/binary"
	"unsafe"

	"golang.org/x/sys/windows"
)

var getExtendedUDPTable = windows.NewLazySystemDLL("iphlpapi.dll").NewProc("GetExtendedUdpTable")

// Antcloud's host opens these only while someone is streaming.
var streamPorts = []uint16{47998, 47999, 48000}

// streamRunning only reads Windows' list of open ports. It opens nothing.
func streamRunning() bool {
	return udpPortOpen(windows.AF_INET, 12, 4) || udpPortOpen(windows.AF_INET6, 28, 20)
}

// udpPortOpen looks for a stream port in one table. rowSize and portAt describe
// MIB_UDPROW_OWNER_PID and MIB_UDP6ROW_OWNER_PID.
func udpPortOpen(family, rowSize, portAt int) bool {
	const ownerPID = 1
	size := uint32(64 << 10)
	for range 4 {
		buf := make([]byte, size)
		r, _, _ := getExtendedUDPTable.Call(uintptr(unsafe.Pointer(&buf[0])),
			uintptr(unsafe.Pointer(&size)), 0, uintptr(family), ownerPID, 0)
		if windows.Errno(r) == windows.ERROR_INSUFFICIENT_BUFFER {
			size += 4 << 10
			continue
		}
		if r != 0 {
			return false
		}
		count := int(binary.LittleEndian.Uint32(buf))
		for i := range count {
			at := 4 + i*rowSize + portAt
			if at+2 > len(buf) {
				return false
			}
			port := binary.BigEndian.Uint16(buf[at:])
			for _, p := range streamPorts {
				if p == port {
					return true
				}
			}
		}
		return false
	}
	return false
}
