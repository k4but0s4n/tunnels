package main

import (
	"bufio"
	"bytes"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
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
	"sync"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

func quick() limits {
	l := standardLimits
	l.loginTime, l.slowDown = time.Second, 300*time.Millisecond
	l.aliveEvery, l.takeover = 200*time.Millisecond, 300*time.Millisecond
	l.refusedEvery = 0
	l.openTime, l.greetingTime = time.Second, 300*time.Millisecond
	return l
}

// app stands in for the Tunnels app.
type app struct {
	t      *testing.T
	in     *io.PipeWriter
	events chan event
	code   chan int
	host   ssh.PublicKey
	addr   string
}

func freePort(t *testing.T) string {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().String()
}

func begin(t *testing.T, lim limits, line string) *app {
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	a := &app{t: t, in: inW, events: make(chan event, 1000), code: make(chan int, 1)}
	go func() {
		a.code <- run(inR, outW, lim, nil)
		outW.Close()
	}()
	go func() {
		d := json.NewDecoder(outR)
		for {
			var e event
			if d.Decode(&e) != nil {
				close(a.events)
				return
			}
			a.events <- e
		}
	}()
	t.Cleanup(func() { inW.Close() })
	go a.send(line) // a refused line is not read to its end
	return a
}

func (a *app) send(line string) { io.WriteString(a.in, line+"\n") }

func (a *app) next(kind string) event {
	a.t.Helper()
	select {
	case e := <-a.events:
		if e.Event != kind {
			a.t.Fatalf("got %+v, want %q", e, kind)
		}
		return e
	case <-time.After(5 * time.Second):
		a.t.Fatalf("no %q event", kind)
	}
	return event{}
}

func (a *app) quiet(d time.Duration) {
	a.t.Helper()
	select {
	case e := <-a.events:
		a.t.Fatalf("unexpected event %+v", e)
	case <-time.After(d):
	}
}

func (a *app) exit() int {
	a.t.Helper()
	select {
	case c := <-a.code:
		return c
	case <-time.After(5 * time.Second):
		a.t.Fatal("still running")
	}
	return -1
}

func newKey(t *testing.T) (ssh.Signer, string, ed25519.PrivateKey) {
	_, k, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	s, err := ssh.NewSignerFromKey(k)
	if err != nil {
		t.Fatal(err)
	}
	return s, strings.TrimSpace(string(ssh.MarshalAuthorizedKey(s.PublicKey()))), k
}

func startLine(seed []byte, addr string, keys ...string) string {
	var ds []string
	for i, k := range keys {
		ds = append(ds, fmt.Sprintf(`{"id":"device-%d","key":%q}`, i+1, k))
	}
	return fmt.Sprintf(`{"command":"start","version":1,"identity":%q,"listen":%q,"devices":[%s]}`,
		base64.StdEncoding.EncodeToString(seed), addr, strings.Join(ds, ","))
}

func devicesLine(keys ...string) string {
	l := startLine(nil, "", keys...)
	return `{"command":"devices",` + l[strings.Index(l, `"devices"`):]
}

func newSeed() []byte {
	b := make([]byte, ed25519.SeedSize)
	rand.Read(b)
	return b
}

func ready(t *testing.T, lim limits, keys ...string) *app {
	t.Helper()
	a := begin(t, lim, startLine(newSeed(), freePort(t), keys...))
	e := a.next("listening")
	k, _, _, _, err := ssh.ParseAuthorizedKey([]byte(e.HostKey))
	if err != nil {
		t.Fatal(err)
	}
	a.host, a.addr = k, e.Address
	return a
}

func (a *app) dial(user string, auth ...ssh.AuthMethod) (*ssh.Client, error) {
	return ssh.Dial("tcp", a.addr, &ssh.ClientConfig{User: user, Auth: auth,
		HostKeyCallback: ssh.FixedHostKey(a.host), Timeout: 5 * time.Second})
}

func (a *app) connect(k ssh.Signer) *ssh.Client {
	a.t.Helper()
	c, err := a.dial(connectUser, ssh.PublicKeys(k))
	if err != nil {
		a.t.Fatal(err)
	}
	a.t.Cleanup(func() { c.Close() })
	return c
}

func TestApprovedKeyConnects(t *testing.T) {
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	c := a.connect(k)
	e := a.next("connected")
	if e.Device != "device-1" || e.From != "127.0.0.1" || e.Session == 0 {
		t.Fatalf("%+v", e)
	}
	c.Close()
	if d := a.next("disconnected"); d.Session != e.Session || d.Reason != "closed" {
		t.Fatalf("%+v", d)
	}
}

func TestOnlyTheApprovedKeyAndAccount(t *testing.T) {
	good, pub, _ := newKey(t)
	bad, _, _ := newKey(t)
	a := ready(t, quick(), pub)
	for name, try := range map[string]func() (*ssh.Client, error){
		"another key":     func() (*ssh.Client, error) { return a.dial(connectUser, ssh.PublicKeys(bad)) },
		"another account": func() (*ssh.Client, error) { return a.dial("root", ssh.PublicKeys(good)) },
	} {
		if _, err := try(); err == nil {
			t.Fatal(name, "got in")
		}
		if e := a.next("refused"); e.Reason != "unknown-key" || !strings.HasPrefix(e.Fingerprint, "SHA256:") {
			t.Fatalf("%s: %+v", name, e)
		}
	}
	for name, auth := range map[string]ssh.AuthMethod{
		"password":    ssh.Password("x"),
		"interactive": ssh.KeyboardInteractive(func(string, string, []string, []bool) ([]string, error) { return nil, nil }),
	} {
		if _, err := a.dial(connectUser, auth); err == nil {
			t.Fatal(name, "got in")
		}
		if e := a.next("refused"); e.Reason != "login-refused" {
			t.Fatalf("%s: %+v", name, e)
		}
	}
	if _, err := a.dial(connectUser); err == nil {
		t.Fatal("no credentials got in")
	}
}

// ssh asks whether a key is welcome before it proves that it holds it. Asking
// about an approved key and then proving another one must not get in.
type swapped struct {
	ssh.Signer
	shown ssh.PublicKey
}

func (s swapped) PublicKey() ssh.PublicKey { return s.shown }

func TestAskingWithOneKeyProvingAnother(t *testing.T) {
	good, pub, _ := newKey(t)
	bad, _, _ := newKey(t)
	a := ready(t, quick(), pub)
	if _, err := a.dial(connectUser, ssh.PublicKeys(swapped{bad, good.PublicKey()})); err == nil {
		t.Fatal("a signature by another key got in")
	}
	if e := <-a.events; e.Event != "refused" {
		t.Fatalf("%+v", e)
	}
}

func TestOtherKeyTypesAndCertificatesAreRefused(t *testing.T) {
	good, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	ec, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	ecs, _ := ssh.NewSignerFromKey(ec)
	cert := &ssh.Certificate{Key: good.PublicKey(), CertType: ssh.UserCert, ValidPrincipals: []string{connectUser}, ValidBefore: ssh.CertTimeInfinity}
	if err := cert.SignCert(rand.Reader, good); err != nil {
		t.Fatal(err)
	}
	cs, err := ssh.NewCertSigner(cert, good)
	if err != nil {
		t.Fatal(err)
	}
	for name, s := range map[string]ssh.Signer{"ecdsa": ecs, "certificate": cs} {
		if _, err := a.dial(connectUser, ssh.PublicKeys(s)); err == nil {
			t.Fatal(name, "got in")
		}
		a.next("refused")
	}
}

func TestNothingIsGrantedAfterLogin(t *testing.T) {
	port := freePorts(t, 1)[0]
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	c := a.connect(k)
	a.next("connected")
	for _, kind := range []string{"direct-tcpip", "direct-streamlocal@openssh.com", "forwarded-tcpip", "x11", "auth-agent@openssh.com", "tun@openssh.com"} {
		if _, _, err := c.OpenChannel(kind, nil); err == nil {
			t.Error("channel opened:", kind)
		}
	}
	s, err := c.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	if s.RequestPty("xterm", 1, 1, nil) == nil || s.Shell() == nil || s.Setenv("A", "b") == nil {
		t.Error("a shell")
	}
	for _, x := range []string{"id", "", servicesCommand + " id", pairCommand} {
		if s, err := c.NewSession(); err == nil {
			if s.Run(x) == nil {
				t.Error("ran", x)
			}
		}
	}
	for _, kind := range []string{"tcpip-forward", "streamlocal-forward@openssh.com", "hostkeys-prove-00@openssh.com"} {
		p := ssh.Marshal(struct {
			Host string
			Port uint32
		}{"127.0.0.1", uint32(port)})
		if ok, _, err := c.SendRequest(kind, true, p); ok || err != nil {
			t.Error("request:", kind, ok, err)
		}
	}
	if l, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port)); err != nil {
		t.Error("something listens:", err)
	} else {
		l.Close()
	}
}

