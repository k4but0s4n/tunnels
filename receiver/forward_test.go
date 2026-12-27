package main

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"io"
	"math/rand/v2"
	"net"
	"os/exec"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// freePorts are below the ports the system gives to outgoing connections (from
// 32768 on Linux, 49152 on a Mac). One of those could go to the test's own ssh
// connection before the receiver listens on it.
func freePorts(t *testing.T, n int) []int {
	t.Helper()
	var ports []int
	for try := 0; len(ports) < n; try++ {
		if try == 1000 {
			t.Fatal("no free port")
		}
		p := 20000 + rand.IntN(12000)
		l, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", p))
		if err != nil {
			continue
		}
		defer l.Close()
		ports = append(ports, p)
	}
	return ports
}

func entry(id, key string, ports ...int) string {
	var l []string
	for i, p := range ports {
		l = append(l, fmt.Sprintf(`{"name":"S%d","host":"127.0.0.1","port":%d,"at":%d}`, i, i+1, p))
	}
	return fmt.Sprintf(`{"id":%q,"key":%q,"services":[%s]}`, id, key, strings.Join(l, ","))
}

func (a *app) list(entries ...string) {
	a.t.Helper()
	a.send(`{"command":"devices","devices":[` + strings.Join(entries, ",") + `]}`)
	a.until("devices")
}

// shared starts a receiver with one connected computer that may open `ports`.
func shared(t *testing.T, lim limits, ports ...int) (*app, *ssh.Client, string) {
	t.Helper()
	k, pub, _ := newKey(t)
	a := ready(t, lim, pub)
	a.list(entry("device-1", pub, ports...))
	c := a.connect(k)
	a.next("connected")
	return a, c, pub
}

// until skips what else is reported meanwhile.
func (a *app) until(kind string) event {
	a.t.Helper()
	for {
		select {
		case e := <-a.events:
			if e.Event == kind {
				return e
			}
		case <-time.After(5 * time.Second):
			a.t.Fatal("nothing came, want ", kind)
		}
	}
}

func ask(c *ssh.Client, kind, addr string, port int) bool {
	ok, _, err := c.SendRequest(kind, true, ssh.Marshal(forwardRequest{addr, uint32(port)}))
	return ok && err == nil
}

func (a *app) state(port int, state string) event {
	a.t.Helper()
	e := a.next("service")
	if int(e.Port) != port || e.State != state {
		a.t.Fatalf("want %s on %d, got %+v", state, port, e)
	}
	return e
}

// echo answers every connection for the computer that connects.
func echo(c *ssh.Client) {
	opens := c.HandleChannelOpen("forwarded-tcpip")
	go func() {
		for n := range opens {
			ch, reqs, err := n.Accept()
			if err != nil {
				return
			}
			go ssh.DiscardRequests(reqs)
			go func() { io.Copy(ch, ch); ch.CloseWrite(); ch.Close() }()
		}
	}()
}

func local(t *testing.T, port int) *net.TCPConn {
	t.Helper()
	c, err := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	c.SetDeadline(time.Now().Add(10 * time.Second))
	return c.(*net.TCPConn)
}

func closed(port int) bool {
	c, err := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err == nil {
		c.Close()
	}
	return err != nil
}

func soon(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(3 * time.Second); !ok(); time.Sleep(5 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("not in time: ", what)
		}
	}
}

func TestAnApprovedPortCarriesConnections(t *testing.T) {
	p := freePorts(t, 1)[0]
	lim := quick()
	lim.aliveEvery = standardLimits.aliveEvery // a busy computer may be slow to answer
	a, c, _ := shared(t, lim, p)
	echo(c)
	if !ask(c, "tcpip-forward", "127.0.0.1", p) {
		t.Fatal("refused")
	}
	a.state(p, "open")
	a.state(p, "available")
	data := make([]byte, 5<<20)
	r := rand.NewChaCha8([32]byte{1})
	r.Read(data)
	var all sync.WaitGroup
	for range 8 {
		l := local(t, p)
		all.Go(func() {
			go func() { l.Write(data); l.CloseWrite() }()
			got, err := io.ReadAll(l)
			if err != nil || sha256.Sum256(got) != sha256.Sum256(data) {
				t.Error("got", len(got), err)
			}
		})
	}
	all.Wait()
	if !ask(c, "cancel-tcpip-forward", "127.0.0.1", p) {
		t.Error("could not close it")
	}
	a.state(p, "closed")
	if !closed(p) {
		t.Error("still open")
	}
}

