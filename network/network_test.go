package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"reflect"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
)

// The tests run this same program again, as Tunnels would, and as openvpn: a
// stand-in that prints its words and has a network at its other end.
func TestMain(m *testing.M) {
	switch {
	case os.Getenv("TUNTAP_SOCKET_FD") != "":
		os.Exit(handOver())
	case len(os.Args) > 1 && os.Args[1] == "--config":
		standIn()
	case os.Getenv("TUNNELS_TEST_MAIN") != "":
		os.Args = os.Args[:1]
		main()
	default:
		os.Exit(m.Run())
	}
}

const me, server, outside = "10.8.0.2", "10.8.0.1", "192.0.2.77"

func option(name string) string {
	for i, a := range os.Args {
		if a == name {
			return os.Args[i+1]
		}
	}
	return ""
}

func standIn() {
	profile, _ := io.ReadAll(os.Stdin)
	say := func(s string) { fmt.Println(s) }
	if bytes.Contains(profile, []byte("refuse")) {
		say("AUTH: Received control message: AUTH_FAILED")
		os.Exit(1)
	}
	if bytes.Contains(profile, []byte("impostor")) {
		say("VERIFY KU ERROR")
		say("TLS Error: TLS handshake failed")
		os.Exit(1)
	}
	if bytes.Contains(profile, []byte("another")) {
		say("TLS Error: --tls-verify/--peer-fingerprint certificate hash verification failed. (got certificate fingerprint: 00:11)")
		os.Exit(1)
	}
	if bytes.Contains(profile, []byte("silent")) {
		os.Exit(1)
	}
	say("Control Channel: TLSv1.3, cipher TLSv1.3 TLS_AES_256_GCM_SHA384, key agreement: X25519MLKEM768")
	give()
	say("Initialization Sequence Completed")
	if bytes.Contains(profile, []byte("restart")) {
		time.Sleep(300 * time.Millisecond)
		say("Connection reset, restarting [0]")
		say("SIGUSR1[soft,connection-reset] received, process restarting")
		time.Sleep(300 * time.Millisecond)
		say("Initialization Sequence Completed")
	}
	if bytes.Contains(profile, []byte("restart late")) {
		// The new network comes after the word, and the old one is dead.
		time.Sleep(300 * time.Millisecond)
		give()
	}
	select {}
}

// far is the other end of the network that was given last.
var far *network

// give hands a network over, as openvpn does, and ends the one before.
func give() {
	if far != nil {
		far.close()
	}
	fds, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_DGRAM, 0)
	if err != nil {
		panic(err)
	}
	syscall.CloseOnExec(fds[1])
	shim := exec.Command(strings.TrimPrefix(option("--dev-node"), "unix:"))
	shim.ExtraFiles = []*os.File{os.NewFile(uintptr(fds[0]), "tun")}
	shim.Env = []string{"TUNTAP_SOCKET_FD=3", "TUNTAP_MTU=1500", "ifconfig_local=" + me, "ifconfig_netmask=255.255.255.0", "foreign_option_1=dhcp-option DNS " + server, "trusted_ip=" + outside,
		socketName + "=" + os.Args[indexOf(socketName)+1]}
	if err := shim.Start(); err != nil {
		panic(err)
	}
	syscall.Close(fds[0])
	syscall.SetNonblock(fds[1], true)
	far, err = open(tunnel{Fd: fds[1], IP: server, MTU: 1500})
	if err != nil {
		panic(err)
	}
	echo, err := gonet.ListenTCP(far.s, tcpip.FullAddress{NIC: 1, Addr: netip.MustParseAddr(server), Port: 9200}, ipv4.ProtocolNumber)
	if err != nil {
		panic(err)
	}
	go func() {
		for {
			c, err := echo.Accept()
			if err != nil {
				return
			}
			go func() { io.Copy(c, c); c.(*gonet.TCPConn).CloseWrite() }()
		}
	}()
	answerNames(far.s)
}

func indexOf(s string) int {
	for i, a := range os.Args {
		if a == s {
			return i
		}
	}
	return -1
}