func TestEndlessRequestsEndTheSession(t *testing.T) {
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	c := a.connect(k)
	a.next("connected")
	for range 1000 {
		if _, _, err := c.SendRequest("tcpip-forward", true, nil); err != nil {
			break
		}
	}
	if e := a.until("disconnected"); e.Reason != "too-many-requests" {
		t.Fatalf("%+v", e)
	}
}

func TestRemovingAKeyEndsItsSessionAtOnce(t *testing.T) {
	k1, p1, _ := newKey(t)
	k2, p2, _ := newKey(t)
	a := ready(t, quick(), p1, p2)
	a.connect(k1)
	a.next("connected")
	c2 := a.connect(k2)
	a.next("connected")
	start := time.Now()
	a.send(strings.Replace(devicesLine(p2), "device-1", "device-2", 1))
	got := map[string]event{}
	for range 2 {
		e := <-a.events
		got[e.Event] = e
	}
	if d := got["disconnected"]; d.Device != "device-1" || d.Reason != "revoked" || time.Since(start) > time.Second {
		t.Fatalf("%+v after %v", got, time.Since(start))
	}
	if _, err := a.dial(connectUser, ssh.PublicKeys(k1)); err == nil {
		t.Fatal("a removed key got in")
	}
	a.next("refused")
	if _, _, err := c2.SendRequest("keepalive@openssh.com", true, nil); err != nil {
		t.Fatal("the other computer was cut off:", err)
	}
}

