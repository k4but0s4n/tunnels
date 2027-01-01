package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"net"
	"net/netip"
	"os"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// A program of its own beside the connection: `tunnels-network guard`. While
// the whole network is on, it has tunnels-device stop what would leave
// outside the tunnel, also while the connection is away and openvpn is
// started again. It looks at the networks that this computer is on, because
// what may be reached there depends on them, and says what a Wi-Fi tried.
//
// Each line it gets says all that is wanted. When its input closes, it ends,
// and with it the block.

type guarding struct {
	Socket string `json:"socket"`
	Full   bool   `json:"full,omitempty"`
	Near   bool   `json:"near,omitempty"`
	// What goes through a split tunnel; with a full one, what is known to be
	// there. Near networks with the same addresses are asked about.
	Networks []string `json:"networks,omitempty"`
	// Where the VPN server is, and the address that it was reached at.
	Remotes []remote `json:"remotes,omitempty"`
	Server  string   `json:"server,omitempty"`
	// The person's answers.
	Home []place `json:"home,omitempty"`
	Away []place `json:"away,omitempty"`
	// Connected: no name has to be found.
	Up bool `json:"up,omitempty"`
	// Every name is asked through the tunnel.
	DNS bool `json:"dns,omitempty"`
	// Paused.
	Off bool `json:"off,omitempty"`
}

type remote struct {
	Host string `json:"host"`
	Port int    `json:"port"`
	TCP  bool   `json:"tcp,omitempty"`
}

// place is a network that this computer is on, known by its router.
type place struct {
	Network string `json:"network"`
	Router  string `json:"router,omitempty"`
}

// claim is what a network here wants for itself: the way to these addresses,
// or that they are on it.
type claim struct {
	Network string `json:"network"`
	// route or local
	Why string `json:"why"`
}

type guardEvent struct {
	Event string `json:"event"`
	// on, off or failed
	State  string  `json:"state,omitempty"`
	Reason string  `json:"reason,omitempty"`
	Claims []claim `json:"claims,omitempty"`
	// Is the person there, or does that network only have the same addresses?
	Asks []place `json:"asks,omitempty"`
	// Those that were answered with no, and are still here.
	Away  []place             `json:"away,omitempty"`
	Hosts map[string][]string `json:"hosts,omitempty"`
}

// wire is one of this computer's networks.
type wire struct {
	net netip.Prefix
	dev string
}

// route is a line of the system's list.
type route struct {
	to  netip.Prefix
	gw  netip.Addr
	dev string
}

// scene is where this computer is.
type scene struct {
	wires   []wire
	routes  []route
	routers map[netip.Addr]string // their hardware addresses
}

var privates = []netip.Prefix{
	netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("172.16.0.0/12"),
	netip.MustParsePrefix("192.168.0.0/16"), netip.MustParsePrefix("100.64.0.0/10"),
}

var linkLocal = netip.MustParsePrefix("169.254.0.0/16")

func private(p netip.Prefix) bool {
	return slices.ContainsFunc(privates, func(q netip.Prefix) bool { return p.Bits() >= q.Bits() && q.Contains(p.Addr()) })
}

// tunnelDevice: a Wi-Fi can't make one.
func tunnelDevice(name string) bool {
	return strings.HasPrefix(name, "utun") || strings.HasPrefix(name, "tunnels") || strings.HasPrefix(name, "lo")
}

func wires() []wire {
	var all []wire
	ifs, _ := net.Interfaces()
	for _, i := range ifs {
		if i.Flags&net.FlagUp == 0 || i.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		as, _ := i.Addrs()
		for _, a := range as {
			if p, err := netip.ParsePrefix(a.String()); err == nil && p.Addr().Is4() && !linkLocal.Contains(p.Addr()) {
				all = append(all, wire{p.Masked(), i.Name})
			}
		}
	}
	return all
}

