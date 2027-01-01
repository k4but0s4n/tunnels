package main

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"os"
	"runtime"
	"slices"
	"sync"
	"syscall"
	"time"

	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
)

// The whole network, when the person turned that on: besides the services on
// 127.0.0.1, this computer gets a network device that leads there, so that
// every program here reaches every address there. Either only some networks
// go through it (a split tunnel): those that the server named and those that
// the person typed. Or all traffic does (a full tunnel). The device comes from
// tunnels-device, which runs as root and does only that.
//
// The services go on as before, over their own network stack. Both have the
// same address, so each has ports of its own.

const firstPort, lastPort = 20000, 29999

// whole is how the person wants it.
type whole struct {
	// The way to tunnels-device; "" for off.
	Socket string `json:"socket"`
	Full   bool   `json:"full,omitempty"`
	// Full: the networks that this computer is on stay within reach.
	Near bool `json:"near,omitempty"`
	// Split: the networks that the server named, and the person's own.
	Sent bool     `json:"sent,omitempty"`
	Own  []string `json:"own,omitempty"`
	DNS  *names   `json:"dns,omitempty"`
}

// names says who is asked for names while it is on: these servers, or those
// that the VPN server named; for every name, or for those in some domains.
type names struct {
	Servers []string `json:"servers,omitempty"`
	Domains []string `json:"domains,omitempty"`
}

type left struct {
	Network string `json:"network"`
	Why     string `json:"why"`
}

type device struct {
	f    *os.File
	c    *net.UnixConn // open for as long as the device is wanted
	me   netip.Addr
	to   []netip.Prefix
	head int // a Mac puts 4 bytes before each packet

	mu    sync.Mutex
	flows map[flow]time.Time
}

type flow struct {
	port uint16
	far  netip.AddrPort
}

const flowFor, mostFlows = 3 * time.Minute, 16384

// given is what came of asking for a device.
type given struct {
	Name, Error string
	Networks    []string
	Left        []left
	DNS         bool
}

func askDevice(w whole, t tunnel, servers []string) (*device, given, error) {
	var a given
	c, err := net.DialTimeout("unix", w.Socket, 2*time.Second)
	if err != nil {
		return nil, a, err
	}
	u := c.(*net.UnixConn)
	fail := func(err error) (*device, given, error) {
		u.Close()
		return nil, a, err
	}
	u.SetDeadline(time.Now().Add(20 * time.Second))
	// The last one is the VPN's own: without it, nothing there answers.
	nets := t.Networks
	if !w.Sent && len(nets) > 0 {
		nets = nets[len(nets)-1:]
	}
	q := map[string]any{"ip": t.IP, "mtu": t.MTU, "networks": nets, "own": w.Own, "server": t.Server, "full": w.Full, "near": w.Near}
	if len(servers) > 0 {
		q["dns"] = names{servers, w.DNS.Domains}
	}
	line, _ := json.Marshal(q)
	if _, err := u.Write(append(line, '\n')); err != nil {
		return fail(err)
	}
	b, oob := make([]byte, 16<<10), make([]byte, syscall.CmsgSpace(4))
	n, on, _, _, err := u.ReadMsgUnix(b, oob)
	if err != nil {
		return fail(err)
	}
	fd, err := passed(oob[:on])
	if err != nil {
		json.Unmarshal(b[:n], &a)
		return fail(errors.New("tunnels-device: " + a.Error))
	}
	if err := json.Unmarshal(b[:n], &a); err != nil {
		syscall.Close(fd)
		return fail(err)
	}
	u.SetDeadline(time.Time{})
	d := &device{f: os.NewFile(uintptr(fd), a.Name), c: u, flows: map[flow]time.Time{}}
	d.me, _ = netip.ParseAddr(t.IP)
	if runtime.GOOS == "darwin" {
		d.head = 4
	}
	for _, s := range a.Networks {
		if p, err := netip.ParsePrefix(s); err == nil {
			d.to = append(d.to, p)
		}
	}
	return d, a, nil
}

// close gives the device back, with its routes, and waits until
// tunnels-device has taken back the rest: the next one must find the
// computer as it was.
func (d *device) close() {
	d.f.Close()
	d.c.CloseWrite()
	d.c.SetReadDeadline(time.Now().Add(4 * time.Second))
	d.c.Read(make([]byte, 1))
	d.c.Close()
}

func (d *device) leads(a netip.Addr) bool {
	return slices.ContainsFunc(d.to, func(p netip.Prefix) bool { return p.Contains(a) })
}

// packet is what the rules below go by.
type packet struct {
	from, to         netip.Addr
	proto            byte
	later            bool // a later fragment, which has no ports
	source, dest     uint16
	opens            bool // the first packet of a TCP connection
	icmp             byte
	innerPort        uint16 // for an ICMP error: from which port here
	hasPorts, hasErr bool
}