func TestPostQuantumCanBeRequired(t *testing.T) {
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	classical := func() (*ssh.Client, error) {
		return ssh.Dial("tcp", a.addr, &ssh.ClientConfig{User: connectUser, Auth: []ssh.AuthMethod{ssh.PublicKeys(k)},
			Config: ssh.Config{KeyExchanges: []string{ssh.KeyExchangeCurve25519}}, HostKeyCallback: ssh.FixedHostKey(a.host), Timeout: 5 * time.Second})
	}
	c, err := classical()
	if err != nil {
		t.Fatal(err)
	}
	if e := a.next("connected"); e.Exchange != ssh.KeyExchangeCurve25519 {
		t.Fatalf("%+v", e)
	}
	// Asked for while it is connected: that ends the session.
	a.send(strings.Replace(devicesLine(pub), `"id"`, `"postQuantum":true,"id"`, 1))
	got := map[string]event{}
	for range 2 {
		e := <-a.events
		got[e.Event] = e
	}
	if got["disconnected"].Reason != "encryption" || got["devices"].Event == "" {
		t.Fatalf("%+v", got)
	}
	c.Wait()
	if c, err := classical(); err == nil {
		defer c.Close()
	}
	if e := a.next("refused"); e.Reason != "encryption" || e.Device != "device-1" {
		t.Fatalf("%+v", e)
	}
	a.connect(k)
	if e := a.next("connected"); e.Exchange != ssh.KeyExchangeMLKEM768X25519 {
		t.Fatalf("%+v", e)
	}
	// What is good enough stays when the list is sent again.
	a.send(strings.Replace(devicesLine(pub), `"id"`, `"postQuantum":true,"id"`, 1))
	a.next("devices")
	a.quiet(200 * time.Millisecond)
}