func TestOnlyApprovedPortsOnLoopback(t *testing.T) {
	p := freePorts(t, 2)
	a, c, _ := shared(t, quick(), p[0])
	for _, x := range []struct {
		addr string
		port int
	}{{"127.0.0.1", p[1]}, {"127.0.0.1", 0}, {"127.0.0.1", 22}, {"0.0.0.0", p[0]}, {"", p[0]}, {"*", p[0]}, {"::", p[0]}, {"::1", p[0]},
		{"localhost", p[0]}, {"127.0.0.2", p[0]}, {"127.0.0.1 ", p[0]}, {"127.0.0.1", p[0] + 65536}} {
		if ask(c, "tcpip-forward", x.addr, x.port) {
			t.Error("opened", x)
		}
		if e := a.next("refused"); e.Reason != "port-not-approved" {
			t.Errorf("%v: %+v", x, e)
		}
	}
	if ask(c, "cancel-tcpip-forward", "127.0.0.1", p[0]) {
		t.Error("closed a port that wasn't open")
	}
	if !closed(p[0]) || !closed(p[1]) {
		t.Error("something listens")
	}
	if !ask(c, "tcpip-forward", "127.0.0.1", p[0]) || ask(c, "tcpip-forward", "127.0.0.1", p[0]) {
		t.Error("it opens once")
	}
}

func TestAPortInUseIsNotTakenOver(t *testing.T) {
	for _, addr := range []string{"127.0.0.1", "0.0.0.0", "[::]"} {
		l, err := net.Listen("tcp", addr+":0")
		if err != nil {
			t.Log("skipped", addr, err)
			continue
		}
		p := l.Addr().(*net.TCPAddr).Port
		a, c, _ := shared(t, quick(), p)
		if ask(c, "tcpip-forward", "127.0.0.1", p) {
			t.Error("took over a port used on", addr)
		}
		if e := a.state(p, "refused"); e.Reason != "port-in-use" {
			t.Errorf("%+v", e)
		}
		l.Close()
		if !ask(c, "tcpip-forward", "127.0.0.1", p) {
			t.Error("free now, but refused")
		}
	}
}

func TestComputersCannotReachEachOthersPorts(t *testing.T) {
	p := freePorts(t, 2)
	k1, pub1, _ := newKey(t)
	k2, pub2, _ := newKey(t)
	a := ready(t, quick())
	a.list(entry("one", pub1, p[0]), entry("two", pub2, p[1]))
	c1, c2 := a.connect(k1), a.connect(k2)
	echo(c1)
	echo(c2)
	if ask(c2, "tcpip-forward", "127.0.0.1", p[0]) || !ask(c1, "tcpip-forward", "127.0.0.1", p[0]) {
		t.Fatal("wrong owner")
	}
	if ask(c2, "cancel-tcpip-forward", "127.0.0.1", p[0]) || closed(p[0]) {
		t.Error("closed the other one's port")
	}
	if !ask(c2, "tcpip-forward", "127.0.0.1", p[1]) {
		t.Fatal("refused its own")
	}
	c1.Close()
	soon(t, "closed", func() bool { return closed(p[0]) })
	if closed(p[1]) {
		t.Error("the other computer lost its port")
	}
}

func TestRevokingClosesPortsAndConnections(t *testing.T) {
	p := freePorts(t, 2)
	a, c, pub := shared(t, quick(), p...)
	echo(c)
	for _, x := range p {
		if !ask(c, "tcpip-forward", "127.0.0.1", x) {
			t.Fatal("refused")
		}
	}
	one, two := local(t, p[0]), local(t, p[1])
	b := make([]byte, 2)
	for _, l := range []net.Conn{one, two} {
		l.Write([]byte("hi"))
		if _, err := io.ReadFull(l, b); err != nil {
			t.Fatal(err)
		}
	}
	// One port taken away: the other goes on.
	at := time.Now()
	a.list(entry("device-1", pub, p[1]))
	if n, err := one.Read(b); err == nil {
		t.Error("still carried", n)
	}
	if !closed(p[0]) || ask(c, "tcpip-forward", "127.0.0.1", p[0]) {
		t.Error("still open")
	}
	two.Write([]byte("hi"))
	if _, err := io.ReadFull(two, b); err != nil {
		t.Error("the other port ended too:", err)
	}
	a.list()
	if _, err := two.Read(b); err == nil {
		t.Error("carried after revoking")
	}
	if !closed(p[1]) || time.Since(at) > time.Second {
		t.Error("took", time.Since(at))
	}
}

