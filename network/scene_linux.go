package main

import (
	"encoding/binary"
	"encoding/hex"
	"math/bits"
	"net/netip"
	"os"
	"strings"
)

// The block is for the Mac only: this is here so that all of it can be tried
// on Linux too.

func look() scene {
	s := scene{wires: wires(), routers: map[netip.Addr]string{}}
	number := func(t string) uint32 {
		b, err := hex.DecodeString(t)
		if err != nil || len(b) != 4 {
			return 0
		}
		return binary.LittleEndian.Uint32(b)
	}
	addr := func(n uint32) netip.Addr {
		var b [4]byte
		binary.BigEndian.PutUint32(b[:], n)
		return netip.AddrFrom4(b)
	}
	b, _ := os.ReadFile("/proc/net/route")
	for _, l := range strings.Split(string(b), "\n")[1:] {
		f := strings.Fields(l)
		if len(f) < 8 {
			continue
		}
		r := route{to: netip.PrefixFrom(addr(number(f[1])), bits.OnesCount32(number(f[7]))), dev: f[0]}
		if g := number(f[2]); g != 0 {
			r.gw = addr(g)
		}
		s.routes = append(s.routes, r)
	}
	b, _ = os.ReadFile("/proc/net/arp")
	for _, l := range strings.Split(string(b), "\n")[1:] {
		if f := strings.Fields(l); len(f) >= 4 && f[3] != "00:00:00:00:00:00" {
			if a, err := netip.ParseAddr(f[0]); err == nil {
				s.routers[a] = f[3]
			}
		}
	}
	return s
}

func watchRoutes(func()) {}