// answerNames is a name server that knows only elastic.home.
func answerNames(s *stack.Stack) {
	c, err := gonet.DialUDP(s, &tcpip.FullAddress{NIC: 1, Addr: netip.MustParseAddr(server), Port: 53}, nil, ipv4.ProtocolNumber)
	if err != nil {
		panic(err)
	}
	go func() {
		b := make([]byte, 1500)
		for {
			n, from, err := c.ReadFrom(b)
			if err != nil {
				return
			}
			end := 12
			for b[end] != 0 {
				end += int(b[end]) + 1
			}
			end += 5
			known := bytes.Equal(b[12:end-4], []byte("\x07elastic\x04home\x00")) && n >= end
			out := append([]byte(nil), b[:end]...)
			out[2], out[3], out[7], out[9], out[11] = 0x85, 0x80, 0, 0, 0
			if known {
				out[7] = 1
				out = append(out, 0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 10, 8, 0, 1)
			} else {
				out[3] = 0x83
			}
			c.WriteTo(out, from)
		}
	}()
}

type child struct {
	t   *testing.T
	cmd *exec.Cmd
	in  io.WriteCloser
	ev  chan event
}

func begin(t *testing.T, profile string, services ...service) *child {
	t.Helper()
	self, _ := os.Executable()
	c := &child{t: t, cmd: exec.Command(self), ev: make(chan event, 100)}
	c.cmd.Env = append(os.Environ(), "TUNNELS_TEST_MAIN=1")
	c.cmd.Stderr = os.Stderr
	c.in, _ = c.cmd.StdinPipe()
	out, _ := c.cmd.StdoutPipe()
	if err := c.cmd.Start(); err != nil {
		t.Fatal(err)
	}
	go func() {
		defer close(c.ev)
		for s := bufio.NewScanner(out); s.Scan(); {
			var e event
			json.Unmarshal(s.Bytes(), &e)
			if e.Event != "log" {
				c.ev <- e
			}
		}
	}()
	t.Cleanup(func() { c.in.Close(); c.cmd.Process.Kill(); c.cmd.Wait() })
	if services == nil {
		services = []service{}
	}
	c.tell(order{Start: &start{OpenVPN: self, Profile: profile}, Services: &services})
	return c
}

func (c *child) tell(o order) { json.NewEncoder(c.in).Encode(o) }

func (c *child) wait(want event) {
	c.t.Helper()
	limit := time.After(10 * time.Second)
	for {
		select {
		case e, ok := <-c.ev:
			if !ok {
				c.t.Fatalf("ended without %+v", want)
			}
			if reflect.DeepEqual(e, want) {
				return
			}
			c.t.Logf("%+v", e)
		case <-limit:
			c.t.Fatalf("no %+v", want)
		}
	}
}

func free(t *testing.T) int {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

func through(port int, data []byte) ([]byte, error) {
	c, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", port), time.Second)
	if err != nil {
		return nil, err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(10 * time.Second))
	go func() { c.Write(data); c.(*net.TCPConn).CloseWrite() }()
	return io.ReadAll(c)
}

var isUp = event{Event: "state", State: "up", Exchange: "X25519MLKEM768", Networks: []string{"10.8.0.0/24"}, Servers: []string{server}}

func TestReachesOnlyTheChosenServices(t *testing.T) {
	es := service{ID: "es", Host: server, Port: 9200, Local: free(t)}
	c := begin(t, "ok", es)
	c.wait(isUp)
	c.wait(event{Event: "service", ID: "es", State: "answers"})
	data := bytes.Repeat([]byte("0123456789abcdef"), 1<<16)
	if got, err := through(es.Local, data); err != nil || !bytes.Equal(got, data) {
		t.Fatalf("got %d bytes, %v", len(got), err)
	}

	// By its name there, which only that network's name server knows.
	named := service{ID: "named", Host: "elastic.home", Port: 9200, Local: free(t)}
	other := service{ID: "other", Host: "nobody.home", Port: 9200, Local: free(t)}
	closed := service{ID: "closed", Host: server, Port: 1, Local: free(t)}
	c.tell(order{Services: &[]service{named, other, closed}})
	seen := map[string]string{}
	for len(seen) < 3 {
		e := <-c.ev
		seen[e.ID] = e.State
	}
	if want := map[string]string{"named": "answers", "other": "no-address", "closed": "refused"}; !reflect.DeepEqual(seen, want) {
		t.Fatalf("%v", seen)
	}
	if got, err := through(named.Local, []byte("hello")); err != nil || string(got) != "hello" {
		t.Fatalf("%q, %v", got, err)
	}
	if _, err := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", es.Local)); err == nil {
		t.Fatal("a service that was taken away is still open")
	}
}

