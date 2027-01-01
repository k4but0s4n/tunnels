package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"reflect"
	"strings"
	"testing"
	"time"
)

func pre(s string) netip.Prefix { return netip.MustParsePrefix(s) }

func at(wires []wire, routes ...route) scene {
	routes = append(routes, route{pre("0.0.0.0/0"), netip.MustParseAddr("192.168.1.1"), "en0"})
	return scene{wires, routes, map[netip.Addr]string{netip.MustParseAddr("192.168.1.1"): "a:b:c:1:2:3"}}
}

func TestDecidesWhatToBlock(t *testing.T) {
	home := []wire{{pre("192.168.1.0/24"), "en0"}}
	gw := netip.MustParseAddr("192.168.1.1")
	here := place{"192.168.1.0/24", "a:b:c:1:2:3"}
	fw := []remote{{"vpn.example.com", 1194, false}, {"vpn.example.com", 443, true}}
	hosts := map[string][]string{"vpn.example.com": {"192.0.2.7"}}
	servers := []string{"192.0.2.7:1194/udp", "192.0.2.7:443/tcp"}
	full := guarding{Up: true, Full: true, Near: true, Networks: []string{"10.40.20.0/24"}, Remotes: fw, Server: "192.0.2.7"}
	for _, x := range []struct {
		name string
		g    guarding
		s    scene
		b    blocking
		e    guardEvent
	}{
		{"all is well", full, at(home), blocking{Full: true, Wire: true, Near: []string{"192.168.1.0/24"}, Servers: servers}, guardEvent{}},
		{"routes from the Wi-Fi", full, at(home, route{pre("0.0.0.0/2"), gw, "en0"}, route{pre("10.40.20.0/25"), gw, "en0"},
			// The way to the server, a tunnel's own, and what is on the wire.
			route{pre("192.0.2.7/32"), gw, "en0"}, route{pre("0.0.0.0/1"), gw, "utun5"}, route{pre("192.168.1.0/24"), netip.Addr{}, "en0"}),
			blocking{Full: true, Wire: true, Near: []string{"192.168.1.0/24"}, Servers: servers},
			guardEvent{Claims: []claim{{"0.0.0.0/2", "route"}, {"10.40.20.0/25", "route"}}}},
		{"public addresses said to be local", full, at([]wire{{pre("203.0.113.0/24"), "en0"}}), blocking{Full: true, Wire: true, Servers: servers},
			guardEvent{Claims: []claim{{"203.0.113.0/24", "local"}}}},
		{"nothing near", guarding{Up: true, Full: true, Networks: []string{"192.168.1.0/24"}, Remotes: fw, Server: "192.0.2.7"}, at(home), blocking{Full: true, Servers: servers}, guardEvent{}},
		{"the same addresses", guarding{Networks: []string{"192.168.0.0/16"}}, at(home), blocking{Networks: []string{"192.168.0.0/16"}, Names: []string{"192.168.1.0/24"}}, guardEvent{Asks: []place{here}}},
		{"yes, home", guarding{Networks: []string{"192.168.0.0/16"}, Home: []place{here}}, at(home), blocking{Networks: []string{"192.168.0.0/16"}, Near: []string{"192.168.1.0/24"}}, guardEvent{}},
		{"home, with another router", guarding{Networks: []string{"192.168.0.0/16"}, Home: []place{{"192.168.1.0/24", "9:9:9:9:9:9"}}}, at(home),
			blocking{Networks: []string{"192.168.0.0/16"}, Names: []string{"192.168.1.0/24"}}, guardEvent{Asks: []place{here}}},
		{"no, elsewhere", guarding{Networks: []string{"192.168.0.0/16"}, Away: []place{here}}, at(home),
			blocking{Networks: []string{"192.168.0.0/16"}, Names: []string{"192.168.1.0/24"}}, guardEvent{Away: []place{here}}},
		{"a split tunnel", guarding{Networks: []string{"10.40.20.0/24"}}, at(home, route{pre("8.8.8.0/24"), gw, "en0"}, route{pre("10.0.0.0/8"), gw, "en0"}),
			blocking{Networks: []string{"10.40.20.0/24"}}, guardEvent{Claims: []claim{{"10.0.0.0/8", "route"}}}},
		{"away", guarding{Full: true, Near: true}, at(home), blocking{Full: true, Wire: true, Quiet: true, Near: []string{"192.168.1.0/24"}}, guardEvent{}},
		{"names through the tunnel", guarding{Full: true, Near: true, Up: true, DNS: true}, at(home), blocking{Full: true, Wire: true, Quiet: true, Near: []string{"192.168.1.0/24"}}, guardEvent{}},
	} {
		x.e.Event, x.e.State = "guard", "on"
		b, e := decide(x.g, x.s, hosts, 0)
		if !reflect.DeepEqual(b, x.b) || !reflect.DeepEqual(e, x.e) {
			t.Errorf("%s:\n%+v\n%+v", x.name, b, e)
		}
	}
}

