// tunnels-device gives tunnels-network a network device on a Mac, for a
// network that the person wants to reach as a whole. Only an administrator
// may make one, so this small program runs as root: launchd starts it for
// each connection to its socket, which only the person who installed it may
// open. It makes one device with the routes that were asked for, hands it
// over, and waits for the other end to go. Then it takes back what does not
// go with the device: the way to the VPN server, and the DNS. Or it keeps
// traffic from leaving outside the tunnel, for as long as the connection to it
// lasts (block.go).
//
// What asks is not trusted more than the person is: it can lead this
// computer's traffic to itself or stop it, as the person can, and nothing else. All of
// it ends with the connection, and nothing is written down.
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
	"os/signal"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

type ask struct {
	IP  string `json:"ip"`
	MTU int    `json:"mtu"`
	// What the server named. It is not asked about the rest of the internet.
	Networks []string `json:"networks"`
	// What the person typed, which may be public addresses too.
	Own []string `json:"own,omitempty"`
	// The VPN server's own address: the way to it must stay as it is.
	Server string `json:"server,omitempty"`
	// Everything goes there; with Near, not what is in the networks that this
	// computer is on.
	Full bool `json:"full,omitempty"`
	Near bool `json:"near,omitempty"`
	DNS  *dns `json:"dns,omitempty"`
	// Nothing of the above, but a block.
	Block *block `json:"block,omitempty"`
}

// dns is asked through the device, for every name or only for these.
type dns struct {
	Servers []string `json:"servers"`
	Domains []string `json:"domains,omitempty"`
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
	DNS      bool     `json:"dns,omitempty"`
	Error    string   `json:"error,omitempty"`
}

const mostNetworks = 64

var (
	errAsk  = errors.New("bad request")
	errWay  = errors.New("no way to the server")
	errFull = errors.New("another connection takes all traffic")
	errHere = errors.New("the address there is on a network here")
)

// undo is what has to be taken back at the end, the last one first.
type undo struct {
	all []func()
	// A program beside this one, which does it if this one can't.
	beside *exec.Cmd
	tell   io.WriteCloser
}

func (u *undo) add(f func()) { u.all = append(u.all, f) }

// command is taken back by running this. What is beside this program does
// that too, however this one ends.
func (u *undo) command(args ...string) {
	u.add(func() { command(args[0], args[1:]...) })
	if u.tell == nil {
		self, err := os.Executable()
		if err != nil {
			return
		}
		c := exec.Command(self, "keep")
		// What ends this program's group must not end it too.
		c.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
		in, err := c.StdinPipe()
		if err != nil || c.Start() != nil {
			return
		}
		u.beside, u.tell = c, in
	}
	line, _ := json.Marshal(args)
	u.tell.Write(append(line, '\n'))
}

func (u *undo) run() {
	for i := len(u.all) - 1; i >= 0; i-- {
		u.all[i]()
	}
	u.all = nil
	if u.tell != nil {
		io.WriteString(u.tell, "[]\n")
		u.tell.Close()
		u.beside.Wait()
		u.tell = nil
	}
}

