package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"os"
	"strconv"
	"strings"
)

// block keeps traffic from leaving outside the tunnel: everything, or what
// belongs to some networks. A Wi-Fi can send routes that count before the
// tunnel's, and while the tunnel is away there are none, so the routes alone
// don't hold it. It is set by the first line of a connection, changed by each
// further one, and ends with the connection.
type block struct {
	// Everything, or only these.
	Full     bool     `json:"full,omitempty"`
	Networks []string `json:"networks,omitempty"`
	// What is near and may be reached directly: only private networks.
	Near []string `json:"near,omitempty"`
	// What is only on the same wire too, such as AirDrop and printers that
	// say where they are.
	Wire bool `json:"wire,omitempty"`
	// The VPN's own way out: "192.0.2.7:1194/udp"
	Servers []string `json:"servers,omitempty"`
	// Names may be asked from this port, to find the VPN server again.
	Ask int `json:"ask,omitempty"`
	// Here any program may ask for names, and nothing else.
	Names []string `json:"names,omitempty"`
	// No name may be asked around the tunnel, also not at what is near.
	Quiet bool `json:"quiet,omitempty"`
	// Nothing is blocked for now.
	Off bool `json:"off,omitempty"`
}

type blocked struct {
	OK    bool   `json:"ok,omitempty"`
	Error string `json:"error,omitempty"`
}

type server struct {
	at  netip.AddrPort
	tcp bool
}

func (s server) proto() string {
	if s.tcp {
		return "tcp"
	}
	return "udp"
}

// wall is a block whose every part was checked: what is in it goes to the
// firewall as it is.
type wall struct {
	full, wire, quiet     bool
	networks, near, names []netip.Prefix
	servers               []server
	ask                   int
}

func (b block) checked() (wall, error) {
	w := wall{full: b.Full, wire: b.Wire, quiet: b.Quiet, ask: b.Ask}
	if len(b.Networks)+len(b.Near)+len(b.Names) > 2*mostNetworks || len(b.Servers) > mostNetworks || b.Ask != 0 && (b.Ask < 1024 || b.Ask > 65535) {
		return w, errAsk
	}
	for _, l := range []struct {
		from []string
		to   *[]netip.Prefix
		ok   func(netip.Prefix) bool
	}{{b.Networks, &w.networks, unicast}, {b.Near, &w.near, private}, {b.Names, &w.names, private}} {
		for _, s := range l.from {
			p, err := netip.ParsePrefix(s)
			if err != nil || p != p.Masked() || !l.ok(p) {
				return w, errAsk
			}
			*l.to = append(*l.to, p)
		}
	}
	for _, s := range b.Servers {
		at, proto, _ := strings.Cut(s, "/")
		a, err := netip.ParseAddrPort(at)
		if err != nil || a.Port() == 0 || !unicast(netip.PrefixFrom(a.Addr(), 32)) || proto != "udp" && proto != "tcp" {
			return w, errAsk
		}
		w.servers = append(w.servers, server{a, proto == "tcp"})
	}
	if !w.full && len(w.networks) == 0 {
		return w, errAsk
	}
	return w, nil
}

// holdBlock serves such a connection until it ends.
func holdBlock(u *net.UnixConn, in *bufio.Reader, first block, back *undo) {
	f := &firewall{back: back}
	for b := first; ; {
		var a blocked
		w, err := b.checked()
		switch {
		case b.Off:
			err = f.clear()
		case err == nil:
			err = f.set(w)
		}
		if err != nil {
			a.Error = err.Error()
		} else {
			a.OK = true
		}
		line, _ := json.Marshal(a)
		if _, err := u.Write(append(line, '\n')); err != nil {
			return
		}
		more, err := in.ReadSlice('\n')
		if err != nil {
			return
		}
		var q ask
		if json.Unmarshal(more, &q) != nil || q.Block == nil {
			return
		}
		b = *q.Block
	}
}

// What macOS reads at its start has a place for rules such as these. Where an
// administrator took that out, none would count.
var errFirewall = errors.New("this computer's firewall rules have no place for more")

const pfPlace = `anchor "com.apple/*" all`

// pfRules are for the firewall of macOS. What may leave is marked, and all
// else ends here. What may leave goes on to the person's own rules, which
// still count. None of it keeps state: a connection that began in the tunnel
// would otherwise be let out beside it.
func (w wall) pfRules(mark string) string {
	var s strings.Builder
	list := func(name string, all []netip.Prefix) {
		if len(all) > 0 {
			s.WriteString("table <" + name + "> const {")
			for _, p := range all {
				s.WriteString(" " + p.String())
			}
			s.WriteString(" }\n")
		}
	}
	list("networks", w.networks)
	list("near", w.near)
	list("names", w.names)
	pass := func(rule string) { s.WriteString("pass out " + rule + " no state tag " + mark + "\n") }
	to := "all"
	if !w.full {
		to = "inet from any to <networks>"
	}
	// This computer itself, and tunnels: a Wi-Fi can't make one. The
	// tunnel's may not be there yet.
	pass("on lo0 " + to)
	for i := range 64 {
		pass("on utun" + strconv.Itoa(i) + " " + to)
	}
	for _, v := range w.servers {
		pass("inet proto " + v.proto() + " from any to " + v.at.Addr().String() + " port = " + strconv.Itoa(int(v.at.Port())))
	}
	if w.ask != 0 {
		pass("inet proto udp from any port = " + strconv.Itoa(w.ask) + " to any port = 53")
	}
	if len(w.names) > 0 {
		pass("inet proto { udp tcp } from any to <names> port = 53")
	}
	if w.quiet {
		s.WriteString("block drop out quick proto { udp tcp } from any to any port = 53 ! tagged " + mark + "\n")
	}
	// An address from the Wi-Fi's router.
	pass("inet proto udp from any port = 68 to any port = 67")
	if len(w.near) > 0 {
		pass("inet from any to <near>")
	}
	if w.wire && w.full {
		pass("inet from any to { 169.254.0.0/16 224.0.0.0/4 255.255.255.255 }")
		pass("inet6 from any to { fe80::/10 ff00::/8 fc00::/7 }")
	}
	s.WriteString("block drop out quick " + to + " ! tagged " + mark + "\n")
	return s.String()
}

// keep runs as a program of its own, beside the one that changes this
// computer. It takes the changes back if that one is ended in a way that
// leaves it no time to: otherwise a computer could stay without internet.
func keep() {
	in := bufio.NewReader(os.Stdin)
	var all [][]string
	for {
		line, err := in.ReadBytes('\n')
		if err != nil {
			for i := len(all) - 1; i >= 0; i-- {
				command(all[i][0], all[i][1:]...)
			}
			return
		}
		var c []string
		if json.Unmarshal(line, &c) != nil || len(c) == 0 {
			return // all was taken back
		}
		all = append(all, c)
	}
}
