package main

import (
	"errors"
	"net"
	"net/netip"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
)

// Linux has no way yet to install this program: it is here so that the whole
// path can be tried against a real server without a Mac.

func peer(u *net.UnixConn) int {
	uid := -1
	r, err := u.SyscallConn()
	if err != nil {
		return uid
	}
	r.Control(func(fd uintptr) {
		if x, err := unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED); err == nil {
			uid = int(x.Uid)
		}
	})
	return uid
}

func create() (int, string, error) {
	fd, err := unix.Open("/dev/net/tun", unix.O_RDWR|unix.O_CLOEXEC, 0)
	if err != nil {
		return 0, "", err
	}
	r, err := unix.NewIfreq("tunnels%d")
	if err != nil {
		return 0, "", err
	}
	r.SetUint16(unix.IFF_TUN | unix.IFF_NO_PI)
	if err := unix.IoctlIfreq(fd, unix.TUNSETIFF, r); err != nil {
		return 0, "", err
	}
	return fd, r.Name(), nil
}

func address(name string, me netip.Addr, mtu int) error {
	if err := command("/sbin/ip", "addr", "add", me.String()+"/32", "dev", name); err != nil {
		return err
	}
	return command("/sbin/ip", "link", "set", name, "mtu", strconv.Itoa(mtu), "up")
}

func route(name string, p netip.Prefix) error {
	return command("/sbin/ip", "route", "add", p.String(), "dev", name)
}

func wayTo(a netip.Addr) (netip.Addr, string, error) {
	out, err := output("/sbin/ip", "route", "get", a.String())
	if err != nil {
		return netip.Addr{}, "", err
	}
	var gw netip.Addr
	dev := ""
	f := strings.Fields(out)
	for i := 0; i+1 < len(f); i++ {
		switch f[i] {
		case "via":
			gw, _ = netip.ParseAddr(f[i+1])
		case "dev":
			dev = f[i+1]
		}
	}
	return gw, dev, nil
}

func way(verb string, a, gw netip.Addr, dev string) error {
	args := []string{"route", verb, a.String()}
	if gw.IsValid() {
		args = append(args, "via", gw.String())
	}
	return command("/sbin/ip", append(args, "dev", dev)...)
}

func hold(a, gw netip.Addr, dev string) error { return way("add", a, gw, dev) }
func letGo(a, gw netip.Addr, dev string)      { way("del", a, gw, dev) }

func stopIPv6(name string, back *undo) error {
	args := []string{"-6", "route", "add", "unreachable", "2000::/3", "metric", "1"}
	// Where there is no IPv6 there is nothing to stop.
	if command("/sbin/ip", args...) == nil {
		back.add(func() { args[2] = "del"; command("/sbin/ip", args...) })
	}
	return nil
}

func setDNS(string, dns, *undo) error { return errors.New("not here") }
