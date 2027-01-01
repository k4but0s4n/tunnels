package main

import (
	"net/netip"
	"reflect"
	"strings"
	"testing"
)

func TestChoosesOnlyWhatIsSafe(t *testing.T) {
	here := []netip.Prefix{netip.MustParsePrefix("10.0.1.0/24")}
	take, out := choose([]string{
		"10.0.20.0/24", "10.0.20.0/24", "10.0.1.0/24", "10.0.1.64/26", "10.0.0.0/8", "0.0.0.0/0", "0.0.0.0/1", "8.8.8.0/24",
		"127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/4", "192.0.0.0/8", "10.0.20.1/24", "fd00::/8", "nonsense", "192.168.7.0/24",
	}, netip.MustParseAddr("192.168.7.1"), here)
	var got []string
	for _, p := range take {
		got = append(got, p.String())
	}
	if want := []string{"10.0.20.0/24", "10.0.0.0/8"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("took %v", got)
	}
	why := map[string]string{}
	for _, l := range out {
		why[l.Network] = l.Why
	}
	want := map[string]string{"10.0.1.0/24": "here", "10.0.1.64/26": "here", "192.168.7.0/24": "server", "0.0.0.0/0": "public", "0.0.0.0/1": "public",
		"8.8.8.0/24": "public", "127.0.0.0/8": "public", "169.254.0.0/16": "public", "224.0.0.0/4": "public", "192.0.0.0/8": "public", "fd00::/8": "public"}
	if !reflect.DeepEqual(why, want) {
		t.Fatalf("%v", why)
	}
}

// Refused before any device is made.
func TestRefusesOddRequests(t *testing.T) {
	for _, s := range []string{
		"", "{}\n", "nonsense\n", `{"ip":"8.8.8.8","mtu":1500}` + "\n", `{"ip":"10.8.0.2;id","mtu":1500}` + "\n", `{"ip":"10.8.0.2","mtu":1}` + "\n",
		`{"ip":"fd00::1","mtu":1500}` + "\n", `{"ip":"10.8.0.2","mtu":1500}`, strings.Repeat(" ", 20<<10) + "\n",
		`{"ip":"10.8.0.2","mtu":1500,"networks":[` + strings.Repeat(`"10.0.0.0/8",`, 64) + `"10.0.0.0/8"]}` + "\n",
	} {
		if _, _, err := serve(strings.NewReader(s)); err != errAsk {
			t.Errorf("%.60q: %v", s, err)
		}
	}
}