func TestADeadSessionGivesItsPortsUp(t *testing.T) {
	p := freePorts(t, 1)[0]
	k, pub, _ := newKey(t)
	a := ready(t, quick(), pub)
	a.list(entry("device-1", pub, p))
	freeze := a.frozen(k)
	_ = freeze
	a.next("connected")
	freeze()
	var c *ssh.Client
	soon(t, "the new login", func() bool {
		var err error
		c, err = a.dial(connectUser, ssh.PublicKeys(k))
		return err == nil && ask(c, "tcpip-forward", "127.0.0.1", p)
	})
	c.Close()
	// Again and again: the port of the last session is always free.
	for range 20 {
		c := a.connect(k)
		soon(t, "opened", func() bool { return ask(c, "tcpip-forward", "127.0.0.1", p) })
		c.Close()
		time.Sleep(20 * time.Millisecond)
	}
}

func TestHalfClosedBothWays(t *testing.T) {
	p := freePorts(t, 1)[0]
	_, c, _ := shared(t, quick(), p)
	opens := c.HandleChannelOpen("forwarded-tcpip")
	go func() {
		for i := 0; ; i++ {
			n, ok := <-opens
			if !ok {
				return
			}
			ch, reqs, _ := n.Accept()
			go ssh.DiscardRequests(reqs)
			if i == 0 {
				ch.Close() // the first test
				continue
			}
			go func() {
				// Ends its own side first, then reads until the other ends.
				io.WriteString(ch, "first")
				ch.CloseWrite()
				b, _ := io.ReadAll(ch)
				if string(b) != "later" {
					t.Errorf("got %q", b)
				}
				ch.Close()
			}()
		}
	}()
	if !ask(c, "tcpip-forward", "127.0.0.1", p) {
		t.Fatal("refused")
	}
	time.Sleep(50 * time.Millisecond)
	for range 20 {
		l := local(t, p)
		if b, err := io.ReadAll(l); string(b) != "first" || err != nil {
			t.Fatalf("%q %v", b, err)
		}
		io.WriteString(l, "later")
		l.CloseWrite()
	}
	time.Sleep(50 * time.Millisecond)
}

func TestAComputerThatNeverAnswersHoldsNobodyUp(t *testing.T) {
	p := freePorts(t, 1)[0]
	lim := quick()
	lim.streams = 4
	a, c, pub := shared(t, lim, p)
	c.HandleChannelOpen("forwarded-tcpip") // takes them and says nothing
	if !ask(c, "tcpip-forward", "127.0.0.1", p) {
		t.Fatal("refused")
	}
	a.state(p, "open")
	at := time.Now()
	if _, err := local(t, p).Read(make([]byte, 1)); err == nil || time.Since(at) > 3*time.Second {
		t.Error("left waiting", time.Since(at))
	}
	a.state(p, "unreachable")
	for range 10 {
		local(t, p)
	}
	if e := a.next("refused"); e.Reason != "too-many-connections" || int(e.Port) != p {
		t.Errorf("%+v", e)
	}
	a.list(entry("device-1", pub))
	soon(t, "closed", func() bool { return closed(p) })
	c.Close()
	a.until("disconnected")
}

func TestConnectionsAreLimitedAndGivenBack(t *testing.T) {
	p := freePorts(t, 1)[0]
	lim := quick()
	lim.streams = 3
	a, c, _ := shared(t, lim, p)
	echo(c)
	ask(c, "tcpip-forward", "127.0.0.1", p)
	a.state(p, "open")
	a.state(p, "available")
	works := func(l *net.TCPConn) bool {
		l.Write([]byte("x"))
		_, err := io.ReadFull(l, make([]byte, 1))
		return err == nil
	}
	time.Sleep(50 * time.Millisecond)
	for range 5 {
		held := []*net.TCPConn{local(t, p), local(t, p), local(t, p)}
		for _, l := range held {
			if !works(l) {
				t.Fatal("within the limit, but refused")
			}
		}
		if works(local(t, p)) {
			t.Error("over the limit")
		}
		for _, l := range held {
			l.Close()
		}
		soon(t, "places given back", func() bool { l := local(t, p); defer l.Close(); return works(l) })
		time.Sleep(50 * time.Millisecond)
	}
}