// router is the hardware address of the router on this network: it tells one
// network from another with the same addresses.
func (s scene) router(w wire) string {
	for _, r := range s.routes {
		if r.gw.IsValid() && r.dev == w.dev && w.net.Contains(r.gw) && s.routers[r.gw] != "" {
			return s.routers[r.gw]
		}
	}
	return ""
}

// blocking is what tunnels-device gets: see block there.
type blocking struct {
	Full     bool     `json:"full,omitempty"`
	Networks []string `json:"networks,omitempty"`
	Near     []string `json:"near,omitempty"`
	Wire     bool     `json:"wire,omitempty"`
	Servers  []string `json:"servers,omitempty"`
	Ask      int      `json:"ask,omitempty"`
	Names    []string `json:"names,omitempty"`
	Quiet    bool     `json:"quiet,omitempty"`
	Off      bool     `json:"off,omitempty"`
}

// decide says what to block here, and what to tell the person.
func decide(g guarding, s scene, hosts map[string][]string, ask int) (blocking, guardEvent) {
	b := blocking{Full: g.Full, Wire: g.Near, Quiet: g.Full && (!g.Up || g.DNS), Ask: ask}
	e := guardEvent{Event: "guard", State: "on"}
	var there []netip.Prefix
	for _, n := range g.Networks {
		if p, err := netip.ParsePrefix(n); err == nil && p.Addr().Is4() {
			there = append(there, p)
			if !g.Full {
				b.Networks = append(b.Networks, p.String())
			}
		}
	}
	overlaps := func(p netip.Prefix) bool { return slices.ContainsFunc(there, p.Overlaps) }
	ours := map[netip.Addr]bool{}
	for _, r := range g.Remotes {
		proto := "/udp"
		if r.TCP {
			proto = "/tcp"
		}
		for _, h := range append(slices.Clone(hosts[r.Host]), g.Server) {
			if a, err := netip.ParseAddr(h); err == nil && a.Is4() {
				ours[a] = true
				if x := h + ":" + strconv.Itoa(r.Port) + proto; !slices.Contains(b.Servers, x) {
					b.Servers = append(b.Servers, x)
				}
			}
		}
	}
	add := func(all *[]string, n string) {
		if !slices.Contains(*all, n) {
			*all = append(*all, n)
		}
	}
	claims := func(p netip.Prefix, why string) {
		if c := (claim{p.String(), why}); !slices.Contains(e.Claims, c) && len(e.Claims) < 32 {
			e.Claims = append(e.Claims, c)
		}
	}
	for _, w := range s.wires {
		n := w.net.String()
		switch {
		case tunnelDevice(w.dev) || w.net.Bits() == 32:
		case !private(w.net):
			if g.Full || overlaps(w.net) {
				claims(w.net, "local")
			}
		case !overlaps(w.net):
			if g.Full && g.Near {
				add(&b.Near, n)
			}
		case g.Full && !g.Near:
			// Everything goes through the tunnel, this too.
		default:
			at := place{n, s.router(w)}
			switch {
			case slices.Contains(g.Home, at):
				add(&b.Near, n)
			case slices.Contains(g.Away, at):
				add(&b.Names, n)
				if !slices.Contains(e.Away, at) {
					e.Away = append(e.Away, at)
				}
			default:
				add(&b.Names, n)
				if !slices.Contains(e.Asks, at) {
					e.Asks = append(e.Asks, at)
				}
			}
		}
	}
	for _, r := range s.routes {
		if !r.gw.IsValid() || r.to.Bits() == 0 || tunnelDevice(r.dev) || r.to.Bits() == 32 && ours[r.to.Addr()] {
			continue
		}
		if g.Full || overlaps(r.to) {
			claims(r.to, "route")
		}
	}
	return b, e
}

type guard struct {
	out *json.Encoder

	mu   sync.Mutex
	want guarding
	// Something changed, here or in what is wanted.
	look chan struct{}

	socket string
	c      net.Conn
	// What tunnels-device answers. Closed when it has gone.
	in   <-chan []byte
	sent blocking
	at   time.Time
	said guardEvent

	ask     *net.UDPConn
	hosts   map[string][]string
	told    map[string][]string
	asked   time.Time
	where   string
	attempt int
}

