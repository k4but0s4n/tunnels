package main

import (
	"encoding/binary"
	"net/netip"
	"reflect"
	"slices"
	"testing"
	"time"
)

func ip4(from, to string, proto byte, in []byte) []byte {
	b := make([]byte, 20, 20+len(in))
	b[0], b[9] = 0x45, proto
	a, c := netip.MustParseAddr(from).As4(), netip.MustParseAddr(to).As4()
	copy(b[12:], a[:])
	copy(b[16:], c[:])
	binary.BigEndian.PutUint16(b[2:], uint16(20+len(in)))
	return append(b, in...)
}

func ports(from, to uint16, flags byte) []byte {
	b := make([]byte, 20)
	binary.BigEndian.PutUint16(b, from)
	binary.BigEndian.PutUint16(b[2:], to)
	b[13] = flags
	return b
}

// That network may answer this computer, and no more.
func TestOnlyAnswersComeIn(t *testing.T) {
	d := &device{me: netip.MustParseAddr(me), to: []netip.Prefix{netip.MustParsePrefix("10.40.20.0/24")}, flows: map[flow]time.Time{}}
	const far = "10.40.20.42"
	in := func(from string, proto byte, b []byte) bool {
		p, ok := read(ip4(from, me, proto, b))
		return ok && d.comesIn(p)
	}
	const syn, ack = 2, 16
	if in(far, tcpProto, ports(5000, 22, syn)) {
		t.Error("a connection to this computer was let in")
	}
	if !in(far, tcpProto, ports(22, 50000, syn|ack)) || !in(far, tcpProto, ports(22, 50000, ack)) {
		t.Error("an answer was not let in")
	}
	if in("10.0.99.1", tcpProto, ports(22, 50000, ack)) {
		t.Error("from a network that was not joined")
	}
	if in(far, udpProto, ports(53, 50000, 0)) {
		t.Error("UDP that nobody asked for")
	}
	if !d.leaves(ip4(me, far, udpProto, ports(50000, 53, 0))) || !in(far, udpProto, ports(53, 50000, 0)) || in(far, udpProto, ports(54, 50000, 0)) {
		t.Error("UDP answers")
	}
	if in(far, icmpProto, []byte{8, 0, 0, 0, 0, 0, 0, 0}) || !in(far, icmpProto, []byte{0, 0, 0, 0, 0, 0, 0, 0}) || in(far, 47, make([]byte, 20)) {
		t.Error("ping")
	}
	if d.leaves(ip4("192.168.1.5", far, tcpProto, ports(1, 2, syn))) || d.leaves(ip4(me, "10.0.99.1", tcpProto, ports(1, 2, syn))) {
		t.Error("let something else out")
	}
	// The services' own ports, and errors about them, go to them.
	if !d.arrives(ip4(far, me, tcpProto, ports(22, firstPort, ack))) ||
		!d.arrives(ip4(far, me, icmpProto, append([]byte{3, 1, 0, 0, 0, 0, 0, 0}, ip4(me, far, tcpProto, ports(lastPort, 22, syn))...))) ||
		d.arrives(ip4(far, "10.8.0.3", tcpProto, ports(22, firstPort, ack))) {
		t.Error("the services' packets")
	}
	for i := 0; i < 2*mostFlows; i++ {
		d.leaves(ip4(me, far, udpProto, ports(uint16(i), 53, 0)))
	}
	if len(d.flows) > mostFlows {
		t.Error("too many kept")
	}
	// Cut off anywhere, a packet does no harm.
	whole := ip4(far, me, icmpProto, append([]byte{3, 1, 0, 0, 0, 0, 0, 0}, ip4(me, far, tcpProto, ports(22, 22, syn))...))
	for i := range whole {
		read(whole[:i])
	}
}

// A connection to this computer doesn't come in either when it is cut in
// parts, or when what follows the packet looks like an answer.
func TestNoConnectionInParts(t *testing.T) {
	d := &device{me: netip.MustParseAddr(me), to: []netip.Prefix{netip.MustParsePrefix("10.40.20.0/24")}, flows: map[flow]time.Time{}}
	const far = "10.40.20.42"
	in := func(part uint16, b, more []byte) bool {
		w := ip4(far, me, tcpProto, b)
		binary.BigEndian.PutUint16(w[6:], part)
		p, ok := read(append(w, more...))
		return ok && d.comesIn(p)
	}
	const first = 0x2000
	syn, ack := ports(5000, 22, 2), ports(5000, 50000, 16)
	if in(first, syn[:8], ack[8:]) || in(first, syn[:13], ack[13:]) || in(0, syn[:8], ack[8:]) {
		t.Error("taken for an answer because of what follows it")
	}
	if in(1, syn[8:], nil) || in(first|1, syn[8:], nil) {
		t.Error("a part with TCP's flags")
	}
	if in(0, syn, ack) || in(first, append(syn, 0, 0, 0, 0), nil) {
		t.Error("a connection to this computer was let in")
	}
	if !in(first, append(ack, 0, 0, 0, 0), nil) || !in(3, make([]byte, 16), nil) || !in(0, ack, []byte{0, 0}) {
		t.Error("an answer was not let in")
	}
	short := ip4(far, me, tcpProto, ack)
	for _, n := range []uint16{0, 19, 41, 65535} {
		binary.BigEndian.PutUint16(short[2:], n)
		if _, ok := read(short); ok {
			t.Error("a packet of another length than it says", n)
		}
	}
}

func TestNameServersOnANetworkHere(t *testing.T) {
	const here = "192.168.1.0/24 10.40.1.0/24 "
	all := []string{"10.40.1.2", "10.40.20.1", "10.40.1.3"}
	for _, x := range []struct {
		w    whole
		all  []string
		here int
	}{{whole{}, all, 2}, {whole{Full: true, Near: true}, all, 2}, {whole{Full: true}, all, 0}, {whole{}, all[:1], 1}, {whole{}, all[1:2], 0}} {
		there, left := reached(x.w, x.all, here)
		if len(left) != x.here || len(there)+len(left) != len(x.all) || slices.Contains(left, "10.40.20.1") {
			t.Errorf("%+v: %v, %v", x.w, there, left)
		}
	}
	if there, left := reached(whole{}, all, ""); len(there) != 3 || left != nil {
		t.Error("left out without a network here")
	}
}

func TestNetworksThere(t *testing.T) {
	got := networksThere([]string{"route_network_1=10.40.20.0", "route_netmask_1=255.255.255.0", "route_network_2=10.40.1.9", "route_netmask_2=255.255.255.0",
		"route_network_3=10.40.3.0", "route_netmask_3=255.0.255.0", "ifconfig_local=10.88.0.2", "ifconfig_netmask=255.255.255.0"})
	if want := []string{"10.40.20.0/24", "10.40.1.0/24", "10.88.0.0/24"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("%v", got)
	}
	// Without a mask, a route of the server's isn't taken for the VPN's own.
	got = networksThere([]string{"route_network_1=10.40.20.0", "route_netmask_1=255.255.255.0", "ifconfig_local=10.88.0.6", "ifconfig_remote=10.88.0.5"})
	if want := []string{"10.40.20.0/24", "10.88.0.6/32"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("%v", got)
	}
}
