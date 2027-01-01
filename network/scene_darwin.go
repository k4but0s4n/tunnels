package main

import (
	"maps"
	"net/netip"
	"os/exec"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

func look() scene {
	s := scene{wires: wires()}
	c := exec.Command("/usr/sbin/netstat", "-rn", "-f", "inet")
	c.Env = []string{"LC_ALL=C"}
	out, _ := c.Output()
	s.routes, s.routers = readNetstat(string(out))
	if b, err := syscall.RouteRIB(syscall.NET_RT_FLAGS, syscall.RTF_LLINFO); err == nil {
		maps.Copy(s.routers, readNeighbours(b))
	}
	for _, r := range s.routes {
		if r.to.Bits() == 0 && r.gw.IsValid() && !tunnelDevice(r.dev) && s.routers[r.gw] == "" {
			maps.Copy(s.routers, services())
			break
		}
	}
	return s
}

// services are the routers that the system itself keeps for its networks. It
// is asked when its table doesn't say.
func services() map[netip.Addr]string {
	ask := func(what string) string {
		c := exec.Command("/usr/sbin/scutil")
		c.Env = []string{"LC_ALL=C"}
		c.Stdin = strings.NewReader(what + "\nquit\n")
		out, _ := c.Output()
		return string(out)
	}
	all := map[netip.Addr]string{}
	for _, l := range strings.Split(ask("list State:/Network/Service/[^/]+/IPv4"), "\n") {
		if _, k, ok := strings.Cut(l, " = "); ok {
			if ip, hw := readService(ask("show " + k)); ip.IsValid() && hw != "" {
				all[ip] = hw
			}
		}
	}
	return all
}

// watchRoutes says when the system's list may have changed, at most three
// times a second.
func watchRoutes(changed func()) {
	fd, err := unix.Socket(unix.AF_ROUTE, unix.SOCK_RAW, unix.AF_UNSPEC)
	if err != nil {
		return
	}
	unix.CloseOnExec(fd)
	b := make([]byte, 4096)
	for {
		if _, err := unix.Read(fd, b); err != nil && err != unix.EINTR && err != unix.ENOBUFS {
			return
		}
		changed()
		time.Sleep(300 * time.Millisecond)
	}
}
