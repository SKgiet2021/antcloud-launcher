package main

import (
	"net"
	"testing"
)

func TestStreamIsNoticed(t *testing.T) {
	if streamRunning() {
		t.Skip("a stream port is already open on this PC")
	}
	for _, a := range []string{"127.0.0.1:47998", "[::1]:48000"} {
		pc, err := net.ListenPacket("udp", a)
		if err != nil {
			t.Fatal(err)
		}
		if !streamRunning() {
			t.Errorf("%s was not noticed", a)
		}
		pc.Close()
		if streamRunning() {
			t.Errorf("%s still reported after closing", a)
		}
	}
}