func TestDevicePortsAreChecked(t *testing.T) {
	_, k1, _ := newKey(t)
	_, k2, _ := newKey(t)
	for name, l := range map[string]string{
		"twice":           entry("a", k1, 2223, 2223),
		"two computers":   entry("a", k1, 2223) + "," + entry("b", k2, 2223),
		"a wrong service": strings.Replace(entry("a", k1, 2223), "127.0.0.1", "-oX=y", 1),
		"low":             entry("a", k1, 22),
		"zero":            entry("a", k1, 0),
		"too high":        entry("a", k1, 70000),
		"negative":        entry("a", k1, -1),
		"too many":        entry("a", k1, 2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008, 2009, 2010, 2011, 2012, 2013, 2014, 2015, 2016, 2017),
	} {
		a := ready(t, quick())
		a.send(`{"command":"devices","devices":[` + l + `]}`)
		if e := a.next("failed"); !strings.HasPrefix(e.Reason, "bad-") {
			t.Errorf("%s: %+v", name, e)
		}
	}
}

// The real ssh as the connector, and an SSH server as the service.
func TestForwardingWithRealSSH(t *testing.T) {
	if _, err := exec.LookPath("ssh"); err != nil {
		t.Skip("no ssh here")
	}
	// The service: it greets like SSH, then sends back what it gets.
	service, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer service.Close()
	go func() {
		for {
			c, err := service.Accept()
			if err != nil {
				return
			}
			go func() { io.WriteString(c, "SSH-2.0-test\r\n"); io.Copy(c, c); c.Close() }()
		}
	}()
	p := freePorts(t, 3)
	k, pub, key := newKey(t)
	_ = k
	a := ready(t, quick())
	a.list(entry("omarchy", pub, p[0], p[1]))
	dir := t.TempDir()
	private, known := writeKey(t, dir, key), dir+"/known"
	writeFile(t, known, "tunnels-connect-test "+strings.TrimSpace(string(ssh.MarshalAuthorizedKey(a.host)))+"\n")
	_, port, _ := net.SplitHostPort(a.addr)
	start := func(forwards ...string) (*exec.Cmd, *bytes.Buffer) {
		args := []string{"-N", "-F", "none", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
			"-o", "StrictHostKeyChecking=yes", "-o", "HostKeyAlias=tunnels-connect-test", "-o", "UserKnownHostsFile=" + known,
			"-o", "GlobalKnownHostsFile=/dev/null", "-i", private, "-p", port, "-l", connectUser}
		for _, f := range forwards {
			args = append(args, "-R", f)
		}
		c := exec.Command("ssh", append(args, "127.0.0.1")...)
		b := &bytes.Buffer{}
		c.Stderr = b
		if err := c.Start(); err != nil {
			t.Fatal(err)
		}
		return c, b
	}
	target := service.Addr().(*net.TCPAddr).Port
	c, out := start(fmt.Sprintf("127.0.0.1:%d:127.0.0.1:%d", p[0], target), fmt.Sprintf("127.0.0.1:%d:127.0.0.1:%d", p[1], p[2]))
	states := map[int]string{}
	for len(states) < 2 {
		if e := a.until("service"); e.State != "open" {
			states[int(e.Port)] = e.State + e.Speaks
		}
	}
	if states[p[0]] != "availablessh" || states[p[1]] != "unreachable" {
		t.Errorf("%v %s", states, out)
	}
	data := []byte(base64.StdEncoding.EncodeToString(make([]byte, 3<<20)))
	l := local(t, p[0])
	go func() { l.Write(data); l.CloseWrite() }()
	if got, err := io.ReadAll(l); err != nil || string(got) != "SSH-2.0-test\r\n"+string(data) {
		t.Error("got", len(got), err)
	}
	if b, _ := io.ReadAll(local(t, p[1])); len(b) > 0 {
		t.Errorf("%q", b)
	}
	c.Process.Kill()
	c.Wait()
	soon(t, "closed", func() bool { return closed(p[0]) })

	// A port nobody approved: ssh gives up, the approved one doesn't stay.
	c, out = start(fmt.Sprintf("127.0.0.1:%d:127.0.0.1:%d", p[0], target), fmt.Sprintf("127.0.0.1:%d:127.0.0.1:%d", p[2], target))
	if c.Wait() == nil || !strings.Contains(out.String(), "remote port forwarding failed") {
		t.Error(out)
	}
	soon(t, "closed", func() bool { return closed(p[0]) })
}

