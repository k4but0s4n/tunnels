package main

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

func newToken() string {
	b := make([]byte, tokenSize)
	rand.Read(b)
	return base64.StdEncoding.EncodeToString(b)
}

func (a *app) invite(token string, seconds int) {
	a.t.Helper()
	a.send(fmt.Sprintf(`{"command":"invite","token":%q,"seconds":%d}`, token, seconds))
	a.next("invited")
}

func (a *app) answer(request uint64, approve bool, ports ...int) {
	p, _ := json.Marshal(ports)
	if len(ports) == 0 {
		p = []byte("null")
	}
	a.send(fmt.Sprintf(`{"command":"answer","request":%d,"approve":%v,"name":"My Mac","ports":%s}`, request, approve, p))
}

func message(token string) string {
	return fmt.Sprintf(`{"version":1,"token":%q,"name":"omarchy","system":"linux","services":[{"name":"SSH","host":"127.0.0.1","port":22}]}`, token)
}

// guest is a computer that pairs.
type guest struct {
	t    *testing.T
	conn *ssh.Client
	in   io.WriteCloser
	out  *bufio.Reader
}

func (a *app) guest(k ssh.Signer) *guest {
	a.t.Helper()
	c, err := a.dial(pairUser, ssh.PublicKeys(k))
	if err != nil {
		a.t.Fatal(err)
	}
	a.t.Cleanup(func() { c.Close() })
	s, err := c.NewSession()
	if err != nil {
		a.t.Fatal(err)
	}
	in, _ := s.StdinPipe()
	out, _ := s.StdoutPipe()
	if err := s.Start(pairCommand); err != nil {
		a.t.Fatal(err)
	}
	return &guest{a.t, c, in, bufio.NewReader(out)}
}

func (g *guest) say(line string) { io.WriteString(g.in, line+"\n") }

func (g *guest) hear() pairReply {
	g.t.Helper()
	line, err := g.out.ReadBytes('\n')
	if err != nil {
		return pairReply{Status: "nothing"}
	}
	var r pairReply
	if err := json.Unmarshal(line, &r); err != nil {
		g.t.Fatal(err)
	}
	return r
}

func (g *guest) expect(status, reason string) pairReply {
	g.t.Helper()
	r := g.hear()
	if r.Status != status || r.Reason != reason {
		g.t.Fatalf("got %+v, want %s %s", r, status, reason)
	}
	return r
}

func TestPairing(t *testing.T) {
	k, pub, _ := newKey(t)
	a := ready(t, quick())
	token := newToken()
	a.invite(token, 60)
	g := a.guest(k)
	g.say(message(token))
	if e := a.next("invitation-closed"); e.Reason != "used" {
		t.Fatalf("%+v", e)
	}
	e := a.next("pairing")
	if e.Key != pub || e.Fingerprint != ssh.FingerprintSHA256(k.PublicKey()) || e.Name != "omarchy" || e.System != "linux" ||
		len(e.Services) != 1 || e.Services[0] != (service{"SSH", "127.0.0.1", 22}) {
		t.Fatalf("%+v", e)
	}
	g.expect("waiting", "")
	// Not approved yet: the key opens nothing.
	if _, err := a.dial(connectUser, ssh.PublicKeys(k)); err == nil {
		t.Fatal("logged in before the owner's answer")
	}
	a.next("refused")
	a.send(devicesLine(pub))
	a.next("devices")
	a.answer(e.Request, true, 2223)
	r := g.expect("approved", "")
	if r.Name != "My Mac" || len(r.Ports) != 1 || r.Ports[0] != 2223 {
		t.Fatalf("%+v", r)
	}
	a.quiet(50 * time.Millisecond) // not before the other side has saved it
	g.say("saved")
	if p := a.next("paired"); p.Request != e.Request {
		t.Fatalf("%+v", p)
	}
	g.expect("done", "")
	a.connect(k)
	a.next("connected")
}

