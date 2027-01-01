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
)

// The whole network, when the person turned that on: besides the services on
// 127.0.0.1, this computer gets a network device with the routes that the
// server named, so that every program here reaches every address there. The
// device comes from tunnels-device, which runs as root and does only that.
//
// The services go on as before, over their own network stack. Both have the
// same address, so each has ports of its own.

const firstPort, lastPort = 20000, 29999

type left struct {
	Network string `json:"network"`
	Why     string `json:"why"`
}

type device struct {
	f    *os.File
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

const flowFor, mostFlows = 3 * time.Minute, 4096

func askDevice(path string, t tunnel) (*device, []string, []left, error) {
	c, err := net.DialTimeout("unix", path, 2*time.Second)
	if err != nil {
		return nil, nil, nil, err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(15 * time.Second))
	u := c.(*net.UnixConn)
	line, _ := json.Marshal(map[string]any{"ip": t.IP, "mtu": t.MTU, "networks": t.Networks, "server": t.Server})
	if _, err := u.Write(append(line, '\n')); err != nil {
		return nil, nil, nil, err
	}
	b, oob := make([]byte, 16<<10), make([]byte, syscall.CmsgSpace(4))
	n, on, _, _, err := u.ReadMsgUnix(b, oob)
	if err != nil {
		return nil, nil, nil, err
	}
	var a struct {
		Name, Error string
		Networks    []string
		Left        []left
	}
	fd, err := passed(oob[:on])
	if err != nil {
		json.Unmarshal(b[:n], &a)
		return nil, nil, nil, errors.New("tunnels-device: " + a.Error)
	}
	if err := json.Unmarshal(b[:n], &a); err != nil {
		syscall.Close(fd)
		return nil, nil, nil, err
	}
	d := &device{f: os.NewFile(uintptr(fd), a.Name), flows: map[flow]time.Time{}}
	d.me, _ = netip.ParseAddr(t.IP)
	if runtime.GOOS == "darwin" {
		d.head = 4
	}
	for _, s := range a.Networks {
		if p, err := netip.ParsePrefix(s); err == nil {
			d.to = append(d.to, p)
		}
	}
	return d, a.Networks, a.Left, nil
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
	// With the device go its routes.
	if d := n.dev.Swap(nil); d != nil {
		d.f.Close()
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

// setWhole turns it on with the way to tunnels-device, or off with "".
func (r *run) setWhole(path string) {
	r.mu.Lock()
	r.whole = path
	first := path != "" && !r.watching
	r.watching = r.watching || first
	r.mu.Unlock()
	r.join()
	if first {
		go r.watch()
	}
}

// watch notices when this computer comes to another network, such as home:
// what is there is then reached directly.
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

func (r *run) join() {
	r.joinM.Lock()
	defer r.joinM.Unlock()
	r.mu.Lock()
	path, n, up := r.whole, r.net, r.isUp && !r.ending
	r.mu.Unlock()
	if n == nil || !up && path != "" {
		return
	}
	had := n.dev.Load() != nil
	n.leave()
	if path == "" {
		r.around = ""
		if had {
			r.say(event{Event: "whole", State: "off"})
		}
		return
	}
	r.around = around() + "."
	d, nets, out, err := askDevice(path, n.t)
	if err != nil {
		r.say(event{Event: "log", Line: "Whole network: " + err.Error()})
		r.say(event{Event: "whole", State: "failed"})
		return
	}
	n.enter(d)
	// It may have ended meanwhile.
	r.mu.Lock()
	gone := r.ending || r.net != n
	r.mu.Unlock()
	if gone {
		n.leave()
		return
	}
	r.say(event{Event: "whole", State: "on", Networks: nets, Left: out})
}