const (
	icmpProto = 1
	tcpProto  = 6
	udpProto  = 17
)

func read(b []byte) (packet, bool) {
	var p packet
	if len(b) < 20 || b[0]>>4 != 4 {
		return p, false
	}
	h := int(b[0]&15) * 4
	if h < 20 || len(b) < h {
		return p, false
	}
	p.from, p.to = netip.AddrFrom4([4]byte(b[12:16])), netip.AddrFrom4([4]byte(b[16:20]))
	p.proto = b[9]
	if binary.BigEndian.Uint16(b[6:])&0x1fff != 0 {
		p.later = true
		return p, true
	}
	in := b[h:]
	switch p.proto {
	case tcpProto:
		if len(in) < 14 {
			return p, false
		}
		// SYN without ACK
		p.opens = in[13]&0x12 == 0x02
	case udpProto:
		if len(in) < 8 {
			return p, false
		}
	case icmpProto:
		if len(in) < 8 {
			return p, false
		}
		p.icmp = in[0]
		if p.icmp == 3 || p.icmp == 11 || p.icmp == 12 {
			if o := in[8:]; len(o) >= 20 && o[0]>>4 == 4 {
				if oh := int(o[0]&15) * 4; oh >= 20 && len(o) >= oh+2 && (o[9] == tcpProto || o[9] == udpProto) {
					p.innerPort, p.hasErr = binary.BigEndian.Uint16(o[oh:]), true
				}
			}
		}
		return p, true
	default:
		return p, true
	}
	p.source, p.dest, p.hasPorts = binary.BigEndian.Uint16(in), binary.BigEndian.Uint16(in[2:]), true
	return p, true
}

func ofServices(port uint16) bool { return port >= firstPort && port <= lastPort }

// arrives takes a packet from that network. It says whether the packet is
// also, or only, for the services' own stack. Nothing there may open a
// connection to this computer: only answers come in.
func (d *device) arrives(b []byte) bool {
	p, ok := read(b)
	if !ok || p.to != d.me {
		return false
	}
	if p.hasPorts && ofServices(p.dest) || p.hasErr && ofServices(p.innerPort) || p.proto == icmpProto && p.icmp == 8 && !p.later {
		return true
	}
	if d.comesIn(p) {
		d.write(b)
	}
	return p.later
}

func (d *device) comesIn(p packet) bool {
	switch p.proto {
	case icmpProto:
		return p.later || p.icmp == 0 || p.icmp == 3 || p.icmp == 11 || p.icmp == 12
	case tcpProto:
		return d.leads(p.from) && !p.opens
	case udpProto:
		if p.later {
			return d.leads(p.from)
		}
		k := flow{p.dest, netip.AddrPortFrom(p.from, p.source)}
		d.mu.Lock()
		defer d.mu.Unlock()
		if t, ok := d.flows[k]; !ok || time.Since(t) > flowFor {
			return false
		}
		d.flows[k] = time.Now()
		return true
	}
	return false
}

// leaves says whether a packet of this computer's may go there.
func (d *device) leaves(b []byte) bool {
	p, ok := read(b)
	if !ok || p.from != d.me || !d.leads(p.to) {
		return false
	}
	if p.proto == udpProto && p.hasPorts {
		k, now := flow{p.source, netip.AddrPortFrom(p.to, p.dest)}, time.Now()
		d.mu.Lock()
		if len(d.flows) >= mostFlows {
			for k, t := range d.flows {
				if now.Sub(t) > flowFor {
					delete(d.flows, k)
				}
			}
			if len(d.flows) >= mostFlows {
				clear(d.flows)
			}
		}
		d.flows[k] = now
		d.mu.Unlock()
	}
	return true
}

func (d *device) write(b []byte) {
	if d.head == 0 {
		d.f.Write(b)
		return
	}
	// AF_INET, as a Mac wants it
	d.f.Write(append([]byte{0, 0, 0, 2}, b...))
}

// enter leads the packets of this computer there, until leave.
func (n *network) enter(d *device) {
	n.leave()
	n.dev.Store(d)
	go func() {
		b := make([]byte, 65536)
		for {
			k, err := d.f.Read(b)
			if err != nil {
				return
			}
			if k > d.head && d.leaves(b[d.head:k]) {
				n.send(b[d.head:k])
			}
		}
	}()
}

func (n *network) leave() {
	if d := n.dev.Swap(nil); d != nil {
		d.close()
	}
}