func TestTakingAServiceAwayEndsWhatIsOpen(t *testing.T) {
	es := service{ID: "es", Host: server, Port: 9200, Local: free(t)}
	c := begin(t, "ok", es)
	c.wait(isUp)
	n, err := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", es.Local))
	if err != nil {
		t.Fatal(err)
	}
	n.SetDeadline(time.Now().Add(5 * time.Second))
	n.Write([]byte("x"))
	if _, err := n.Read(make([]byte, 1)); err != nil {
		t.Fatal(err)
	}
	c.tell(order{Services: &[]service{}})
	if _, err := n.Read(make([]byte, 1)); err == nil || os.IsTimeout(err) {
		t.Fatalf("still open: %v", err)
	}
}

func TestSaysWhyItEnded(t *testing.T) {
	for profile, reason := range map[string]string{"refuse": "sign-in", "impostor": "certificate", "another": "certificate", "silent": "unreachable"} {
		begin(t, profile).wait(event{Event: "failed", Reason: reason})
	}
}

func TestReconnects(t *testing.T) {
	es := service{ID: "es", Host: server, Port: 9200, Local: free(t)}
	c := begin(t, "restart", es)
	c.wait(isUp)
	c.wait(event{Event: "state", State: "reconnecting"})
	c.wait(isUp)
	if got, err := through(es.Local, []byte("again")); err != nil || string(got) != "again" {
		t.Fatalf("%q, %v", got, err)
	}
}

func TestReconnectsWithANewNetwork(t *testing.T) {
	es := service{ID: "es", Host: server, Port: 9200, Local: free(t)}
	c := begin(t, "restart late", es)
	c.wait(isUp)
	c.wait(event{Event: "state", State: "reconnecting"})
	c.wait(isUp)
	c.wait(isUp)
	c.wait(event{Event: "service", ID: "es", State: "answers"})
	if got, err := through(es.Local, []byte("again")); err != nil || string(got) != "again" {
		t.Fatalf("%q, %v", got, err)
	}
}

func TestSaysWhenAPortIsTaken(t *testing.T) {
	l, _ := net.Listen("tcp4", "127.0.0.1:0")
	defer l.Close()
	c := begin(t, "ok", service{ID: "es", Host: server, Port: 9200, Local: l.Addr().(*net.TCPAddr).Port})
	c.wait(event{Event: "service", ID: "es", State: "port-in-use"})
}