// How often it looks by itself, and sets the block again: something else may
// have taken it away.
const lookEvery, setEvery = 2 * time.Second, 10 * time.Second

func guardMain(in io.Reader, out io.Writer) {
	g := &guard{out: json.NewEncoder(out), look: make(chan struct{}, 1), hosts: map[string][]string{}}
	// Held for as long as this runs: nothing else here can ask from it.
	g.ask, _ = net.ListenUDP("udp4", nil)
	done := make(chan struct{})
	go func() {
		defer close(done)
		sc := bufio.NewScanner(in)
		sc.Buffer(nil, 1<<20)
		for sc.Scan() {
			var w guarding
			if json.Unmarshal(sc.Bytes(), &w) != nil {
				return
			}
			g.mu.Lock()
			g.want = w
			g.mu.Unlock()
			g.again()
		}
	}()
	go watchRoutes(g.again)
	for {
		select {
		case <-done:
			if g.c != nil {
				g.c.Close()
			}
			return
		case <-g.look:
		case <-time.After(lookEvery):
		}
		g.mu.Lock()
		w := g.want
		g.mu.Unlock()
		if w.Socket != "" {
			g.step(w)
		}
	}
}

func (g *guard) again() {
	select {
	case g.look <- struct{}{}:
	default:
	}
}

func (g *guard) step(w guarding) {
	s := look()
	// What is already known comes first: a name takes time.
	g.known(w)
	g.hold(w, s)
	if g.find(w, s) {
		g.hold(w, s)
	}
	if len(g.hosts) > 0 && !reflect.DeepEqual(g.hosts, g.told) {
		g.told = maps.Clone(g.hosts)
		g.out.Encode(guardEvent{Event: "hosts", Hosts: g.hosts})
	}
}

// hold has the block be as it has to be here and now.
func (g *guard) hold(w guarding, s scene) {
	port := 0
	if g.ask != nil && !w.Up {
		port = g.ask.LocalAddr().(*net.UDPAddr).Port
	}
	b, e := decide(w, s, g.hosts, port)
	if w.Off {
		b, e = blocking{Off: true}, guardEvent{Event: "guard", State: "off"}
	}
	if g.socket != w.Socket && g.c != nil {
		g.c.Close()
		g.c = nil
	}
	if g.c != nil && len(g.in) == 0 {
		select {
		case <-g.in: // it has gone, and the block with it
			g.c.Close()
			g.c = nil
		default:
		}
	}
	if g.c == nil || !reflect.DeepEqual(b, g.sent) || time.Since(g.at) >= setEvery {
		if err := g.set(w.Socket, b); err != nil {
			// The program may have been replaced. Once more, at once.
			if err = g.set(w.Socket, b); err != nil {
				e = guardEvent{Event: "guard", State: "failed", Reason: err.Error()}
			}
		}
	}
	if !reflect.DeepEqual(e, g.said) {
		g.said = e
		g.out.Encode(e)
	}
}

func (g *guard) set(socket string, b blocking) error {
	lose := func(err error) error {
		if g.c != nil {
			g.c.Close()
			g.c = nil
		}
		return err
	}
	if g.c == nil {
		c, err := net.DialTimeout("unix", socket, 2*time.Second)
		if err != nil {
			return err
		}
		in := make(chan []byte, 1)
		go func() {
			defer g.again()
			defer close(in)
			b := bufio.NewReader(c)
			for {
				l, err := b.ReadBytes('\n')
				if err != nil {
					return
				}
				in <- l
			}
		}()
		g.c, g.in, g.socket = c, in, socket
	}
	line, _ := json.Marshal(map[string]any{"block": b})
	g.c.SetWriteDeadline(time.Now().Add(5 * time.Second))
	if _, err := g.c.Write(append(line, '\n')); err != nil {
		return lose(err)
	}
	var answer []byte
	select {
	case l, ok := <-g.in:
		if !ok {
			return lose(errors.New("tunnels-device ended"))
		}
		answer = l
	case <-time.After(10 * time.Second):
		return lose(errors.New("tunnels-device does not answer"))
	}
	var a struct {
		OK    bool   `json:"ok"`
		Error string `json:"error"`
	}
	if json.Unmarshal(answer, &a) != nil || !a.OK {
		return lose(errors.New("tunnels-device: " + a.Error))
	}
	g.sent, g.at = b, time.Now()
	return nil
}