func coded(json string) string {
	return servicesCommand + " " + base64.StdEncoding.EncodeToString([]byte(json))
}

func TestServicesAreOfferedAndTold(t *testing.T) {
	p := freePorts(t, 2)
	a, c, pub := shared(t, quick(), p[0])
	s, err := c.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	out, _ := s.StdoutPipe()
	if err := s.Start(coded(`{"version":1,"services":[{"name":"Web","host":"127.0.0.1","port":3000}]}`)); err != nil {
		t.Fatal(err)
	}
	if e := a.next("offer"); len(e.Services) != 1 || e.Services[0] != (service{"Web", "127.0.0.1", 3000}) || e.Device != "device-1" {
		t.Errorf("%+v", e)
	}
	r := bufio.NewReader(out)
	hear := func(want string) {
		t.Helper()
		if l, err := r.ReadString('\n'); err != nil || l != want+"\n" {
			t.Errorf("got %q %v, want %s", l, err, want)
		}
	}
	hear(fmt.Sprintf(`{"services":[{"name":"S0","host":"127.0.0.1","port":1,"at":%d}]}`, p[0]))
	a.list(entry("device-1", pub, p[1]))
	hear(fmt.Sprintf(`{"services":[{"name":"S0","host":"127.0.0.1","port":1,"at":%d}]}`, p[1]))
	a.list(entry("device-1", pub))
	hear(`{"services":[]}`)
	if _, err := c.NewSession(); err == nil {
		t.Error("a second session")
	}
	a.list()
	if _, err := r.ReadString('\n'); err == nil {
		t.Error("told after revoking")
	}
}

// deaf is a connection whose computer stops reading.
type deaf struct {
	net.Conn
	on   atomic.Bool
	over chan struct{}
}

func (d *deaf) Read(b []byte) (int, error) {
	if d.on.Load() {
		<-d.over
	}
	return d.Conn.Read(b)
}

func TestAComputerThatDoesNotReadItsNews(t *testing.T) {
	k, pub, _ := newKey(t)
	lim := quick()
	lim.aliveEvery = time.Minute // or it ends for not answering
	a := ready(t, lim, pub)
	raw, err := net.Dial("tcp", a.addr)
	if err != nil {
		t.Fatal(err)
	}
	d := &deaf{Conn: raw, over: make(chan struct{})}
	defer raw.Close()
	defer close(d.over)
	conn, chans, reqs, err := ssh.NewClientConn(d, "", &ssh.ClientConfig{User: connectUser, Auth: []ssh.AuthMethod{ssh.PublicKeys(k)},
		HostKeyCallback: ssh.FixedHostKey(a.host), Timeout: 5 * time.Second})
	if err != nil {
		t.Fatal(err)
	}
	c := ssh.NewClient(conn, chans, reqs)
	a.next("connected")
	ch, _, err := c.OpenChannel("session", nil)
	if err != nil {
		t.Fatal(err)
	}
	if ok, err := ch.SendRequest("exec", true, ssh.Marshal(struct{ C string }{coded(`{"version":1,"services":[]}`)})); !ok || err != nil {
		t.Fatal(ok, err)
	}
	a.next("offer")
	d.on.Store(true)
	// Much more than the network holds for it: the app is still answered.
	at := time.Now()
	for i := range 3000 {
		ports := make([]int, maxServices)
		for n := range ports {
			ports[n] = 3000 + n + i%2*100
		}
		a.list(entry("device-1", pub, ports...))
	}
	if d := time.Since(at); d > 20*time.Second {
		t.Error("slow", d)
	}
	// The end can be reported just before the list is acknowledged.
	a.send(`{"command":"devices","devices":[]}`)
	at = time.Now()
	if e := a.until("disconnected"); e.Reason != "revoked" || time.Since(at) > time.Second {
		t.Errorf("%+v %v", e, time.Since(at))
	}
}