func main() {
	os.Clearenv()
	if len(os.Args) != 2 {
		os.Exit(2)
	}
	if os.Args[1] == "keep" {
		keep()
		return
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
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	u.SetDeadline(time.Now().Add(20 * time.Second))
	var back undo
	in := bufio.NewReaderSize(u, 16<<10)
	q, err := read(in)
	if err == nil && q.Block != nil {
		u.SetDeadline(time.Time{})
		done := make(chan struct{})
		go func() { holdBlock(u, in, *q.Block, &back); close(done) }()
		select {
		case <-done:
		case <-stop:
			// So that nothing is set any more while it is taken back.
			u.Close()
			<-done
		}
		back.run()
		return
	}
	var a answer
	var fd int
	if err == nil {
		a, fd, err = serve(q, &back)
	}
	if err != nil {
		back.run()
		a = answer{Error: err.Error()}
	}
	line, _ := json.Marshal(a)
	var rights []byte
	if err == nil {
		rights = syscall.UnixRights(fd)
	}
	if _, _, werr := u.WriteMsgUnix(line, rights, nil); werr != nil || err != nil {
		back.run()
		os.Exit(1)
	}
	// From now on only the other end has the device.
	syscall.Close(fd)
	u.SetDeadline(time.Time{})
	gone := make(chan struct{})
	go func() {
		// Nothing more is said, so this returns when it has gone.
		u.Read(make([]byte, 1))
		close(gone)
	}()
	select {
	case <-gone:
	case <-stop:
	}
	back.run()
}

func read(in *bufio.Reader) (ask, error) {
	var q ask
	line, err := in.ReadSlice('\n')
	if err != nil || json.Unmarshal(line, &q) != nil {
		return q, errAsk
	}
	return q, nil
}

func serve(q ask, back *undo) (answer, int, error) {
	me, err := netip.ParseAddr(q.IP)
	if err != nil || !private(netip.PrefixFrom(me, 32)) || q.MTU < 576 || q.MTU > 9000 || len(q.Networks)+len(q.Own) > mostNetworks || q.DNS != nil && !q.DNS.valid() {
		return answer{}, 0, errAsk
	}
	srv, _ := netip.ParseAddr(q.Server)
	srv = srv.Unmap()
	around := here()
	// With such an address, what is near could no longer be reached.
	if covers(around, me) {
		return answer{}, 0, errHere
	}
	// The address of this computer itself needs no way.
	q.Networks = slices.DeleteFunc(q.Networks, func(n string) bool { return n == q.IP+"/32" })
	take, out := choose(q.Networks, q.Own, around)
	if q.Full {
		take, out = everything(around, q.Near), nil
	}
	fd, name, err := create()
	if err != nil {
		return answer{}, 0, err
	}
	fail := func(err error) (answer, int, error) {
		syscall.Close(fd)
		return answer{}, 0, err
	}
	if err := address(name, me, q.MTU); err != nil {
		return fail(err)
	}
	// Its packets must go on outside the tunnel.
	if covers(take, srv) || q.Full {
		if !srv.IsValid() {
			return fail(errWay)
		}
		if err := keepWay(srv, q.Full && !q.Near, back); err != nil {
			if q.Full {
				return fail(errWay)
			}
			var rest []netip.Prefix
			for _, p := range take {
				if p.Contains(srv) {
					out = append(out, left{p.String(), "server"})
				} else {
					rest = append(rest, p)
				}
			}
			take = rest
		}
	}
	a := answer{Name: name, Left: out}
	for _, p := range take {
		if route(name, p) == nil {
			a.Networks = append(a.Networks, p.String())
		} else if q.Full {
			return fail(errFull)
		} else {
			a.Left = append(a.Left, left{p.String(), "taken"})
		}
	}
	if q.Full {
		a.Networks = []string{"0.0.0.0/0"}
		// Only IPv4 goes through, so IPv6 must not go around it.
		if err := stopIPv6(name, back); err != nil {
			return fail(err)
		}
	}
	if q.DNS != nil {
		for _, s := range q.DNS.Servers {
			p := netip.MustParseAddr(s)
			if !covers(take, p) && !covers(around, p) && route(name, netip.PrefixFrom(p, 32)) == nil {
				a.Networks = append(a.Networks, s+"/32")
			}
		}
		a.DNS = setDNS(name, *q.DNS, back) == nil
	}
	return a, fd, nil
}

func (d *dns) valid() bool {
	if len(d.Servers) == 0 || len(d.Servers) > 4 || len(d.Domains) > 32 {
		return false
	}
	for _, s := range d.Servers {
		if a, err := netip.ParseAddr(s); err != nil || !unicast(netip.PrefixFrom(a, 32)) {
			return false
		}
	}
	for _, n := range d.Domains {
		if n == "" || len(n) > 253 || n[0] == '-' || n[0] == '.' {
			return false
		}
		for _, c := range n {
			if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '.' || c == '_') {
				return false
			}
		}
	}
	return true
}

var privates = []netip.Prefix{
	netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("172.16.0.0/12"),
	netip.MustParsePrefix("192.168.0.0/16"), netip.MustParsePrefix("100.64.0.0/10"),
}

