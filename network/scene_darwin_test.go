package main

import (
	"os/exec"
	"strings"
	"syscall"
	"testing"
)

// The real table: what is known of the router must not depend on what
// netstat prints to this program.
func TestTheRouterHere(t *testing.T) {
	out, _ := exec.Command("/usr/sbin/netstat", "-rn", "-f", "inet").Output()
	routes, printed := readNetstat(string(out))
	b, err := syscall.RouteRIB(syscall.NET_RT_FLAGS, syscall.RTF_LLINFO)
	if err != nil {
		t.Fatal(err)
	}
	direct := readNeighbours(b)
	for a, h := range printed {
		if direct[a] != h {
			t.Errorf("%v: another address than netstat prints", a)
		}
	}
	kept := services()
	t.Logf("netstat has %d, the table %d, the system's networks %d", len(printed), len(direct), len(kept))
	s := look()
	for _, r := range routes {
		if r.to.Bits() != 0 || !r.gw.IsValid() || tunnelDevice(r.dev) {
			continue
		}
		t.Logf("the table has the router: %v, the system's networks: %v", direct[r.gw] != "", kept[r.gw] != "")
		if h := s.routers[r.gw]; strings.Count(h, ":") != 5 {
			t.Errorf("no hardware address for the router on %s", r.dev)
		} else if kept[r.gw] != "" && kept[r.gw] != h {
			t.Error("the system's networks name another router")
		}
	}
}