func TestSecondLoginIsRefusedWhileTheFirstIsAlive(t *testing.T) {
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	first := a.connect(k)
	a.next("connected")
	a.connect(k) // logs in, then is closed
	if e := a.next("refused"); e.Reason != "already-connected" || e.Fingerprint != ssh.FingerprintSHA256(k.PublicKey()) {
		t.Fatalf("%+v", e)
	}
	if _, _, err := first.SendRequest("keepalive@openssh.com", true, nil); err != nil {
		t.Fatal("the first session was cut off:", err)
	}
}

// frozen connects through a proxy that can stop passing bytes on, as when a
// virtual machine is suspended.
func (a *app) frozen(k ssh.Signer) (freeze func()) {
	l, _ := net.Listen("tcp4", "127.0.0.1:0")
	a.t.Cleanup(func() { l.Close() })
	var mu sync.Mutex
	stopped := false
	real := a.addr
	pass := func(to, from net.Conn) {
		b := make([]byte, 4096)
		for {
			n, err := from.Read(b)
			mu.Lock()
			s := stopped
			mu.Unlock()
			if s {
				return // both ends stay open and hear nothing
			}
			if err != nil {
				to.Close()
				return
			}
			to.Write(b[:n])
		}
	}
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		d, _ := net.Dial("tcp4", real)
		a.t.Cleanup(func() { c.Close(); d.Close() })
		go pass(d, c)
		go pass(c, d)
	}()
	a.addr = l.Addr().String()
	a.connect(k)
	a.addr = real
	return func() { mu.Lock(); stopped = true; mu.Unlock() }
}

func TestDeadSessionGivesWay(t *testing.T) {
	k, pub, _ := newKey(t)
	lim := quick()
	lim.aliveEvery = time.Minute // so that only the second login finds out
	a := ready(t, lim, pub)
	freeze := a.frozen(k)
	old := a.next("connected")
	freeze()
	a.connect(k)
	seen := map[string]event{}
	for range 2 {
		e := <-a.events
		seen[e.Event] = e
	}
	if d := seen["disconnected"]; d.Session != old.Session || d.Reason != "replaced" {
		t.Fatalf("%+v", seen)
	}
	if seen["connected"].Session == old.Session {
		t.Fatalf("%+v", seen)
	}
}

func TestDeadSessionIsClosed(t *testing.T) {
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	freeze := a.frozen(k)
	a.next("connected")
	a.quiet(time.Second) // alive: it stays
	freeze()
	if e := a.next("disconnected"); e.Reason != "no-answer" {
		t.Fatalf("%+v", e)
	}
}

func TestSilentConnectionsAreLimitedAndTimeOut(t *testing.T) {
	k, pub, _ := newKey(t)
	lim := quick()
	a := ready(t, lim, pub)
	for range lim.waiting {
		c, err := net.Dial("tcp4", a.addr)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
	}
	time.Sleep(100 * time.Millisecond)
	if _, err := a.dial(connectUser, ssh.PublicKeys(k)); err == nil {
		t.Fatal("no limit on connections that have not logged in")
	}
	if e := a.next("refused"); e.Reason != "busy" {
		t.Fatalf("%+v", e)
	}
	time.Sleep(lim.loginTime)
	a.connect(k) // and it recovers
}

func TestManyFailuresSlowTheNextLoginButDoNotStopIt(t *testing.T) {
	k, pub, _ := newKey(t)
	bad, _, _ := newKey(t)
	lim := quick()
	lim.failures = 3
	a := ready(t, lim, pub)
	for range 3 {
		a.dial(connectUser, ssh.PublicKeys(bad))
		a.next("refused")
	}
	start := time.Now()
	a.connect(k)
	if d := time.Since(start); d < lim.slowDown {
		t.Fatal("not slowed down:", d)
	}
}

func TestRefusalsCannotFloodTheApp(t *testing.T) {
	_, pub, _ := newKey(t)
	bad, _, _ := newKey(t)
	lim := quick()
	lim.refusedEvery = 400 * time.Millisecond
	a := ready(t, lim, pub)
	for range 5 {
		a.dial(connectUser, ssh.PublicKeys(bad))
	}
	a.next("refused")
	a.quiet(100 * time.Millisecond)
	time.Sleep(lim.refusedEvery)
	a.dial(connectUser, ssh.PublicKeys(bad))
	if e := a.next("refused"); e.Skipped != 4 {
		t.Fatalf("%+v", e)
	}
}