// The whole network, with a real device: TUNNELS_DEVICE_SOCKET is where
// tunnels-device answers.
func TestWholeNetwork(t *testing.T) {
	socket := os.Getenv("TUNNELS_DEVICE_SOCKET")
	if socket == "" {
		t.Skip("only with TUNNELS_DEVICE_SOCKET")
	}
	direct := func(data []byte) ([]byte, error) {
		c, err := net.DialTimeout("tcp4", server+":9200", 3*time.Second)
		if err != nil {
			return nil, err
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(20 * time.Second))
		go func() { c.Write(data); c.(*net.TCPConn).CloseWrite() }()
		return io.ReadAll(c)
	}
	es := service{ID: "es", Host: server, Port: 9200, Local: free(t)}
	c := begin(t, "ok", es)
	c.wait(isUp)
	on := event{Event: "whole", State: "on", Networks: []string{"10.8.0.0/24"}}
	off := event{Event: "whole", State: "off"}
	split := whole{Socket: socket, Sent: true}
	data := bytes.Repeat([]byte("0123456789abcdef"), 1<<18)
	both := func() {
		t.Helper()
		if got, err := direct(data); err != nil || !bytes.Equal(got, data) {
			t.Fatalf("directly: %d bytes, %v", len(got), err)
		}
		if got, err := through(es.Local, data); err != nil || !bytes.Equal(got, data) {
			t.Fatalf("the service: %d bytes, %v", len(got), err)
		}
	}
	usual, before := dev(t, "9.9.9.9"), dev(t, outside)
	for range 2 {
		c.tell(order{Whole: &split})
		c.wait(on)
		both()
		c.tell(order{Whole: &whole{}})
		c.wait(off)
		if _, err := direct(nil); err == nil {
			t.Fatal("still reached")
		}
	}

	// The person's own networks, one of them with the server's address in it,
	// and the DNS there for some names.
	names := func(domains ...string) *names { return &names{Domains: domains} }
	dns := "on"
	if runtime.GOOS != "darwin" {
		dns = "failed"
	}
	c.tell(order{Whole: &whole{Socket: socket, Own: []string{"10.77.0.0/16", "192.0.2.0/24"}, DNS: names("home")}})
	c.wait(event{Event: "whole", State: "on", Networks: []string{"10.8.0.0/24", "10.77.0.0/16", "192.0.2.0/24"}, DNS: dns, Servers: []string{server}})
	both()
	if d := dev(t, "10.77.1.1"); d == usual || d != dev(t, "192.0.2.1") || dev(t, outside) != before || dev(t, "9.9.9.9") != usual {
		t.Fatalf("10.77.1.1 goes through %s, and %s is the usual one", d, usual)
	}
	knows(t, "elastic.home", true)

	// Everything.
	for _, near := range []bool{true, false} {
		c.tell(order{Whole: &whole{Socket: socket, Full: true, Near: near, DNS: names()}})
		c.wait(event{Event: "whole", State: "on", Networks: []string{"0.0.0.0/0"}, DNS: dns, Servers: []string{server}})
		both()
		if d := dev(t, "9.9.9.9"); d == usual || d != dev(t, "200.1.1.1") || dev(t, outside) != before {
			t.Fatalf("9.9.9.9 goes through %s, and the server through %s", d, dev(t, outside))
		}
		knows(t, "elastic.home", true)
		// Its name server says that there is no such name, and that counts.
		knows(t, "github.com", false)
		if runtime.GOOS == "darwin" {
			start := time.Now()
			if x, err := net.DialTimeout("tcp6", "[2001:db8::1]:80", 5*time.Second); err == nil {
				x.Close()
				t.Fatal("IPv6 goes on")
			} else if time.Since(start) > time.Second {
				t.Errorf("IPv6 is not refused at once: %v", err)
			}
		}
		c.tell(order{Whole: &whole{}})
		c.wait(off)
		if dev(t, "9.9.9.9") != usual || dev(t, outside) != before {
			t.Fatal("the usual way is not back")
		}
		knows(t, "elastic.home", false)
	}
	// It comes back by itself, with the usual way in between.
	late := begin(t, "restart late")
	late.tell(order{Whole: &whole{Socket: socket, Full: true, Near: true}})
	late.wait(event{Event: "state", State: "reconnecting"})
	late.wait(isUp)
	late.wait(isUp)
	late.wait(event{Event: "whole", State: "on", Networks: []string{"0.0.0.0/0"}})
	late.cmd.Process.Kill()
	time.Sleep(time.Second)

	// Killed, it leaves no device, no route and no DNS.
	c.tell(order{Whole: &whole{Socket: socket, Full: true, Near: true, DNS: names()}})
	c.wait(event{Event: "whole", State: "on", Networks: []string{"0.0.0.0/0"}, DNS: dns, Servers: []string{server}})
	c.cmd.Process.Kill()
	time.Sleep(2 * time.Second)
	all, _ := net.InterfaceAddrs()
	for _, a := range all {
		if strings.HasPrefix(a.String(), me+"/") {
			t.Fatal("the device is still there")
		}
	}
	if dev(t, "9.9.9.9") != usual || dev(t, outside) != before {
		t.Fatal("the usual way is not back")
	}
	if runtime.GOOS == "darwin" {
		out, _ := exec.Command("/usr/sbin/netstat", "-rn", "-f", "inet").Output()
		if bytes.Contains(out, []byte(outside)) {
			t.Fatalf("the way to the server is still there:\n%s", out)
		}
		knows(t, "github.com", true)
	}
	knows(t, "elastic.home", false)
}

