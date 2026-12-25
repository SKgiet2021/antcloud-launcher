package main

import (
	"bytes"
	"encoding/binary"
	"math"
)

type rgb struct{ r, g, b byte }

var (
	green = rgb{0x2d, 0xd4, 0xa7}
	amber = rgb{0xf5, 0xb0, 0x41}
	red   = rgb{0xe5, 0x5b, 0x5b}
	grey  = rgb{0x8a, 0x93, 0x99}
)

var iconCache = map[rgb][]byte{}

// dotIcon draws a coloured dot as a 32x32 Windows icon.
func dotIcon(c rgb) []byte {
	if b, ok := iconCache[c]; ok {
		return b
	}
	const n = 32
	const pixels, mask = n * n * 4, n * n / 8
	var b bytes.Buffer
	put := func(vs ...any) {
		for _, v := range vs {
			_ = binary.Write(&b, binary.LittleEndian, v)
		}
	}
	// Icon directory with one entry.
	put(uint16(0), uint16(1), uint16(1))
	put(byte(n), byte(n), byte(0), byte(0), uint16(1), uint16(32), uint32(40+pixels+mask), uint32(22))
	// Bitmap header; the height counts the colour and mask parts.
	put(uint32(40), int32(n), int32(2*n), uint16(1), uint16(32), uint32(0), uint32(pixels+mask))
	put(int32(0), int32(0), uint32(0), uint32(0))
	for y := range n {
		for x := range n {
			d := math.Hypot(float64(x)-15.5, float64(y)-15.5)
			alpha := math.Max(0, math.Min(1, 12.5-d))
			b.Write([]byte{c.b, c.g, c.r, byte(alpha * 255)})
		}
	}
	b.Write(make([]byte, mask))
	iconCache[c] = b.Bytes()
	return iconCache[c]
}