func TestStartIsRefused(t *testing.T) {
	_, pub, _ := newKey(t)
	free := freePort(t)
	ok := startLine(newSeed(), free, pub)
	busy, _ := net.Listen("tcp4", "127.0.0.1:0")
	defer busy.Close()
	for name, c := range map[string]struct{ line, reason string }{
		"not JSON":         {"hello", "bad-command"},
		"unknown field":    {strings.Replace(ok, `"version"`, `"shell":true,"version"`, 1), "bad-command"},
		"two on a line":    {ok + ok, "bad-command"},
		"other version":    {strings.Replace(ok, `"version":1`, `"version":2`, 1), "bad-command"},
		"devices first":    {devicesLine(pub), "bad-command"},
		"too long":         {strings.Repeat("x", maxLine+1), "bad-command"},
		"every network":    {startLine(newSeed(), "0.0.0.0:8443", pub), "bad-address"},
		"every network 6":  {startLine(newSeed(), "[::]:8443", pub), "bad-address"},
		"mapped 0.0.0.0":   {startLine(newSeed(), "[::ffff:0.0.0.0]:8443", pub), "bad-address"},
		"a name":           {startLine(newSeed(), "localhost:8443", pub), "bad-address"},
		"no address":       {startLine(newSeed(), ":8443", pub), "bad-address"},
		"port 0":           {startLine(newSeed(), "127.0.0.1:0", pub), "bad-address"},
		"port 22":          {startLine(newSeed(), "127.0.0.1:22", pub), "bad-address"},
		"port taken":       {startLine(newSeed(), busy.Addr().String(), pub), "port-in-use"},
		"not our address":  {startLine(newSeed(), "192.0.2.1:8443", pub), "address-missing"},
		"short identity":   {startLine([]byte("short"), free, pub), "bad-identity"},
		"key with command": {startLine(newSeed(), free, `command="sh" `+pub), "bad-devices"},
		"same key twice":   {startLine(newSeed(), free, pub, pub), "bad-devices"},
		"not a key":        {startLine(newSeed(), free, "ssh-ed25519 AAAA"), "bad-devices"},
	} {
		t.Run(name, func(t *testing.T) {
			a := begin(t, quick(), c.line)
			if e := a.next("failed"); e.Reason != c.reason {
				t.Fatalf("got %q, want %q", e.Reason, c.reason)
			}
			if a.exit() != 1 {
				t.Fatal("exit code")
			}
		})
	}
	var many []string
	for range maxDevices + 1 {
		_, p, _ := newKey(t)
		many = append(many, p)
	}
	if e := begin(t, quick(), startLine(newSeed(), free, many...)).next("failed"); e.Reason != "bad-devices" {
		t.Fatalf("%+v", e)
	}
}

func TestABadDeviceListStopsEverything(t *testing.T) {
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	c := a.connect(k)
	a.next("connected")
	a.send(`{"command":"devices","devices":[{"id":"x","key":"nonsense"}]}`)
	a.next("failed")
	if a.exit() != 1 {
		t.Fatal("exit code")
	}
	if c.Wait() == nil {
		t.Fatal("the session went on")
	}
}

func TestTheAppGoingAwayEndsIt(t *testing.T) {
	k, pub, _ := newKey(t)
	for name, stop := range map[string]func(*app){
		"closed": func(a *app) { a.in.Close() },
		"stop":   func(a *app) { a.send(`{"command":"stop"}`) },
	} {
		a := ready(t, quick(), pub)
		c := a.connect(k)
		a.next("connected")
		stop(a)
		if a.exit() != 0 {
			t.Fatal(name, "exit code")
		}
		c.Wait()
		if e := a.next("disconnected"); e.Reason != "stopped" {
			t.Fatalf("%s: %+v", name, e)
		}
		if l, err := net.Listen("tcp4", a.addr); err != nil {
			t.Fatal(name, err)
		} else {
			l.Close()
		}
	}
}