func TestPairingNeedsAnOpenInvitation(t *testing.T) {
	k, _, _ := newKey(t)
	known, knownPub, _ := newKey(t)
	a := ready(t, quick(), knownPub)
	no := func(what string, s ssh.Signer) {
		t.Helper()
		if _, err := a.dial(pairUser, ssh.PublicKeys(s)); err == nil {
			t.Fatal(what, "got in")
		}
		a.next("refused")
	}
	no("without an invitation", k)
	a.invite(newToken(), 60)
	no("a paired key", known)
	a.send(`{"command":"uninvite"}`)
	if e := a.next("invitation-closed"); e.Reason != "cancelled" {
		t.Fatalf("%+v", e)
	}
	no("after it was cancelled", k)
	a.invite(newToken(), 1)
	if e := a.next("invitation-closed"); e.Reason != "expired" {
		t.Fatalf("%+v", e)
	}
	no("after it expired", k)
}

func TestATokenWorksOnce(t *testing.T) {
	k1, _, _ := newKey(t)
	k2, _, _ := newKey(t)
	a := ready(t, quick())
	token := newToken()
	a.invite(token, 60)
	// Both are in before either one shows the token.
	g1, g2 := a.guest(k1), a.guest(k2)
	g1.say(message(token))
	a.next("invitation-closed")
	first := a.next("pairing")
	g1.expect("waiting", "")
	g2.say(message(token))
	g2.expect("refused", "invitation")
	if e := a.next("refused"); e.Reason != "wrong-token" {
		t.Fatalf("%+v", e)
	}
	a.answer(first.Request, false)
	a.next("pairing-ended")
	g1.expect("refused", "owner")
	// A refusal does not open it again.
	if _, err := a.dial(pairUser, ssh.PublicKeys(k1)); err == nil {
		t.Fatal("the token came back")
	}
}

func TestManyComputersWithTheTokenAtOnce(t *testing.T) {
	a := ready(t, quick())
	token := newToken()
	a.invite(token, 60)
	var all []*guest
	for range standardLimits.pairAtOnce {
		k, _, _ := newKey(t)
		all = append(all, a.guest(k))
	}
	for _, g := range all {
		go g.say(message(token))
	}
	waiting := 0
	for _, g := range all {
		if g.hear().Status == "waiting" {
			waiting++
		}
	}
	if waiting != 1 {
		t.Fatal(waiting, "used one token")
	}
}

func TestWrongTokensCloseTheInvitation(t *testing.T) {
	a := ready(t, quick())
	token := newToken()
	a.invite(token, 60)
	for i := range standardLimits.tokenTries {
		k, _, _ := newKey(t)
		g := a.guest(k)
		g.say(message(newToken()))
		g.expect("refused", "invitation")
		if i == standardLimits.tokenTries-1 {
			if e := a.next("invitation-closed"); e.Reason != "too-many-tries" {
				t.Fatalf("%+v", e)
			}
		}
		a.next("refused")
	}
	k, _, _ := newKey(t)
	if _, err := a.dial(pairUser, ssh.PublicKeys(k)); err == nil {
		t.Fatal("still open")
	}
}

func TestStrangePairingMessages(t *testing.T) {
	token := newToken()
	ok := message(token)
	many := strings.Repeat(`{"name":"a","host":"h","port":1},`, maxServices+1)
	for name, m := range map[string]string{
		"not JSON":         "hello",
		"empty":            "",
		"too long":         strings.Repeat("x", 3*maxPairLine),
		"unknown field":    strings.Replace(ok, `"version"`, `"admin":true,"version"`, 1),
		"other version":    strings.Replace(ok, `"version":1`, `"version":2`, 1),
		"no name":          strings.Replace(ok, "omarchy", "", 1),
		"escape sequence":  strings.Replace(ok, "omarchy", `\u001b[2J`, 1),
		"right to left":    strings.Replace(ok, "omarchy", `a\u202eb`, 1),
		"new line":         strings.Replace(ok, "omarchy", `a\nb`, 1),
		"long name":        strings.Replace(ok, "omarchy", strings.Repeat("a", 65), 1),
		"other system":     strings.Replace(ok, "linux", "<b>", 1),
		"bad host":         strings.Replace(ok, "127.0.0.1", "a b", 1),
		"option as a host": strings.Replace(ok, "127.0.0.1", "-oProxyCommand", 1),
		"port 0":           strings.Replace(ok, "22}", "0}", 1),
		"too many":         strings.Replace(ok, `[{"name":"SSH","host":"127.0.0.1","port":22}]`, "["+many[:len(many)-1]+"]", 1),
	} {
		t.Run(name, func(t *testing.T) {
			k, _, _ := newKey(t)
			a := ready(t, quick())
			a.invite(token, 60)
			g := a.guest(k)
			go g.say(m)
			g.expect("refused", "not-understood")
			if e := a.next("refused"); e.Reason != "bad-message" {
				t.Fatalf("%+v", e)
			}
			// It did not use the invitation up.
			k2, _, _ := newKey(t)
			g = a.guest(k2)
			g.say(ok)
			g.expect("waiting", "")
		})
	}
}

