package main

import (
	"net/netip"
	"strconv"
	"strings"
)

// readNetstat reads what `netstat -rn -f inet` prints on a Mac.
func readNetstat(out string) ([]route, map[netip.Addr]string) {
	var all []route
	routers := map[netip.Addr]string{}
	for _, l := range strings.Split(out, "\n") {
		f := strings.Fields(l)
		if len(f) < 4 {
			continue
		}
		to, ok := destination(f[0])
		if !ok {
			continue
		}
		// What is on the same wire: its hardware address.
		if to.Bits() == 32 && strings.Count(f[1], ":") == 5 {
			routers[to.Addr()] = f[1]
			continue
		}
		// One that the system made for a single address, from another.
		if strings.Contains(f[2], "W") {
			continue
		}
		r := route{to: to, dev: f[3]}
		if g, err := netip.ParseAddr(f[1]); err == nil {
			r.gw = g
		}
		all = append(all, r)
	}
	return all, routers
}

// destination: "default", "10.40.20/24", "128.0/1", "10", "192.0.2.7" or
// "192.0.2.7/32". Without a length, it has as many bits as it has numbers.
func destination(s string) (netip.Prefix, bool) {
	if s == "default" {
		return netip.PrefixFrom(netip.IPv4Unspecified(), 0), true
	}
	s, length, has := strings.Cut(s, "/")
	p := strings.Split(s, ".")
	if len(p) > 4 {
		return netip.Prefix{}, false
	}
	n := 8 * len(p)
	if has {
		var err error
		if n, err = strconv.Atoi(length); err != nil || n < 0 || n > 32 {
			return netip.Prefix{}, false
		}
	}
	for len(p) < 4 {
		p = append(p, "0")
	}
	a, err := netip.ParseAddr(strings.Join(p, "."))
	if err != nil {
		return netip.Prefix{}, false
	}
	return netip.PrefixFrom(a, n).Masked(), true
}