func TestSecretsNeverPrint(t *testing.T) {
	s := secret("the identity")
	j, _ := json.Marshal(command{Identity: s})
	for _, text := range []string{fmt.Sprint(s), fmt.Sprintf("%v %+v %#v %s %q %x %d", s, s, s, s, s, s, s),
		fmt.Sprintf("%v %+v %#v", command{Identity: s}, command{Identity: s}, command{Identity: s}), string(j)} {
		for _, leak := range []string{"the identity", "74686520", "dGhlIGl", "116 104"} {
			if strings.Contains(text, leak) {
				t.Errorf("%q leaks %q", text, leak)
			}
		}
	}
}

// ---- the real program, with the real ssh

// build makes the program, or takes the one RECEIVER names: the tests also
// run in containers with other versions of ssh and no Go.
func build(t *testing.T) string {
	if bin := os.Getenv("RECEIVER"); bin != "" {
		return bin
	}
	bin := filepath.Join(t.TempDir(), "tunnels-receiver")
	if out, err := exec.Command("go", "build", "-buildvcs=false", "-o", bin, ".").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	return bin
}

func TestRealSSH(t *testing.T) {
	if _, err := exec.LookPath("ssh"); err != nil {
		t.Skip("no ssh here")
	}
	bin, dir := build(t), t.TempDir()
	_, pub, key := newKey(t)
	_, _, stranger := newKey(t)
	write := func(name, text string) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	private := func(name string, k ed25519.PrivateKey) string {
		b, err := ssh.MarshalPrivateKey(k, "")
		if err != nil {
			t.Fatal(err)
		}
		return write(name, string(pem.EncodeToMemory(b)))
	}
	good, bad := private("good", key), private("bad", stranger)

	seed, addr := newSeed(), freePort(t)
	_, port, _ := net.SplitHostPort(addr)
	cmd := exec.Command(bin)
	cmd.Env = []string{}
	in, _ := cmd.StdinPipe()
	out, _ := cmd.StdoutPipe()
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer cmd.Process.Kill()
	fmt.Fprintln(in, startLine(seed, addr, pub))
	lines := make(chan string, 100)
	var all strings.Builder
	go func() {
		s := bufio.NewScanner(out)
		for s.Scan() {
			all.WriteString(s.Text() + "\n")
			lines <- s.Text()
		}
		close(lines)
	}()
	var first event
	json.Unmarshal([]byte(<-lines), &first)
	known := write("known", "tunnels-connect-test "+first.HostKey+"\n")
	_, other, _ := newKey(t)
	changed := write("changed", "tunnels-connect-test "+other+"\n")

	run := func(key, known string, extra ...string) string {
		args := append([]string{"-N", "-F", "none", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
			"-o", "StrictHostKeyChecking=yes", "-o", "HostKeyAlias=tunnels-connect-test", "-o", "UserKnownHostsFile=" + known,
			"-o", "GlobalKnownHostsFile=/dev/null", "-o", "LogLevel=VERBOSE", "-i", key, "-p", port, "-l", connectUser}, extra...)
		c := exec.Command("ssh", append(args, "127.0.0.1")...)
		var b bytes.Buffer
		c.Stderr, c.Stdout = &b, &b
		c.Start()
		done := make(chan struct{})
		go func() { c.Wait(); close(done) }()
		select {
		case <-done:
			return b.String() + "\nENDED"
		case <-time.After(1500 * time.Millisecond):
			c.Process.Kill()
			<-done
			return b.String() + "\nSTAYED"
		}
	}
	for _, c := range []struct{ name, out, want, end string }{
		{"approved key", run(good, known), "Authenticated to", "STAYED"},
		{"unknown key", run(bad, known), "Permission denied (publickey)", "ENDED"},
		{"changed identity", run(good, changed), "REMOTE HOST IDENTIFICATION HAS CHANGED", "ENDED"},
		{"a port nobody approved", run(good, known, "-R", "127.0.0.1:2223:127.0.0.1:22"), "remote port forwarding failed", "ENDED"},
	} {
		if !strings.Contains(c.out, c.want) || !strings.HasSuffix(c.out, c.end) {
			t.Errorf("%s: want %q and %s:\n%s", c.name, c.want, c.end, c.out)
		}
	}
	if strings.Contains(run(good, changed), "Authenticated") {
		t.Error("logged in to a receiver with another identity")
	}
	if out := run(good, known, "-v"); !strings.Contains(out, "mlkem768x25519") {
		t.Log("this ssh has no post-quantum key exchange")
	}

	// Nothing secret in the arguments or the environment.
	if args, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", cmd.Process.Pid)); err == nil {
		env, _ := os.ReadFile(fmt.Sprintf("/proc/%d/environ", cmd.Process.Pid))
		if strings.Trim(string(args), "\x00") != bin || len(env) != 0 {
			t.Errorf("arguments %q, environment %q", args, env)
		}
	}
	in.Close()
	for range lines {
	}
	if err := cmd.Wait(); err != nil {
		t.Error("end:", err)
	}
	if text := all.String() + stderr.String(); strings.Contains(text, base64.StdEncoding.EncodeToString(seed)) {
		t.Error("the identity was printed")
	}
	if stderr.Len() > 0 {
		t.Error("stderr:", stderr.String())
	}
}