// around are the networks that this computer is on now.
func around() string {
	s := ""
	ifs, _ := net.Interfaces()
	for _, i := range ifs {
		if i.Flags&net.FlagUp == 0 || i.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		as, _ := i.Addrs()
		for _, a := range as {
			if p, err := netip.ParsePrefix(a.String()); err == nil && p.Addr().Is4() {
				s += p.Masked().String() + " "
			}
		}
	}
	return s
}

// answering are those of these name servers that say anything at all, asked
// through the tunnel. A server that stays silent would leave this computer
// without names.
func (n *network) answering(servers []string) []string {
	out := make([]bool, len(servers))
	var all sync.WaitGroup
	for i, s := range servers {
		a, err := netip.ParseAddr(s)
		if err != nil || !a.Is4() {
			continue
		}
		all.Add(1)
		go func() {
			defer all.Done()
			c, err := gonet.DialUDP(n.s, nil, &tcpip.FullAddress{NIC: 1, Addr: a, Port: 53}, ipv4.ProtocolNumber)
			if err != nil {
				return
			}
			defer c.Close()
			for try := range 3 {
				// Who has the root? Every name server knows, or says no.
				id := byte(try + 1)
				c.Write([]byte{'t', id, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1})
				c.SetReadDeadline(time.Now().Add(1200 * time.Millisecond))
				b := make([]byte, 1500)
				if k, err := c.Read(b); err == nil && k >= 12 && b[0] == 't' && b[2]&0x80 != 0 {
					out[i] = true
					return
				}
			}
		}()
	}
	all.Wait()
	var yes []string
	for i, ok := range out {
		if ok {
			yes = append(yes, servers[i])
		}
	}
	return yes
}

// setWhole turns it on as the person wants it, or off. What was said last
// counts, and nothing else waits for it.
func (r *run) setWhole(w whole) {
	r.mu.Lock()
	r.whole = w
	first := w.Socket != "" && !r.watching
	r.watching = r.watching || first
	r.mu.Unlock()
	go r.join()
	if first {
		go r.watch()
	}
}

// watch notices when this computer comes to another network, such as home:
// what is there is then reached directly. And when tunnels-device ended by
// itself, it is asked again.
func (r *run) watch() {
	for {
		select {
		case <-r.gone:
			return
		case <-time.After(3 * time.Second):
		}
		r.joinM.Lock()
		old := r.around
		r.joinM.Unlock()
		if old != "" && around()+"." != old {
			r.join()
		}
	}
}

// loses waits for tunnels-device to go. If that wasn't asked for, such as
// when an administrator replaced it, the device is asked for again.
func (r *run) loses(n *network, d *device) {
	d.c.Read(make([]byte, 1))
	if n.dev.Load() == d {
		time.Sleep(time.Second)
		if n.dev.Load() == d {
			r.join()
		}
	}
}

// pause gives the computer its usual way back while the server is away: with
// all traffic or all names going there, it could not even find the server.
func (r *run) pause() {
	r.joinM.Lock()
	defer r.joinM.Unlock()
	r.mu.Lock()
	n, w, up := r.net, r.whole, r.isUp
	r.mu.Unlock()
	if n != nil && !up && (w.Full || w.DNS != nil) {
		n.leave()
	}
}

func (r *run) join() {
	r.joinM.Lock()
	defer r.joinM.Unlock()
	r.mu.Lock()
	w, n, up := r.whole, r.net, r.isUp && !r.ending
	r.mu.Unlock()
	if n == nil || !up && w.Socket != "" {
		return
	}
	had := n.dev.Load() != nil
	n.leave()
	if w.Socket == "" {
		r.around = ""
		if had {
			r.say(event{Event: "whole", State: "off"})
		}
		return
	}
	e := event{Event: "whole", State: "on"}
	var servers []string
	if w.DNS != nil {
		if servers = w.DNS.Servers; len(servers) == 0 {
			servers = n.t.DNS
		}
		if len(servers) == 0 {
			e.DNS = "none"
		} else if servers = n.answering(servers); len(servers) == 0 {
			e.DNS = "no-answer"
		}
	}
	r.around = around() + "."
	d, a, err := askDevice(w, n.t, servers)
	if err != nil {
		r.say(event{Event: "log", Line: "Whole network: " + err.Error()})
		r.say(event{Event: "whole", State: "failed"})
		return
	}
	n.enter(d)
	go r.loses(n, d)
	// It may have ended meanwhile.
	r.mu.Lock()
	gone := r.ending || r.net != n || !r.isUp && (w.Full || w.DNS != nil)
	r.mu.Unlock()
	if gone {
		n.leave()
		return
	}
	e.Networks, e.Left = a.Networks, a.Left
	if len(servers) > 0 {
		e.DNS = "on"
		e.Servers = servers
		if !a.DNS {
			e.DNS = "failed"
		}
	}
	r.say(e)
}
