package main

import (
	"encoding/binary"
	"fmt"
	"net/netip"
	"strconv"
	"strings"
)

// readNeighbours reads the hardware addresses on the wires from a Mac's own
// table, as sysctl gives it: an rt_msghdr each, then its addresses. netstat
// prints the same table, but macOS leaves these lines out for some programs.
func readNeighbours(b []byte) map[netip.Addr]string {
	const header, inet, link = 92, 2, 18
	all := map[netip.Addr]string{}
	for len(b) >= header {
		n := int(binary.LittleEndian.Uint16(b))
		if n < header || n > len(b) {
			break
		}
		has, as := binary.LittleEndian.Uint32(b[12:]), b[header:n]
		b = b[n:]
		// The first two are where it goes, and through what.
		if has&3 != 3 {
			continue
		}
		to, rest, ok := address(as)
		if !ok || len(to) < 8 || to[1] != inet {
			continue
		}
		hw, _, ok := address(rest)
		if !ok || len(hw) < 8 || hw[1] != link || hw[6] != 6 {
			continue
		}
		at := 8 + int(hw[5])
		if at+6 > len(hw) {
			continue
		}
		if s := hardware(hw[at : at+6]); s != "" {
			all[netip.AddrFrom4([4]byte(to[4:8]))] = s
		}
	}
	return all
}

// address is the first sockaddr of these, and what comes after it.
func address(b []byte) (one, rest []byte, ok bool) {
	if len(b) == 0 {
		return nil, nil, false
	}
	n := int(b[0])
	if n > len(b) {
		return nil, nil, false
	}
	return b[:n], b[min(len(b), max(4, (n+3)&^3)):], true
}

// hardware writes it as netstat does: without zeros in front.
func hardware(b []byte) string {
	any := byte(0)
	p := make([]string, len(b))
	for i, x := range b {
		any |= x
		p[i] = strconv.FormatUint(uint64(x), 16)
	}
	if any == 0 {
		return ""
	}
	return strings.Join(p, ":")
}

// readService reads what scutil shows of a network service: its router, and
// the hardware address that the system found for it.
func readService(out string) (netip.Addr, string) {
	var ip netip.Addr
	var hw string
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(l), " : ")
		switch {
		case !ok:
		case k == "ARPResolvedIPAddress":
			ip, _ = netip.ParseAddr(v)
		case k == "ARPResolvedHardwareAddress":
			b := make([]byte, 6)
			if n, _ := fmt.Sscanf(v, "%x:%x:%x:%x:%x:%x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]); n == 6 {
				hw = hardware(b)
			}
		}
	}
	return ip, hw
}