func FuzzCommand(f *testing.F) {
	f.Add([]byte(`{"command":"start","version":1,"identity":"AAAA","listen":"127.0.0.1:8443","devices":[{"id":"a","key":"ssh-ed25519 AAAA"}]}` + "\n"))
	f.Add([]byte(`{"command":"devices","devices":null}` + "\n"))
	f.Fuzz(func(t *testing.T, b []byte) {
		c, err := readCommand(bufio.NewReaderSize(bytes.NewReader(b), maxLine))
		if err != nil {
			return
		}
		if a, err := parseListen(c.Listen, c.EveryNetwork); err == nil && a.Addr().IsUnspecified() && !c.EveryNetwork {
			t.Fatal("listens on every network")
		}
		if d, err := parseDevices(c.Devices); err == nil && len(d) != len(c.Devices) {
			t.Fatal("a device was lost")
		}
	})
}

// Broken input before login must never stop the receiver.
func FuzzHandshake(f *testing.F) {
	f.Add([]byte("SSH-2.0-OpenSSH_10.2\r\n\x00\x00\x00\x0c\x0a\x14"))
	s, err := newServer(newSeed(), map[string]device{}, quick(), newReporter(io.Discard))
	if err != nil {
		f.Fatal(err)
	}
	f.Fuzz(func(t *testing.T, b []byte) {
		here, there := net.Pipe()
		go io.Copy(io.Discard, there)
		go func() { there.Write(b); there.Close() }()
		if _, _, _, _, ok := s.login(here); ok {
			t.Fatal("got in")
		}
		here.Close()
	})
}

// The app can be killed while another program it started still holds the
// receiver's input open. The receiver must end all the same.
func TestAKilledAppLeavesNothingBehind(t *testing.T) {
	bin := build(t)
	_, pub, _ := newKey(t)
	addr := freePort(t)
	inR, inW, _ := os.Pipe()
	outR, outW, _ := os.Pipe()
	defer inW.Close() // stays open throughout
	app := exec.Command("/bin/sh", "-c", `exec 3<&0; "$0" <&3 & wait`, bin)
	app.Stdin, app.Stdout = inR, outW
	if err := app.Start(); err != nil {
		t.Fatal(err)
	}
	inR.Close()
	outW.Close()
	fmt.Fprintln(inW, startLine(newSeed(), addr, pub))
	r := bufio.NewReader(outR)
	if line, err := r.ReadString('\n'); !strings.Contains(line, "listening") {
		t.Fatal(line, err)
	}
	app.Process.Kill()
	app.Wait()
	outR.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.ReadAll(r); err != nil {
		t.Fatal("still running:", err)
	}
	if l, err := net.Listen("tcp4", addr); err != nil {
		t.Fatal(err)
	} else {
		l.Close()
	}
}

func writeFile(t *testing.T, path, text string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func writeKey(t *testing.T, dir string, k ed25519.PrivateKey) string {
	t.Helper()
	b, err := ssh.MarshalPrivateKey(k, "")
	if err != nil {
		t.Fatal(err)
	}
	writeFile(t, dir+"/key", string(pem.EncodeToMemory(b)))
	return dir + "/key"
}