func TestReadsNetstat(t *testing.T) {
	routes, routers := readNetstat(`Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                 en0
0/1                192.168.1.1        UGSc                  en0
128.0/1            10.8.0.2           USc                 utun4
10                 192.168.1.1        UGSc                  en0
10.40.20/25        192.168.1.1        UGSc                  en0
127.0.0.1          127.0.0.1          UH                    lo0
169.254            link#11            UCS                   en0      !
192.168.1          link#11            UCS                   en0      !
192.168.1.1/32     link#11            UCS                   en0      !
192.168.1.1        a:bb:c:dd:e:ff     UHLWIir               en0   1183
17.1.2.3           192.168.1.1        UGHWIig               en0
192.0.2.7          192.168.1.1        UGHS                  en0
`)
	var got []string
	for _, r := range routes {
		if r.gw.IsValid() {
			got = append(got, r.to.String()+" "+r.dev)
		}
	}
	want := []string{"0.0.0.0/0 en0", "0.0.0.0/1 en0", "128.0.0.0/1 utun4", "10.0.0.0/8 en0", "10.40.20.0/25 en0", "127.0.0.1/32 lo0", "192.0.2.7/32 en0"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("%q", got)
	}
	if routers[netip.MustParseAddr("192.168.1.1")] != "a:bb:c:dd:e:ff" {
		t.Error(routers)
	}
}

func TestReadsAddresses(t *testing.T) {
	q := question(7, "vpn.example.com")
	answer := func(code byte, more ...byte) []byte {
		b := append([]byte{}, q...)
		b[2], b[3], b[7] = 0x81, 0x80|code, 2
		return append(b, more...)
	}
	alias := []byte{0xC0, 12, 0, 5, 0, 1, 0, 0, 0, 9, 0, 2, 0xC0, 16}
	a := []byte{0xC0, 16, 0, 1, 0, 1, 0, 0, 0, 9, 0, 4, 192, 0, 2, 9}
	all := answer(0, append(alias, a...)...)
	if got := addresses(all, q); !reflect.DeepEqual(got, []string{"192.0.2.9"}) {
		t.Error(got)
	}
	other := append([]byte{}, all...)
	binary.BigEndian.PutUint16(other, 8)
	if addresses(other, q) != nil || addresses(answer(3), q) != nil || addresses(q, q) != nil {
		t.Error("took what is no answer")
	}
	for i := range all {
		addresses(all[:i], q)
	}
	if question(1, "a..b") != nil || question(1, strings.Repeat("a", 64)) != nil {
		t.Error("asked for no name")
	}
}

func TestPutsAddressesForNames(t *testing.T) {
	p := "client\nremote vpn.example.com 1194 udp\nremote other.example.com 443 tcp-client\n<ca>\nremote vpn.example.com 1\n</ca>\nverb 3"
	want := "client\nremote 192.0.2.7 1194 udp\nremote 192.0.2.8 1194 udp\nremote other.example.com 443 tcp-client\n<ca>\nremote vpn.example.com 1\n</ca>\nverb 3"
	hosts := map[string][]string{"vpn.example.com": {"192.0.2.7", "x\nup /bin/sh", "192.0.2.8"}}
	if got := substitute(p, hosts); got != want {
		t.Error(got)
	}
	if substitute(p, nil) != p {
		t.Error("changed without need")
	}
}

type watching struct {
	t   *testing.T
	cmd *exec.Cmd
	in  io.WriteCloser
	ev  chan guardEvent
}

func beginGuard(t *testing.T) *watching {
	t.Helper()
	c := exec.Command(os.Args[0], "guard")
	in, _ := c.StdinPipe()
	out, _ := c.StdoutPipe()
	c.Stderr = os.Stderr
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	w := &watching{t, c, in, make(chan guardEvent, 64)}
	go func() {
		s := bufio.NewScanner(out)
		for s.Scan() {
			var e guardEvent
			json.Unmarshal(s.Bytes(), &e)
			w.ev <- e
		}
	}()
	t.Cleanup(func() { c.Process.Kill(); c.Wait() })
	return w
}

func (w *watching) tell(g guarding) {
	b, _ := json.Marshal(g)
	w.in.Write(append(b, '\n'))
}

func (w *watching) wait(what string, ok func(guardEvent) bool) {
	w.t.Helper()
	late := time.After(15 * time.Second)
	for {
		select {
		case e := <-w.ev:
			if ok(e) {
				return
			}
			w.t.Logf("meanwhile: %+v", e)
		case <-late:
			w.t.Fatal("never: " + what)
		}
	}
}

func state(s string) func(guardEvent) bool {
	return func(e guardEvent) bool { return e.Event == "guard" && e.State == s }
}

// gets says whether a connection to there can be made.
func gets(to string) bool {
	c, err := net.DialTimeout("tcp4", to, 700*time.Millisecond)
	if err == nil {
		c.Close()
	}
	return err == nil
}

func soon(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(6 * time.Second); time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
		if ok() {
			return
		}
	}
	t.Fatal("never: " + what)
}
