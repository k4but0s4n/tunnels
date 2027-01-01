package main

import (
	"net"
	"net/netip"
	"strconv"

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
