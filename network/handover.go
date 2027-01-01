package main

import (
	"encoding/json"
	"net"
	"net/netip"
	"os"
	"slices"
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
	line, _ := json.Marshal(tunnel{IP: os.Getenv("ifconfig_local"), MTU: mtu, DNS: nameServers(os.Environ()),
		Networks: networksThere(os.Environ()), Server: os.Getenv("trusted_ip")})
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

const pushedReply = "PUSH: Received control message: 'PUSH_REPLY"

// pushedDNS is a server of "dns server 0 address 10.0.0.1". openvpn 2.7 tells
// of it only its own script for that, which is off here, and its log.
type pushedDNS struct {
	order   int
	address string // empty when this one can't be asked in the plain way
}

func pushedNames(line string) []pushedDNS {
	var out []pushedDNS
	for _, o := range strings.Split(strings.TrimSuffix(line, "'"), ",") {
		f := strings.Fields(o)
		if len(f) < 5 || f[0] != "dns" || f[1] != "server" {
			continue
		}
		order, err := strconv.Atoi(f[2])
		if err != nil {
			continue
		}
		switch f[3] {
		case "address":
			for _, a := range f[4:] {
				if ip, err := netip.ParseAddr(strings.TrimSuffix(a, ":53")); err == nil {
					out = append(out, pushedDNS{order, ip.String()})
				}
			}
		case "transport":
			if f[4] != "plain" {
				out = append(out, pushedDNS{order, ""})
			}
		}
	}
	return out
}

// asked are their addresses, the first in order first.
func asked(all []pushedDNS) []string {
	odd := map[int]bool{}
	for _, d := range all {
		if d.address == "" {
			odd[d.order] = true
		}
	}
	all = append([]pushedDNS(nil), all...)
	sort.SliceStable(all, func(i, j int) bool { return all[i].order < all[j].order })
	var out []string
	for _, d := range all {
		if !odd[d.order] && len(out) < 4 && !slices.Contains(out, d.address) {
			out = append(out, d.address)
		}
	}
	return out
}

// receive takes what handOver passes on.
func receive(u *net.UnixConn) (tunnel, error) {
	var t tunnel
	b, oob := make([]byte, 8192), make([]byte, syscall.CmsgSpace(4))
	n, on, _, _, err := u.ReadMsgUnix(b, oob)
	if err != nil {
		return t, err
	}
	fd, err := passed(oob[:on])
	if err != nil {
		return t, err
	}
	if err := json.Unmarshal(b[:n], &t); err != nil {
		syscall.Close(fd)
		return t, err
	}
	t.Fd = fd
	return t, nil
}

// passed is the one open file that came with a message.
func passed(oob []byte) (int, error) {
	msgs, err := syscall.ParseSocketControlMessage(oob)
	if err != nil || len(msgs) != 1 {
		return 0, os.ErrInvalid
	}
	fds, err := syscall.ParseUnixRights(&msgs[0])
	if err != nil || len(fds) != 1 {
		return 0, os.ErrInvalid
	}
	syscall.CloseOnExec(fds[0])
	// So that closing it ends a read that waits.
	syscall.SetNonblock(fds[0], true)
	return fds[0], nil
}

// networksThere are the routes that the server gave, and the network of this
// computer's own address there.
func networksThere(env []string) []string {
	at := map[string]string{}
	for _, e := range env {
		k, v, _ := strings.Cut(e, "=")
		at[k] = v
	}
	var out []string
	add := func(a, mask string) {
		ip, m := net.ParseIP(a).To4(), net.ParseIP(mask).To4()
		if ip == nil || m == nil {
			return
		}
		ones, bits := net.IPMask(m).Size()
		if bits == 0 {
			return
		}
		out = append(out, (&net.IPNet{IP: ip.Mask(net.IPMask(m)), Mask: net.CIDRMask(ones, 32)}).String())
	}
	for i := 1; i <= 60; i++ {
		n := strconv.Itoa(i)
		if at["route_network_"+n] == "" {
			break
		}
		add(at["route_network_"+n], at["route_netmask_"+n])
	}
	// The last one is always the VPN's own, also when the server gave no mask:
	// otherwise one of its routes would be taken for it.
	if n := len(out); at["ifconfig_local"] != "" {
		if add(at["ifconfig_local"], at["ifconfig_netmask"]); len(out) == n {
			add(at["ifconfig_local"], "255.255.255.255")
		}
	}
	return out
}