// dev is the device on the way to an address.
func dev(t *testing.T, to string) string {
	t.Helper()
	path, args, word := "/sbin/ip", []string{"route", "get", to}, "dev"
	if runtime.GOOS == "darwin" {
		path, args, word = "/sbin/route", []string{"-n", "get", to}, "interface:"
	}
	out, err := exec.Command(path, args...).CombinedOutput()
	if f := strings.Fields(string(out)); err == nil {
		for i := 0; i+1 < len(f); i++ {
			if f[i] == word {
				return f[i+1]
			}
		}
	}
	t.Fatalf("no way to %s: %s", to, out)
	return ""
}

// knows asks a Mac for a name, as its programs do.
func knows(t *testing.T, name string, want bool) {
	t.Helper()
	if runtime.GOOS != "darwin" {
		return
	}
	exec.Command("/usr/bin/dscacheutil", "-flushcache").Run()
	out := []byte{}
	for range 10 {
		out, _ = exec.Command("/usr/bin/dscacheutil", "-q", "host", "-a", "name", name).Output()
		if bytes.Contains(out, []byte("ip_address")) == want {
			return
		}
		time.Sleep(300 * time.Millisecond)
	}
	all, _ := exec.Command("/usr/sbin/scutil", "--dns").Output()
	t.Fatalf("%s: wanted %v, got %q\n%s", name, want, out, all)
}

// children of a process, by ps: the same on a Mac.
func children(pid int) []string {
	out, _ := exec.Command("ps", "-A", "-o", "pid=,ppid=").Output()
	var all []string
	for _, l := range strings.Split(string(out), "\n") {
		if f := strings.Fields(l); len(f) == 2 && f[1] == fmt.Sprint(pid) {
			all = append(all, f[0])
		}
	}
	return all
}

// runs says whether a process goes on. One that has ended stays listed as a
// zombie (Z) where nothing collects it, as in a container without an init.
func runs(pid string) bool {
	out, _ := exec.Command("ps", "-o", "stat=", "-p", pid).Output()
	s := strings.TrimSpace(string(out))
	return s != "" && !strings.HasPrefix(s, "Z")
}

// However it ends, openvpn must not go on.
func TestLeavesNothingBehind(t *testing.T) {
	for name, end := range map[string]func(*child){
		"input closed": func(c *child) { c.in.Close() },
		"killed":       func(c *child) { c.cmd.Process.Kill() },
	} {
		t.Run(name, func(t *testing.T) {
			c := begin(t, "ok")
			c.wait(isUp)
			kids := children(c.cmd.Process.Pid)
			if len(kids) != 1 {
				t.Fatalf("children: %v", kids)
			}
			end(c)
			for i := 0; ; i++ {
				if !runs(kids[0]) {
					break
				}
				if i > 50 {
					t.Fatal("openvpn is still there")
				}
				time.Sleep(100 * time.Millisecond)
			}
		})
	}
}

func TestNothingSecretInArguments(t *testing.T) {
	for _, a := range arguments("/x/tunnels-network", "/tmp/s") {
		if strings.Contains(a, "auth-user-pass") || a == "--askpass" {
			t.Fatal(a)
		}
	}
}

func TestNameServers(t *testing.T) {
	got := nameServers([]string{"foreign_option_2=dhcp-option DNS 10.0.0.2", "foreign_option_1=dhcp-option DNS 10.0.0.1",
		"foreign_option_3=dhcp-option DOMAIN home", "dns_server_1_address_1=10.0.0.1", "PATH=/bin"})
	if want := []string{"10.0.0.1", "10.0.0.2"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("%v", got)
	}
}

func TestRefusesOddServices(t *testing.T) {
	for _, s := range []service{{ID: "a", Host: "", Port: 1}, {ID: "a", Host: "a b", Port: 1}, {ID: "a", Host: "a", Port: 0}, {ID: "", Host: "a", Port: 1}, {ID: "a", Host: "a", Port: 65536}} {
		if s.valid() {
			t.Errorf("%+v", s)
		}
	}
}
