package main

import (
	"net"
	"net/netip"
	"strconv"

	"golang.org/x/sys/unix"
)

func peer(u *net.UnixConn) int {
	uid := -1
	r, err := u.SyscallConn()
	if err != nil {
		return uid
	}
	r.Control(func(fd uintptr) {
		if x, err := unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED); err == nil {
			uid = int(x.Uid)
		}
	})
	return uid
}

func create() (int, string, error) {
	fd, err := unix.Socket(unix.AF_SYSTEM, unix.SOCK_DGRAM, 2)
	if err != nil {
		return 0, "", err
	}
	unix.CloseOnExec(fd)
	info := &unix.CtlInfo{}
	copy(info.Name[:], "com.apple.net.utun_control")
	if err := unix.IoctlCtlInfo(fd, info); err != nil {
		return 0, "", err
	}
	if err := unix.Connect(fd, &unix.SockaddrCtl{ID: info.Id}); err != nil {
		return 0, "", err
	}
	// SYSPROTO_CONTROL, UTUN_OPT_IFNAME
	name, err := unix.GetsockoptString(fd, 2, 2)
	return fd, name, err
}

func address(name string, me netip.Addr, mtu int) error {
	return command("/sbin/ifconfig", name, "inet", me.String(), me.String(), "netmask", "255.255.255.255", "mtu", strconv.Itoa(mtu), "up")
}

func route(name string, p netip.Prefix) error {
	return command("/sbin/route", "-n", "add", "-inet", "-net", p.String(), "-interface", name)
}
