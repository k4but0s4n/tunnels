// tunnels-device gives tunnels-network a network device on a Mac, for a
// network that the person wants to reach as a whole. Only an administrator
// may make one, so this small program runs as root: launchd starts it for
// each connection to its socket, which only the person who installed it may
// open. It makes one device with the routes that were asked for, hands it
// over and ends. The device and its routes are gone when Tunnels closes it.
//
// What asks is not trusted: only private addresses are taken, so that no
// program of the person's can lead other traffic away with it.
package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"
)

type ask struct {
	IP       string   `json:"ip"`
	MTU      int      `json:"mtu"`
	Networks []string `json:"networks"`
	// The VPN server's own address: the way to it must stay as it is.
	Server string `json:"server,omitempty"`
}

type left struct {
	Network string `json:"network"`
	// public, here, server or taken
	Why string `json:"why"`
}

type answer struct {
	Name     string   `json:"name,omitempty"`
	Networks []string `json:"networks,omitempty"`
	Left     []left   `json:"left,omitempty"`
	Error    string   `json:"error,omitempty"`
}

const mostNetworks = 64

var errAsk = errors.New("bad request")

func main() {
	os.Clearenv()
	if len(os.Args) != 2 {
		os.Exit(2)
	}
	uid, err := strconv.Atoi(os.Args[1])
	if err != nil {
		os.Exit(2)
	}
	c, err := net.FileConn(os.Stdin)
	if err != nil {
		os.Exit(2)
	}
	u, ok := c.(*net.UnixConn)
	if !ok || peer(u) != uid {
		os.Exit(1)
	}
	u.SetDeadline(time.Now().Add(10 * time.Second))
	a, fd, err := serve(u)
	if err != nil {
		a = answer{Error: err.Error()}
	}
	line, _ := json.Marshal(a)
	var rights []byte
	if err == nil {
		rights = syscall.UnixRights(fd)
	}
	if _, _, err := u.WriteMsgUnix(line, rights, nil); err != nil {
		os.Exit(1)
	}
}

func serve(in io.Reader) (answer, int, error) {
	line, err := bufio.NewReader(io.LimitReader(in, 16<<10)).ReadBytes('\n')
	if err != nil {
		return answer{}, 0, errAsk
	}
	var q ask
	if json.Unmarshal(line, &q) != nil {
		return answer{}, 0, errAsk
	}
	me, err := netip.ParseAddr(q.IP)
	if err != nil || !private(netip.PrefixFrom(me, 32)) || q.MTU < 576 || q.MTU > 9000 || len(q.Networks) > mostNetworks {
		return answer{}, 0, errAsk
	}
	srv, _ := netip.ParseAddr(q.Server)
	take, out := choose(q.Networks, srv, here())
	fd, name, err := create()
	if err != nil {
		return answer{}, 0, err
	}
	if err := address(name, me, q.MTU); err != nil {
		return answer{}, 0, err
	}
	a := answer{Name: name, Left: out}
	for _, p := range take {
		if route(name, p) == nil {
			a.Networks = append(a.Networks, p.String())
		} else {
			a.Left = append(a.Left, left{p.String(), "taken"})
		}
	}
	return a, fd, nil
}

var privates = []netip.Prefix{
	netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("172.16.0.0/12"),
	netip.MustParsePrefix("192.168.0.0/16"), netip.MustParsePrefix("100.64.0.0/10"),
}

func private(p netip.Prefix) bool {
	for _, q := range privates {
		if p.Addr().Is4() && p.Bits() >= q.Bits() && q.Contains(p.Addr()) {
			return true
		}
	}
	return false
}

// choose says which networks may lead to the device. One that this computer
// is on itself is left alone, or its printer and its router would be gone.
func choose(all []string, server netip.Addr, here []netip.Prefix) ([]netip.Prefix, []left) {
	var take []netip.Prefix
	var out []left
	seen := map[netip.Prefix]bool{}
next:
	for _, s := range all {
		p, err := netip.ParsePrefix(s)
		if err != nil || p != p.Masked() || seen[p] {
			continue
		}
		seen[p] = true
		if !private(p) {
			out = append(out, left{s, "public"})
			continue
		}
		for _, h := range here {
			if h.Bits() <= p.Bits() && h.Contains(p.Addr()) {
				out = append(out, left{s, "here"})
				continue next
			}
		}
		if server.IsValid() && p.Contains(server.Unmap()) {
			out = append(out, left{s, "server"})
			continue
		}
		take = append(take, p)
	}
	return take, out
}

// here are the networks that this computer is on.
func here() []netip.Prefix {
	var all []netip.Prefix
	ifs, _ := net.Interfaces()
	for _, i := range ifs {
		if i.Flags&net.FlagUp == 0 || i.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		as, _ := i.Addrs()
		for _, a := range as {
			if p, err := netip.ParsePrefix(a.String()); err == nil && p.Addr().Is4() {
				all = append(all, p.Masked())
			}
		}
	}
	return all
}

func command(path string, args ...string) error {
	c := exec.Command(path, args...)
	c.Env = []string{"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C"}
	out, err := c.CombinedOutput()
	if err != nil {
		return err
	}
	// A Mac's route says this and ends well.
	if strings.Contains(string(out), "File exists") || strings.Contains(string(out), "not in table") {
		return os.ErrExist
	}
	return nil
}
