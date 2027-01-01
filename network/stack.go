package main

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
)

// The far network, kept inside this program. The computer gets no network
// device and no route, so nothing else on it can reach that network, and
// that network can't reach the computer: nothing listens in here. Only when
// the person wants the whole network is it otherwise: see whole.go.

type tunnel struct {
	Fd  int      `json:"-"`
	IP  string   `json:"ip"`
	MTU int      `json:"mtu"`
	DNS []string `json:"dns,omitempty"`
	// For the whole network: what the server says is there, and its address.
	Networks []string `json:"networks,omitempty"`
	Server   string   `json:"server,omitempty"`
}

type network struct {
	s   *stack.Stack
	ep  *channel.Endpoint
	f   *os.File
	end context.CancelFunc
	dev atomic.Pointer[device]

	mu  sync.Mutex // the name servers may change while it is in use
	dns []netip.AddrPort
	t   tunnel
}

// What went through the tunnel since this program started, in bytes of
// packets: from the network to this computer, and the other way.
var trafficDown, trafficUp atomic.Uint64

func open(t tunnel) (*network, error) {
	// A Mac's default holds only two packets, and drops the others.
	syscall.SetsockoptInt(t.Fd, syscall.SOL_SOCKET, syscall.SO_RCVBUF, 1<<20)
	syscall.SetsockoptInt(t.Fd, syscall.SOL_SOCKET, syscall.SO_SNDBUF, 1<<20)
	f := os.NewFile(uintptr(t.Fd), "tunnel")
	me, err := netip.ParseAddr(t.IP)
	if err != nil || !me.Is4() {
		f.Close()
		return nil, errors.New("no IPv4 address")
	}
	if t.MTU < 576 || t.MTU > 65535 {
		t.MTU = 1500
	}
	s := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol, udp.NewProtocol},
	})
	s.SetPortRange(firstPort, lastPort)
	sack := tcpip.TCPSACKEnabled(true)
	s.SetTransportProtocolOption(tcp.ProtocolNumber, &sack)
	// What doesn't fit is dropped, and a large transfer then stalls for
	// seconds: room for the most that one connection has under way.
	ep := channel.New(8192, uint32(t.MTU), "")
	if e := s.CreateNIC(1, ep); e != nil {
		f.Close()
		return nil, errors.New(e.String())
	}
	s.AddProtocolAddress(1, tcpip.ProtocolAddress{Protocol: ipv4.ProtocolNumber, AddressWithPrefix: netip.PrefixFrom(me, 32)}, stack.AddressProperties{})
	s.SetRouteTable([]tcpip.Route{{Destination: header.IPv4EmptySubnet, NIC: 1}})

	ctx, end := context.WithCancel(context.Background())
	n := &network{s: s, ep: ep, f: f, end: end, t: t}
	n.names(t.DNS)
	go func() {
		b := make([]byte, 65536)
		for {
			k, err := f.Read(b)
			if err != nil {
				return
			}
			if k == 0 {
				continue
			}
			trafficDown.Add(uint64(k))
			if d := n.dev.Load(); d != nil && !d.arrives(b[:k]) {
				continue
			}
			p := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(append([]byte(nil), b[:k]...))})
			ep.InjectInbound(ipv4.ProtocolNumber, p)
			p.DecRef()
		}
	}()
	go func() {
		for {
			p := ep.ReadContext(ctx)
			if p == nil {
				return
			}
			v := p.ToView()
			n.send(v.AsSlice())
			v.Release()
			p.DecRef()
		}
	}()
	return n, nil
}

// told is what openvpn and the server said of it.
func (n *network) told() tunnel {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.t
}

// names takes the name servers there. None leaves those that are known.
func (n *network) names(servers []string) {
	if len(servers) == 0 {
		return
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	n.t.DNS, n.dns = servers, nil
	for _, d := range servers {
		if a, err := netip.ParseAddr(d); err == nil && a.Is4() {
			n.dns = append(n.dns, netip.AddrPortFrom(a, 53))
		}
	}
}

// send gives openvpn a packet.
func (n *network) send(b []byte) {
	trafficUp.Add(uint64(len(b)))
	// On a Mac a full buffer at openvpn's end is an error, not a wait.
	for {
		_, err := n.f.Write(b)
		if !errors.Is(err, syscall.ENOBUFS) {
			return
		}
		time.Sleep(100 * time.Microsecond)
	}
}

func (n *network) close() {
	n.leave()
	n.end()
	n.f.Close()
	n.s.Close()
}

// find gives the address of a host there, asking that network's own name
// servers. The computer's are never asked: they would learn the names.
func (n *network) find(ctx context.Context, host string) (netip.Addr, error) {
	if a, err := netip.ParseAddr(host); err == nil {
		if !a.Is4() {
			return a, errNoAddress
		}
		return a, nil
	}
	n.mu.Lock()
	servers := n.dns
	n.mu.Unlock()
	for _, d := range servers {
		r := net.Resolver{PreferGo: true, Dial: func(ctx context.Context, proto, _ string) (net.Conn, error) {
			to := tcpip.FullAddress{NIC: 1, Addr: d.Addr(), Port: d.Port()}
			if len(proto) >= 3 && proto[:3] == "tcp" {
				return gonet.DialContextTCP(ctx, n.s, to, ipv4.ProtocolNumber)
			}
			return gonet.DialUDP(n.s, nil, &to, ipv4.ProtocolNumber)
		}}
		// With the dot, names of the computer's own network are not tried.
		all, err := r.LookupNetIP(ctx, "ip4", host+".")
		if err == nil && len(all) > 0 {
			return all[0].Unmap(), nil
		}
	}
	return netip.Addr{}, errNoAddress
}

var errNoAddress = errors.New("no address")

func (n *network) dial(host string, port int) (*gonet.TCPConn, error) {
	ctx, end := context.WithTimeout(context.Background(), 10*time.Second)
	defer end()
	a, err := n.find(ctx, host)
	if err != nil {
		return nil, err
	}
	return gonet.DialContextTCP(ctx, n.s, tcpip.FullAddress{NIC: 1, Addr: a, Port: uint16(port)}, ipv4.ProtocolNumber)
}
