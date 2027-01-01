package main

import (
	"errors"
	"net"
	"net/netip"
	"os"
	"os/exec"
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

func way(verb string, a, gw netip.Addr, dev string) []string {
	args := []string{"/sbin/ip", "route", verb, a.String()}
	if gw.IsValid() {
		args = append(args, "via", gw.String())
	}
	return append(args, "dev", dev)
}

func stopIPv6(name string, back *undo) error {
	args := []string{"-6", "route", "add", "unreachable", "2000::/3", "metric", "1"}
	// Where there is no IPv6 there is nothing to stop.
	if command("/sbin/ip", args...) == nil {
		back.add(func() { args[2] = "del"; command("/sbin/ip", args...) })
	}
	return nil
}

func setDNS(string, dns, *undo) error { return errors.New("not here") }

// firewall is nftables here, with the same rules as on a Mac.
type firewall struct {
	back  *undo
	place string
}

const nft = "/usr/sbin/nft"

func (f *firewall) set(w wall) error {
	if f.place == "" {
		f.place = "tunnels" + strconv.Itoa(os.Getpid())
		f.back.command(nft, "delete", "table", "inet", f.place)
	}
	c := exec.Command(nft, "-f", "-")
	c.Stdin = strings.NewReader(w.nftRules(f.place))
	if out, err := c.CombinedOutput(); err != nil {
		return errors.New("nft: " + strings.TrimSpace(string(out)))
	}
	return nil
}

func (f *firewall) clear() error {
	if f.place == "" {
		return nil
	}
	return command(nft, "flush", "table", "inet", f.place)
}

func (w wall) nftRules(place string) string {
	set := func(all []netip.Prefix) string {
		var s []string
		for _, p := range all {
			s = append(s, p.String())
		}
		return "ip daddr { " + strings.Join(s, ", ") + " }"
	}
	rules := []string{`oifname "lo" accept`, `oifname "tunnels*" accept`}
	for _, v := range w.servers {
		rules = append(rules, "ip daddr "+v.at.Addr().String()+" "+v.proto()+" dport "+strconv.Itoa(int(v.at.Port()))+" accept")
	}
	if w.ask != 0 {
		rules = append(rules, "udp sport "+strconv.Itoa(w.ask)+" udp dport 53 accept")
	}
	if len(w.names) > 0 {
		rules = append(rules, set(w.names)+" meta l4proto { tcp, udp } th dport 53 accept")
	}
	if w.quiet {
		rules = append(rules, "meta l4proto { tcp, udp } th dport 53 drop")
	}
	rules = append(rules, "udp sport 68 udp dport 67 accept")
	if len(w.near) > 0 {
		rules = append(rules, set(w.near)+" accept")
	}
	if w.full {
		if w.wire {
			rules = append(rules, "ip daddr { 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 } accept", "ip6 daddr { fe80::/10, ff00::/8, fc00::/7 } accept")
		}
		rules = append(rules, "drop")
	} else {
		rules = append(rules, set(w.networks)+" drop")
	}
	t := "table inet " + place
	return t + "\ndelete " + t + "\n" + t + " {\nchain out {\ntype filter hook output priority 0;\n" + strings.Join(rules, "\n") + "\n}\n}\n"
}