func FuzzOffer(f *testing.F) {
	f.Add(coded(`{"version":1,"services":[{"name":"SSH","host":"127.0.0.1","port":22}]}`))
	f.Fuzz(func(t *testing.T, s string) {
		for _, c := range []string{s, coded(s)} {
			if l, err := readOffer(c); err == nil && checkServices(l) != nil {
				t.Error("accepted", c)
			}
		}
	})
}

func TestStrangeOffers(t *testing.T) {
	good := `{"version":1,"services":[]}`
	for _, c := range []string{"", servicesCommand, coded(""), coded(`{}`), coded(`{"version":2,"services":[]}`), coded(good + good),
		coded(`{"version":1,"services":[],"x":1}`), coded(`{"version":1,"services":[{"name":"a\u001b","host":"127.0.0.1","port":1}]}`),
		coded(`{"version":1,"services":[{"name":"a","host":"-x","port":1}]}`), coded(good) + " ", coded(good) + ";sh", "sh -c id", pairCommand} {
		if _, err := readOffer(c); err == nil {
			t.Errorf("accepted %q", c)
		}
	}
	if _, err := readOffer(coded(good)); err != nil {
		t.Error(err)
	}
}

// Requests that nobody reads any more must not keep a session, its port or
// the program alive.
func TestEndlessChannelRequestsHoldNothingUp(t *testing.T) {
	for range 5 {
		p := freePorts(t, 1)[0]
		a, c, _ := shared(t, quick(), p)
		if !ask(c, "tcpip-forward", "127.0.0.1", p) {
			t.Fatalf("no port %d, mine %v, theirs %v", p, c.LocalAddr(), c.RemoteAddr())
		}
		ch, reqs, err := c.OpenChannel("session", nil)
		if err != nil {
			t.Fatal(err)
		}
		go ssh.DiscardRequests(reqs)
		for range 400 {
			if _, err := ch.SendRequest("x", false, nil); err != nil {
				break
			}
		}
		c.Close()
		a.until("disconnected")
		if l, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", p)); err != nil {
			t.Fatal("its port is still taken:", err)
		} else {
			l.Close()
		}
		a.in.Close()
		a.exit()
	}
}

func TestPairingLoginsLeaveNothingBehind(t *testing.T) {
	k, _, _ := newKey(t)
	a := ready(t, quick())
	a.invite(newToken(), 60)
	before := runtime.NumGoroutine()
	for range 60 {
		c, err := a.dial(pairUser, ssh.PublicKeys(k))
		if err != nil {
			t.Fatal(err)
		}
		if ch, reqs, err := c.OpenChannel("session", nil); err == nil {
			go ssh.DiscardRequests(reqs)
			for range 200 {
				if _, err := ch.SendRequest("x", false, nil); err != nil {
					break
				}
			}
		}
		c.Close()
	}
	for end := time.Now().Add(5 * time.Second); runtime.NumGoroutine() > before+5; time.Sleep(20 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatalf("%d goroutines, %d before", runtime.NumGoroutine(), before)
		}
	}
}

// Only one login at a time waits for an old session, however many come.
func TestManySecondLoginsDoNotPileUp(t *testing.T) {
	k, pub, _ := newKey(t)
	lim := quick()
	lim.takeover = 2 * time.Second
	a := ready(t, lim, pub)
	a.frozen(k)()
	a.until("connected")
	var kept atomic.Int32
	var all sync.WaitGroup
	for range 6 {
		all.Go(func() {
			c, err := a.dial(connectUser, ssh.PublicKeys(k))
			if err != nil {
				return
			}
			defer c.Close()
			ended := make(chan struct{})
			go func() { c.Wait(); close(ended) }()
			select {
			case <-ended:
			case <-time.After(time.Second):
				kept.Add(1)
			}
		})
	}
	all.Wait()
	if n := kept.Load(); n > 1 {
		t.Fatalf("%d logins wait", n)
	}
}
