package main

import (
	"encoding/json"
	"net"
	"os"
	"sort"
	"strconv"
	"strings"
	"syscall"
)

const socketName = "TUNNELS_NETWORK_SOCKET"

// handOver runs in the copy of this program that openvpn starts. It passes
// openvpn's end of the network on to the first one, and then waits: openvpn
// takes its end for the network's. If the first one has gone, however it
// went, openvpn is ended too.
func handOver() int {
	fd, err := strconv.Atoi(os.Getenv("TUNTAP_SOCKET_FD"))
	if err != nil {
		return 1
	}
	c, err := net.Dial("unix", os.Getenv(socketName))
	if err != nil {
		return 1
	}
	u := c.(*net.UnixConn)
	mtu, _ := strconv.Atoi(os.Getenv("TUNTAP_MTU"))
	line, _ := json.Marshal(tunnel{IP: os.Getenv("ifconfig_local"), MTU: mtu, DNS: nameServers(os.Environ())})
	if _, _, err := u.WriteMsgUnix(line, syscall.UnixRights(fd), nil); err != nil {
		return 1
	}
	syscall.Close(fd)
	parent := os.Getppid()
	// Nothing is ever sent back, so this returns when the other end is gone.
	u.Read(make([]byte, 1))
	if os.Getppid() == parent && parent > 1 {
		syscall.Kill(parent, syscall.SIGTERM)
	}
	return 0
}

// nameServers are those the server gave, in its order, both the ways that
// openvpn tells them.
func nameServers(env []string) []string {
	type found struct{ key, value string }
	var all []found
	for _, e := range env {
		k, v, _ := strings.Cut(e, "=")
		if strings.HasPrefix(k, "foreign_option_") {
			if f := strings.Fields(v); len(f) == 3 && f[0] == "dhcp-option" && f[1] == "DNS" {
				all = append(all, found{k, f[2]})
			}
		} else if strings.HasPrefix(k, "dns_server_") && strings.Contains(k, "_address_") {
			all = append(all, found{k, v})
		}
	}
	sort.Slice(all, func(i, j int) bool { return all[i].key < all[j].key })
	var out []string
	seen := map[string]bool{}
	for _, f := range all {
		if !seen[f.value] && len(out) < 4 {
			seen[f.value] = true
			out = append(out, f.value)
		}
	}
	return out
}

// receive takes what handOver passes on.
func receive(u *net.UnixConn) (tunnel, error) {
	var t tunnel
	b, oob := make([]byte, 4096), make([]byte, syscall.CmsgSpace(4))
	n, on, _, _, err := u.ReadMsgUnix(b, oob)
	if err != nil {
		return t, err
	}
	msgs, err := syscall.ParseSocketControlMessage(oob[:on])
	if err != nil || len(msgs) != 1 {
		return t, os.ErrInvalid
	}
	fds, err := syscall.ParseUnixRights(&msgs[0])
	if err != nil || len(fds) != 1 {
		return t, os.ErrInvalid
	}
	syscall.CloseOnExec(fds[0])
	if err := json.Unmarshal(b[:n], &t); err != nil {
		syscall.Close(fds[0])
		return t, err
	}
	// So that closing it ends a read that waits.
	syscall.SetNonblock(fds[0], true)
	t.Fd = fds[0]
	return t, nil
}
