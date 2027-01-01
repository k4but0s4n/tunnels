package main

import (
	"net"
	"os"
	"os/exec"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

// What would leave outside the tunnel is stopped, with a real firewall:
// TUNNELS_DEVICE_SOCKET is where tunnels-device answers, and sudo asks
// nothing. 1.1.1.1 stands for the internet: it answers on two ports, and
// knows its own name.
func TestWholeNetworkBlocksOutside(t *testing.T) {
	socket := os.Getenv("TUNNELS_DEVICE_SOCKET")
	if socket == "" {
		t.Skip("only with TUNNELS_DEVICE_SOCKET")
	}
	const net1, port80, port443 = "1.1.1.0/24", "1.1.1.1:80", "1.1.1.1:443"
	root := func(args ...string) string {
		out, err := exec.Command("sudo", append([]string{"-n"}, args...)...).CombinedOutput()
		if err != nil {
			t.Logf("%q: %v %s", args, err, out)
		}
		return string(out)
	}
	s := look()
	gw := ""
	for _, r := range s.routes {
		if r.to.Bits() == 0 && r.gw.IsValid() {
			gw = r.gw.String()
			break
		}
	}
	add, del := []string{"/sbin/ip", "route", "add", net1, "via", gw}, []string{"/sbin/ip", "route", "del", net1}
	rules := func() int { return strings.Count(root("/usr/sbin/nft", "list", "tables"), "tunnels") }
	if runtime.GOOS == "darwin" {
		add, del = []string{"/sbin/route", "-n", "add", "-net", net1, gw}, []string{"/sbin/route", "-n", "delete", "-net", net1, gw}
		rules = func() int {
			n := 0
			for _, a := range strings.Fields(root("/sbin/pfctl", "-a", "com.apple", "-s", "Anchors")) {
				if strings.Contains(a, "tunnels") && strings.Contains(root("/sbin/pfctl", "-a", a, "-s", "rules"), "block") {
					n++
				}
			}
			return n
		}
	}
	if !gets(port80) || !gets(port443) || rules() != 0 {
		t.Fatal("no internet to begin with, or blocked already")
	}
	open := func() bool { return gets(port80) }
	shut := func(when string) {
		t.Helper()
		if gets(port80) {
			t.Fatal("left outside the tunnel: " + when)
		}
	}
	// A connection that began before doesn't go on.
	old, err := net.Dial("tcp4", port80)
	if err != nil {
		t.Fatal(err)
	}
	defer old.Close()

	w := beginGuard(t)
	full := guarding{Socket: socket, Full: true, Near: true, Up: true, Server: outside, Networks: []string{"10.8.0.0/24"}, Remotes: []remote{{"one.one.one.one", 443, true}}}
	w.tell(full)
	w.wait("on", state("on"))
	shut("at first")
	old.Write([]byte("GET / HTTP/1.0\r\n\r\n"))
	old.SetReadDeadline(time.Now().Add(time.Second))
	if n, _ := old.Read(make([]byte, 100)); n > 0 {
		t.Error("an old connection goes on")
	}

	// The tunnel itself goes on, with everything in it.
	c := begin(t, "ok")
	c.wait(isUp)
	c.tell(order{Whole: &whole{Socket: socket, Full: true, Near: true}})
	c.wait(event{Event: "whole", State: "on", Networks: []string{"0.0.0.0/0"}})
	if !gets(server + ":9200") {
		t.Error("nothing goes through the tunnel")
	}
	// A hostile Wi-Fi.
	root(add...)
	defer root(del...)
	w.wait("the route was seen", func(e guardEvent) bool { return slices.Contains(e.Claims, claim{net1, "route"}) })
	if d := dev(t, "1.1.1.1"); strings.Contains(d, "tun") {
		t.Fatal("the route does not count:", d)
	}
	shut("with a route from the Wi-Fi")
	root(del...)
	w.wait("the route went", func(e guardEvent) bool { return state("on")(e) && len(e.Claims) == 0 })
	c.tell(order{Whole: &whole{}})
	c.wait(event{Event: "whole", State: "off"})
	shut("without the tunnel")

	// Away, it finds the server's new address, and only the VPN may go there.
	full.Up = false
	w.tell(full)
	w.wait("the address", func(e guardEvent) bool { return slices.Contains(e.Hosts["one.one.one.one"], "1.1.1.1") })
	soon(t, "the way to the server", func() bool { return gets(port443) })
	shut("while the tunnel is away")
	if a, err := net.LookupHost("example.com"); err == nil {
		t.Error("another program may ask for names:", a)
	}

	// Paused, and not.
	full.Off = true
	w.tell(full)
	w.wait("off", state("off"))
	soon(t, "the internet while paused", open)
	full.Off, full.Up = false, true
	w.tell(full)
	w.wait("on again", state("on"))
	shut("after the pause")

	// A split tunnel keeps only its own networks.
	w.tell(guarding{Socket: socket, Networks: []string{"10.77.0.0/16"}})
	soon(t, "the internet beside a split tunnel", open)
	w.tell(guarding{Socket: socket, Networks: []string{"10.77.0.0/16", net1}})
	soon(t, "a network of the split tunnel", func() bool { return !open() })
	w.tell(full)
	soon(t, "all of it again", func() bool { return !gets("1.0.0.1:80") && !open() })
	time.Sleep(time.Second)

	// The program that holds it is killed: nothing stays behind, and it is
	// held again.
	pids := strings.Fields(root("pgrep", "-f", "^"+os.Getenv("TUNNELS_DEVICE_NAME")+" [0-9]+$"))
	if len(pids) == 0 {
		t.Fatal("no tunnels-device")
	}
	root(append([]string{"kill", "-9"}, pids...)...)
	time.Sleep(1500 * time.Millisecond)
	shut("after tunnels-device was killed")
	if n := rules(); n != 1 {
		t.Errorf("%d blocks", n)
	}
	// Both are, and the computer is as it was.
	pids = strings.Fields(root("pgrep", "-f", "^"+os.Getenv("TUNNELS_DEVICE_NAME")+" [0-9]+$"))
	root(append([]string{"kill", "-9", strconv.Itoa(w.cmd.Process.Pid)}, pids...)...)
	soon(t, "the internet after both were killed", open)
	// Only Tunnels.
	w = beginGuard(t)
	w.tell(full)
	w.wait("on", state("on"))
	shut("once more")
	w.cmd.Process.Kill()
	soon(t, "the internet after Tunnels was killed", open)
	soon(t, "nothing left", func() bool { return rules() == 0 })
}