// known are the addresses that need no question.
func (g *guard) known(w guarding) {
	names := map[string]bool{}
	for _, r := range w.Remotes {
		if a, err := netip.ParseAddr(r.Host); err == nil {
			g.hosts[r.Host] = []string{a.String()}
		}
		names[r.Host] = true
	}
	maps.DeleteFunc(g.hosts, func(h string, _ []string) bool { return !names[h] })
	// With more than one, it isn't known which of them that was.
	if len(names) == 1 && w.Server != "" && len(g.hosts[w.Remotes[0].Host]) == 0 {
		g.hosts[w.Remotes[0].Host] = []string{w.Server}
	}
}

// find asks where the VPN server is, while it is away: its address may have
// changed, and with the block no other program can ask.
func (g *guard) find(w guarding, s scene) bool {
	if w.Up || w.Off || g.ask == nil {
		g.asked, g.attempt = time.Time{}, 0
		return false
	}
	here := ""
	for _, x := range s.wires {
		here += x.net.String() + " "
	}
	if here != g.where {
		g.where, g.asked, g.attempt = here, time.Time{}, 0
	}
	wait := time.Minute
	if g.attempt > 0 {
		wait = min(5*time.Second*time.Duration(g.attempt), wait)
	}
	if time.Since(g.asked) < wait {
		return false
	}
	g.asked = time.Now()
	changed, failed := false, false
	done := map[string]bool{}
	for _, r := range w.Remotes {
		if _, err := netip.ParseAddr(r.Host); err == nil || done[r.Host] {
			continue
		}
		done[r.Host] = true
		if a := lookUp(g.ask, r.Host, resolvers(), 1500*time.Millisecond); len(a) == 0 {
			failed = true
		} else if !reflect.DeepEqual(a, g.hosts[r.Host]) {
			g.hosts[r.Host], changed = a, true
		}
	}
	if failed {
		g.attempt++
	} else {
		g.attempt = 0
	}
	return changed
}

// resolvers are the name servers that this computer uses for most names.
func resolvers() []netip.Addr {
	b, _ := os.ReadFile("/etc/resolv.conf")
	var all []netip.Addr
	for _, l := range strings.Split(string(b), "\n") {
		if f := strings.Fields(l); len(f) > 1 && f[0] == "nameserver" {
			if a, err := netip.ParseAddr(f[1]); err == nil && a.Is4() && len(all) < 3 {
				all = append(all, a)
			}
		}
	}
	return all
}

// substitute has openvpn go straight to these addresses: while all else is
// blocked, it can't ask for a name. Who the server is, its certificate says.
func substitute(profile string, hosts map[string][]string) string {
	var out []string
	inside := ""
	for _, l := range strings.Split(profile, "\n") {
		f := strings.Fields(l)
		if inside != "" {
			if l == "</"+inside+">" {
				inside = ""
			}
		} else if len(f) == 1 && strings.HasPrefix(l, "<") && strings.HasSuffix(l, ">") {
			inside = strings.Trim(l, "<>")
		} else if len(f) >= 2 && f[0] == "remote" && len(hosts[f[1]]) > 0 {
			for _, a := range hosts[f[1]] {
				if _, err := netip.ParseAddr(a); err == nil {
					out = append(out, strings.Join(append([]string{"remote", a}, f[2:]...), " "))
				}
			}
			continue
		}
		out = append(out, l)
	}
	return strings.Join(out, "\n")
}
