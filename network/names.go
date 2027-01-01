package main

import (
	"bytes"
	"crypto/rand"
	"encoding/binary"
	"net"
	"net/netip"
	"strings"
	"time"
)

// question asks for the IPv4 addresses of a name.
func question(id uint16, name string) []byte {
	b := binary.BigEndian.AppendUint16(nil, id)
	b = append(b, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0)
	for _, l := range strings.Split(strings.TrimSuffix(name, "."), ".") {
		if l == "" || len(l) > 63 {
			return nil
		}
		b = append(append(b, byte(len(l))), l...)
	}
	return append(b, 0, 0, 1, 0, 1)
}

// skipName is where a name in an answer ends; -1 for none.
func skipName(b []byte, at int) int {
	for at < len(b) {
		switch n := int(b[at]); {
		case n == 0:
			return at + 1
		case n >= 0xC0:
			return at + 2
		case n > 63:
			return -1
		default:
			at += n + 1
		}
	}
	return -1
}

// addresses are those in the answer to q, at most eight.
func addresses(b, q []byte) []string {
	if len(b) < len(q) || !bytes.Equal(b[:2], q[:2]) || b[2]&0x80 == 0 || b[3]&15 != 0 || !bytes.EqualFold(b[12:len(q)], q[12:]) {
		return nil
	}
	var out []string
	at := len(q)
	for range binary.BigEndian.Uint16(b[6:]) {
		if at = skipName(b, at); at < 0 || at+10 > len(b) {
			break
		}
		kind, size := binary.BigEndian.Uint32(b[at:]), int(binary.BigEndian.Uint16(b[at+8:]))
		at += 10
		if at+size > len(b) {
			break
		}
		// A, IN. Names in between are followed by the server.
		if kind == 1<<16|1 && size == 4 && len(out) < 8 {
			if a := netip.AddrFrom4([4]byte(b[at : at+4])); a.IsGlobalUnicast() {
				out = append(out, a.String())
			}
		}
		at += size
	}
	return out
}

// lookUp asks these servers from this port, all at once. The first one that
// knows counts.
func lookUp(c *net.UDPConn, name string, servers []netip.Addr, wait time.Duration) []string {
	var id [2]byte
	rand.Read(id[:])
	q := question(binary.BigEndian.Uint16(id[:]), name)
	if q == nil {
		return nil
	}
	b := make([]byte, 4096)
	for range 2 {
		for _, s := range servers {
			c.WriteToUDPAddrPort(q, netip.AddrPortFrom(s, 53))
		}
		c.SetReadDeadline(time.Now().Add(wait))
		for {
			n, from, err := c.ReadFromUDPAddrPort(b)
			if err != nil {
				break
			}
			for _, s := range servers {
				if from.Addr().Unmap() == s && from.Port() == 53 {
					if a := addresses(b[:n], q); len(a) > 0 {
						return a
					}
				}
			}
		}
	}
	return nil
}
