package main

import (
	"encoding/binary"
	"net/netip"
	"testing"
)

func TestTheRouterFromTheSystemsTable(t *testing.T) {
	line := func(has uint32, as ...[]byte) []byte {
		b := make([]byte, 92)
		for _, a := range as {
			b = append(b, a...)
			for len(b)%4 != 0 {
				b = append(b, 0)
			}
		}
		binary.LittleEndian.PutUint16(b, uint16(len(b)))
		binary.LittleEndian.PutUint32(b[12:], has)
		return b
	}
	ip := func(d byte) []byte { return []byte{16, 2, 0, 0, 192, 0, 2, d, 0, 0, 0, 0, 0, 0, 0, 0} }
	hw := func(name string, a ...byte) []byte {
		b := append([]byte{20, 18, 12, 0, 6, byte(len(name)), byte(len(a)), 0}, name...)
		b = append(b, a...)
		for len(b) < 20 {
			b = append(b, 0)
		}
		b[0] = byte(len(b))
		return b
	}
	var all []byte
	all = append(all, line(3, ip(1), hw("", 0x64, 0x62, 0x66, 0, 0x0a, 0xff))...)
	all = append(all, line(3, ip(2), hw("en0", 2, 0, 0, 0, 0, 7))...)
	all = append(all, line(3, ip(3), hw(""))...)                   // not found yet
	all = append(all, line(3, ip(4), hw("", 0, 0, 0, 0, 0, 0))...) // nor here
	all = append(all, line(1, ip(5))...)
	got := readNeighbours(append(all, 200, 0, 1)) // and one that is cut off
	want := map[string]string{"192.0.2.1": "64:62:66:0:a:ff", "192.0.2.2": "2:0:0:0:0:7"}
	if len(got) != len(want) {
		t.Fatal(got)
	}
	for a, h := range want {
		if got[netip.MustParseAddr(a)] != h {
			t.Error(a, got)
		}
	}
	// Anything at all must not stop it.
	for i := range all {
		readNeighbours(all[:i])
		b := append([]byte(nil), all...)
		b[i] = 255
		readNeighbours(b)
	}
	a, h := readService("<dictionary> {\n  ARPResolvedHardwareAddress : 64:62:66:00:0a:ff\n  ARPResolvedIPAddress : 192.0.2.1\n  Router : 192.0.2.1\n}\n")
	if a.String() != "192.0.2.1" || h != want["192.0.2.1"] {
		t.Error(a, h)
	}
}