// What no network there can have: this computer itself, what is only on the
// same wire, and what goes to many.
var never = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("127.0.0.0/8"),
	netip.MustParsePrefix("169.254.0.0/16"), netip.MustParsePrefix("224.0.0.0/3"),
}

func private(p netip.Prefix) bool {
	for _, q := range privates {
		if p.Addr().Is4() && p.Bits() >= q.Bits() && q.Contains(p.Addr()) {
			return true
		}
	}
	return false
}

func unicast(p netip.Prefix) bool {
	if !p.Addr().Is4() || p.Bits() < 1 {
		return false
	}
	for _, q := range never {
		if q.Overlaps(p) {
			return false
		}
	}
	return true
}

func covers(all []netip.Prefix, a netip.Addr) bool {
	for _, p := range all {
		if p.Contains(a) {
			return true
		}
	}
	return false
}

// choose says which networks may lead to the device. One that this computer
// is on itself is left alone, or its printer and its router would be gone.
func choose(sent, own []string, here []netip.Prefix) ([]netip.Prefix, []left) {
	var take []netip.Prefix
	var out []left
	seen := map[netip.Prefix]bool{}
next:
	for i, s := range append(append([]string{}, sent...), own...) {
		p, err := netip.ParsePrefix(s)
		if err != nil || p != p.Masked() || seen[p] {
			continue
		}
		seen[p] = true
		if i < len(sent) && !private(p) || !unicast(p) {
			out = append(out, left{s, "public"})
			continue
		}
		for _, h := range here {
			if h.Bits() <= p.Bits() && h.Contains(p.Addr()) {
				out = append(out, left{s, "here"})
				continue next
			}
		}
		take = append(take, p)
	}
	return take, out
}

// everything is the internet in two halves, which count before the usual
// way out without replacing it. The networks that this computer is on count
// before those, unless they are cut in half too.
func everything(here []netip.Prefix, near bool) []netip.Prefix {
	halves := func(p netip.Prefix) []netip.Prefix {
		b := p.Addr().As4()
		i := p.Bits()
		b[i/8] |= 0x80 >> (i % 8)
		return []netip.Prefix{netip.PrefixFrom(p.Addr(), i+1), netip.PrefixFrom(netip.AddrFrom4(b), i+1)}
	}
	all := halves(netip.PrefixFrom(netip.IPv4Unspecified(), 0))
	if !near {
		seen := map[netip.Prefix]bool{}
		for _, h := range here {
			if h.Bits() < 32 && !seen[h] {
				seen[h] = true
				all = append(all, halves(h)...)
			}
		}
	}
	return all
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
			if p, err := netip.ParsePrefix(a.String()); err == nil && p.Addr().Is4() && !p.Addr().IsLinkLocalUnicast() {
				all = append(all, p.Masked())
			}
		}
	}
	return all
}

// keepWay holds on to the way to the server as it is now: through the router,
// or straight when the server is on the same wire. Without the near networks
// the router needs a way of its own.
func keepWay(srv netip.Addr, router bool, back *undo) error {
	gw, dev, err := wayTo(srv)
	if err != nil || dev == "" {
		return errWay
	}
	if gw.IsValid() && router && gw.Is4() {
		if hold(gw, netip.Addr{}, dev) == nil {
			back.command(way("delete", gw, netip.Addr{}, dev)...)
		}
	}
	switch err := hold(srv, gw, dev); {
	case err == nil:
		back.command(way("delete", srv, gw, dev)...)
	case !errors.Is(err, os.ErrExist):
		return err
	}
	return nil
}

func command(path string, args ...string) error {
	_, err := output(path, args...)
	return err
}

func output(path string, args ...string) (string, error) {
	c := exec.Command(path, args...)
	c.Env = []string{"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C"}
	b, err := c.CombinedOutput()
	out := string(b)
	// A Mac's route says this and ends well.
	if strings.Contains(out, "File exists") {
		return out, os.ErrExist
	}
	if err != nil || strings.Contains(out, "not in table") {
		return out, errors.New(path + ": " + strings.TrimSpace(out))
	}
	return out, nil
}

func run(args []string) error { return command(args[0], args[1:]...) }

func hold(a, gw netip.Addr, dev string) error { return run(way("add", a, gw, dev)) }
