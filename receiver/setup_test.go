package main

import (
	"bufio"
	"encoding/base64"
	"fmt"
	"io"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// begun is a computer that is connected and said what it offers.
func begun(t *testing.T, lim limits, setup bool) (*app, *ssh.Client, io.Writer, *bufio.Reader, uint64) {
	k, pub, _ := newKey(t)
	line := startLine(newSeed(), freePort(t), pub)
	if setup {
		line = strings.Replace(line, `"version":1,`, `"version":1,"setup":true,`, 1)
	}
	a := begin(t, lim, line)
	e := a.next("listening")
	a.host, _, _, _, _ = ssh.ParseAuthorizedKey([]byte(e.HostKey))
	a.addr = e.Address
	c := a.connect(k)
	n := a.next("connected").Session
	s, err := c.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	in, _ := s.StdinPipe()
	out, _ := s.StdoutPipe()
	if err := s.Start(coded(`{"version":1,"services":[]}`)); err != nil {
		t.Fatal(err)
	}
	a.next("offer")
	return a, c, in, bufio.NewReader(out), n
}

func part(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

func TestSetupGoesBothWays(t *testing.T) {
	a, _, in, out, n := begun(t, quick(), true)
	if l, _ := out.ReadString('\n'); l != `{"services":[],"setup":1}`+"\n" {
		t.Errorf("got %q", l)
	}
	fmt.Fprintf(in, `{"setup":%q}`+"\n", part("hello"))
	if e := a.next("setup"); e.Data != part("hello") || e.Session != n || e.Device != "device-1" {
		t.Errorf("%+v", e)
	}
	a.send(fmt.Sprintf(`{"command":"setup","session":%d,"data":%q}`, n+7, part("another session")))
	a.send(fmt.Sprintf(`{"command":"setup","session":%d,"data":%q}`, n, part("and back")))
	a.next("setup-next")
	a.next("setup-next")
	if l, _ := out.ReadString('\n'); l != fmt.Sprintf(`{"setup":%q}`+"\n", part("and back")) {
		t.Errorf("got %q", l)
	}
}

// An app that never said it can is not told anything, and neither is the
// other computer.
func TestSetupIsOffUnlessAsked(t *testing.T) {
	a, _, in, out, _ := begun(t, quick(), false)
	if l, _ := out.ReadString('\n'); l != `{"services":[]}`+"\n" {
		t.Errorf("got %q", l)
	}
	fmt.Fprintf(in, `{"setup":%q}`+"\n", part("hello"))
	a.quiet(200 * time.Millisecond)
}

func TestStrangeSetupEndsTheSession(t *testing.T) {
	for _, bad := range []string{"x\n", "{}\n", `{"setup":""}` + "\n", `{"setup":"a"}` + "\n", `{"setup":"YQ==","x":1}` + "\n",
		`{"setup":"YQ=="}{"setup":"YQ=="}` + "\n", `{"setup":"` + strings.Repeat("YWFh", maxSetupPart/4+1) + `"}` + "\n", strings.Repeat("a", 3*maxSetupLine)} {
		a, _, in, _, _ := begun(t, quick(), true)
		go io.WriteString(in, bad)
		if e := a.next("disconnected"); e.Reason != "bad-message" {
			t.Errorf("%.40q: %+v", bad, e)
		}
	}
}

func TestSetupCannotFloodTheApp(t *testing.T) {
	lim := quick()
	lim.setupBytes = 64
	a, _, in, _, _ := begun(t, lim, true)
	go func() {
		for range 100 {
			if _, err := fmt.Fprintf(in, `{"setup":%q}`+"\n", part("twelve bytes")); err != nil {
				return
			}
		}
	}()
	for range 4 {
		a.next("setup")
	}
	if e := a.next("disconnected"); e.Reason != "too-many-requests" {
		t.Errorf("%+v", e)
	}
}

func TestStrangeSetupFromTheAppIsRefused(t *testing.T) {
	a, _, _, _, n := begun(t, quick(), true)
	a.send(fmt.Sprintf(`{"command":"setup","session":%d,"data":"no"}`, n))
	for e := range a.events {
		if e.Event == "failed" && e.Reason == "bad-command" {
			return
		}
	}
	t.Error("accepted")
}
