package main

import (
	"bufio"
	"encoding/json"
	"net/netip"
	"reflect"
	"strings"
	"testing"
)

func TestChoosesOnlyWhatIsSafe(t *testing.T) {
	here := []netip.Prefix{netip.MustParsePrefix("10.40.1.0/24")}
	take, out := choose([]string{
		"10.40.20.0/24", "10.40.20.0/24", "10.40.1.0/24", "10.40.1.64/26", "10.0.0.0/8", "0.0.0.0/0", "0.0.0.0/1", "8.8.8.0/24",
		"127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/4", "192.0.0.0/8", "10.40.20.1/24", "fd00::/8", "nonsense", "192.168.7.0/24",
	}, []string{"9.9.9.0/24", "1.1.1.1/32", "10.40.1.7/32", "0.0.0.0/0", "0.0.0.0/1", "126.0.0.0/7", "240.0.0.0/8", "10.40.20.0/24"}, here)
	var got []string
	for _, p := range take {
		got = append(got, p.String())
	}
	if want := []string{"10.40.20.0/24", "10.0.0.0/8", "192.168.7.0/24", "9.9.9.0/24", "1.1.1.1/32"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("took %v", got)
	}
	why := map[string]string{}
	for _, l := range out {
		why[l.Network] = l.Why
	}
	want := map[string]string{"10.40.1.0/24": "here", "10.40.1.64/26": "here", "10.40.1.7/32": "here", "126.0.0.0/7": "public", "240.0.0.0/8": "public", "0.0.0.0/0": "public", "0.0.0.0/1": "public",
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
		`{"ip":"10.8.0.2","mtu":1500,"dns":{"servers":[]}}` + "\n", `{"ip":"10.8.0.2","mtu":1500,"dns":{"servers":["127.0.0.1"]}}` + "\n",
		`{"ip":"10.8.0.2","mtu":1500,"dns":{"servers":["10.0.0.1"],"domains":["a b"]}}` + "\n",
		`{"ip":"10.8.0.2","mtu":1500,"dns":{"servers":["10.0.0.1"],"domains":["home\nset State:/x"]}}` + "\n",
	} {
		var back undo
		q, err := read(bufio.NewReader(strings.NewReader(s)))
		if err == nil {
			_, _, err = serve(q, &back)
		}
		if err != errAsk || len(back.all) != 0 {
			t.Errorf("%.60q: %v", s, err)
		}
	}
}

func TestEverythingInHalves(t *testing.T) {
	here := []netip.Prefix{netip.MustParsePrefix("192.168.1.0/24"), netip.MustParsePrefix("192.168.1.0/24"), netip.MustParsePrefix("10.1.2.3/32")}
	text := func(all []netip.Prefix) string {
		var s []string
		for _, p := range all {
			s = append(s, p.String())
		}
		return strings.Join(s, " ")
	}
	if got := text(everything(here, true)); got != "0.0.0.0/1 128.0.0.0/1" {
		t.Error(got)
	}
	if got := text(everything(here, false)); got != "0.0.0.0/1 128.0.0.0/1 192.168.1.0/25 192.168.1.128/25" {
		t.Error(got)
	}
}

func TestBlocksOnlyWhatIsAsked(t *testing.T) {
	for _, s := range []string{
		`{}`, `{"networks":["nonsense"]}`, `{"networks":["10.0.0.0/8; pass out all"]}`, `{"networks":["0.0.0.0/0"]}`, `{"networks":["10.1.2.3/8"]}`,
		`{"full":true,"near":["8.8.8.0/24"]}`, `{"full":true,"near":["0.0.0.0/1"]}`, `{"full":true,"names":["9.0.0.0/8"]}`,
		`{"full":true,"ask":53}`, `{"full":true,"ask":70000}`, `{"full":true,"servers":["192.0.2.7"]}`, `{"full":true,"servers":["192.0.2.7:0/udp"]}`,
		`{"full":true,"servers":["192.0.2.7:1/any"]}`, `{"full":true,"servers":["[::1]:1/udp"]}`, `{"full":true,"servers":["127.0.0.1:1/udp"]}`,
	} {
		var b block
		if err := json.Unmarshal([]byte(s), &b); err != nil {
			t.Fatal(s, err)
		}
		if _, err := b.checked(); err == nil {
			t.Error("taken:", s)
		}
	}
	w, err := block{Full: true, Near: []string{"192.168.1.0/24"}, Servers: []string{"192.0.2.7:1194/udp"}, Ask: 50000, Wire: true, Quiet: true}.checked()
	if err != nil {
		t.Fatal(err)
	}
	r := w.pfRules("m")
	for _, want := range []string{"table <near> const { 192.168.1.0/24 }\n", "pass out on lo0 all no state tag m\n", "pass out on utun63 all no state tag m\n",
		"pass out inet proto udp from any to 192.0.2.7 port = 1194 no state tag m\n", "pass out inet proto udp from any port = 50000 to any port = 53 no state tag m\n",
		"pass out inet from any to <near> no state tag m\n"} {
		if !strings.Contains(r, want) {
			t.Errorf("without %q", want)
		}
	}
	// What is near comes after the names, or they could be asked there.
	quiet := strings.Index(r, "block drop out quick proto { udp tcp } from any to any port = 53 ! tagged m\n")
	if quiet < strings.Index(r, "50000") || quiet > strings.Index(r, "to <near>") || quiet > strings.Index(r, "fe80::/10") {
		t.Error("names:", r)
	}
	if !strings.HasSuffix(r, "\nblock drop out quick all ! tagged m\n") || strings.Contains(r, "<names>") {
		t.Error(r)
	}
	// A split tunnel leaves all other traffic to the person's own rules.
	w, err = block{Networks: []string{"10.40.20.0/24"}, Wire: true, Names: []string{"10.40.20.0/24"}}.checked()
	if err != nil {
		t.Fatal(err)
	}
	r = w.pfRules("m")
	if !strings.HasSuffix(r, "\nblock drop out quick inet from any to <networks> ! tagged m\n") || !strings.Contains(r, "on lo0 inet from any to <networks> ") || strings.Contains(r, "inet6") {
		t.Error(r)
	}
}