func TestAPairingLoginCanDoNothingElse(t *testing.T) {
	k, _, _ := newKey(t)
	a := ready(t, quick())
	a.invite(newToken(), 60)
	login := func() *ssh.Client {
		c, err := a.dial(pairUser, ssh.PublicKeys(k))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		return c
	}
	c := login()
	for _, kind := range []string{"direct-tcpip", "direct-streamlocal@openssh.com", "x11", "forwarded-tcpip"} {
		if _, _, err := c.OpenChannel(kind, nil); err == nil {
			t.Error("channel opened:", kind)
		}
	}
	if ok, _, _ := c.SendRequest("tcpip-forward", true, ssh.Marshal(struct {
		Host string
		Port uint32
	}{"127.0.0.1", 2223})); ok {
		t.Error("it opened a port")
	}
	s, err := c.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	if s.RequestPty("xterm", 80, 24, nil) == nil || s.Setenv("A", "b") == nil || s.RequestSubsystem("sftp") == nil || s.Shell() == nil {
		t.Error("a terminal, a variable, sftp or a shell was allowed")
	}
	c = login()
	s, _ = c.NewSession()
	if s.Start("id") == nil {
		t.Error("a command was allowed")
	}
	// One session is all it gets.
	g := a.guest(k)
	if _, err := g.conn.NewSession(); err == nil {
		t.Error("a second session")
	}
}

func TestPairingLoginsAreLimited(t *testing.T) {
	k, _, _ := newKey(t)
	a := ready(t, quick())
	token := newToken()
	a.invite(token, 60)
	for range standardLimits.pairAtOnce {
		a.guest(k)
	}
	c, err := a.dial(pairUser, ssh.PublicKeys(k))
	if err == nil {
		defer c.Close()
		if _, err := c.NewSession(); err == nil {
			t.Fatal("no limit")
		}
	}
	if e := a.next("refused"); e.Reason != "busy" {
		t.Fatalf("%+v", e)
	}
	// Those that say nothing are closed, and make room.
	time.Sleep(quick().loginTime + 200*time.Millisecond)
	g := a.guest(k)
	g.say(message(token))
	g.expect("waiting", "")
}

// While one computer waits for the owner, others can still come and go.
func (a *app) waiting(k ssh.Signer) (*guest, event) {
	a.t.Helper()
	token := newToken()
	a.invite(token, 60)
	g := a.guest(k)
	g.say(message(token))
	a.next("invitation-closed")
	e := a.next("pairing")
	g.expect("waiting", "")
	return g, e
}

