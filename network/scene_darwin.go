package main

import (
	"os/exec"
	"time"

	"golang.org/x/sys/unix"
)

func look() scene {
	s := scene{wires: wires()}
	c := exec.Command("/usr/sbin/netstat", "-rn", "-f", "inet")
	c.Env = []string{"LC_ALL=C"}
	out, _ := c.Output()
	s.routes, s.routers = readNetstat(string(out))
	return s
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