func TestPairingThatDoesNotFinish(t *testing.T) {
	k, pub, _ := newKey(t)
	for name, c := range map[string]struct {
		do     func(*app, *guest, event)
		reason string
	}{
		"it hangs up while waiting": {func(a *app, g *guest, e event) { g.conn.Close() }, "left"},
		"it hangs up when approved": {func(a *app, g *guest, e event) {
			a.send(devicesLine(pub))
			a.next("devices")
			a.answer(e.Request, true, 2223)
			g.expect("approved", "")
			g.conn.Close()
		}, "left"},
		"it says something else": {func(a *app, g *guest, e event) {
			a.send(devicesLine(pub))
			a.next("devices")
			a.answer(e.Request, true, 2223)
			g.expect("approved", "")
			g.say("no")
			g.expect("nothing", "")
		}, "left"},
		"the owner cancels": {func(a *app, g *guest, e event) { a.send(`{"command":"uninvite"}`); g.expect("refused", "owner") }, "cancelled"},
		"the owner invites again": {func(a *app, g *guest, e event) {
			a.send(fmt.Sprintf(`{"command":"invite","token":%q,"seconds":9}`, newToken()))
			g.expect("refused", "owner")
		}, "replaced"},
		"it takes too long": {func(a *app, g *guest, e event) { g.expect("nothing", "") }, "left"},
	} {
		t.Run(name, func(t *testing.T) {
			lim := quick()
			lim.pairAtMost = 2 * time.Second
			a := ready(t, lim)
			a.t = t
			g, e := a.waiting(k)
			g.t = t
			c.do(a, g, e)
			if d := a.next("pairing-ended"); d.Request != e.Request || d.Reason != c.reason {
				t.Fatalf("%+v", d)
			}
		})
	}
}

func TestApprovingAKeyThatIsNotOnTheListIsAnError(t *testing.T) {
	k, _, _ := newKey(t)
	a := ready(t, quick())
	g, e := a.waiting(k)
	a.answer(e.Request+1, true) // another request: ignored
	a.quiet(50 * time.Millisecond)
	a.answer(e.Request, true, 2223)
	a.next("failed")
	if g.hear().Status == "approved" {
		t.Fatal("approved all the same")
	}
}

func TestInvitationsAreChecked(t *testing.T) {
	for _, line := range []string{
		`{"command":"invite","token":"AAAA","seconds":60}`,
		`{"command":"invite","seconds":60}`,
		fmt.Sprintf(`{"command":"invite","token":%q,"seconds":601}`, newToken()),
		fmt.Sprintf(`{"command":"invite","token":%q}`, newToken()),
	} {
		a := ready(t, quick())
		a.send(line)
		if e := a.next("failed"); e.Reason != "bad-command" {
			t.Fatalf("%+v", e)
		}
	}
}

func TestPairingWithRealSSH(t *testing.T) {
	if _, err := exec.LookPath("ssh"); err != nil {
		t.Skip("no ssh here")
	}
	_, pub, key := newKey(t)
	a := ready(t, quick())
	token := newToken()
	a.invite(token, 60)
	dir := t.TempDir()
	b, _ := ssh.MarshalPrivateKey(key, "")
	id, known := filepath.Join(dir, "id"), filepath.Join(dir, "known")
	os.WriteFile(id, pem.EncodeToMemory(b), 0o600)
	os.WriteFile(known, append([]byte("m "), ssh.MarshalAuthorizedKey(a.host)...), 0o600)
	_, port, _ := net.SplitHostPort(a.addr)
	c := exec.Command("ssh", "-F", "none", "-T", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
		"-o", "HostKeyAlias=m", "-o", "UserKnownHostsFile="+known, "-i", id, "-p", port, "-l", pairUser, "127.0.0.1", pairCommand)
	in, _ := c.StdinPipe()
	out, _ := c.StdoutPipe()
	var said bytes.Buffer
	c.Stderr = &said
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	defer c.Process.Kill()
	g := &guest{t: t, in: in, out: bufio.NewReader(out)}
	g.say(message(token))
	a.next("invitation-closed")
	e := a.next("pairing")
	g.expect("waiting", "")
	a.send(devicesLine(pub))
	a.next("devices")
	a.answer(e.Request, true, 2223)
	g.expect("approved", "")
	g.say("saved")
	a.next("paired")
	g.expect("done", "")
	in.Close()
	c.Wait()
	if strings.Contains(said.String(), token) {
		t.Fatal("the token was printed")
	}
}

func FuzzPairRequest(f *testing.F) {
	f.Add([]byte(message(newToken()) + "\n"))
	f.Fuzz(func(t *testing.T, b []byte) {
		m, err := readPairRequest(bufio.NewReaderSize(bytes.NewReader(b), maxPairLine))
		if err != nil {
			return
		}
		for _, s := range []string{m.Name, m.System} {
			if strings.ContainsAny(s, "\x00\x1b\n\r\u202e") {
				t.Fatalf("%q", s)
			}
		}
	})
}
