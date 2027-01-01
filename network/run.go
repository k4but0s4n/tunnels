package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// What Tunnels says.
type order struct {
	Start    *start     `json:"start,omitempty"`
	Services *[]service `json:"services,omitempty"`
	Check    *service   `json:"check,omitempty"`
	Stop     bool       `json:"stop,omitempty"`
	// For the whole network; without a socket, no longer.
	Whole *whole `json:"whole,omitempty"`
}

type start struct {
	OpenVPN string `json:"openvpn"`
	Profile string `json:"profile"`
	// Where the names in it lead, while nothing may be asked for them.
	Hosts map[string][]string `json:"hosts,omitempty"`
}

type service struct {
	ID   string `json:"id"`
	Host string `json:"host"`
	Port int    `json:"port"`
	// The port on 127.0.0.1 here.
	Local int `json:"local"`
}

func (s service) valid() bool {
	return s.ID != "" && s.Host != "" && len(s.Host) <= 253 && !strings.ContainsAny(s.Host, " /\\\n%") &&
		s.Port > 0 && s.Port < 65536 && s.Local >= 0 && s.Local < 65536
}

// What it answers.
type event struct {
	Event string `json:"event"`
	// connecting, up or reconnecting
	State string `json:"state,omitempty"`
	// up: the key exchange that openvpn reports
	Exchange string `json:"exchange,omitempty"`
	ID       string `json:"id,omitempty"`
	Reason   string `json:"reason,omitempty"`
	Line     string `json:"line,omitempty"`
	// For "traffic": the bytes that came and went since it started.
	Down uint64 `json:"down,omitempty"`
	Up   uint64 `json:"up,omitempty"`
	// whole: the networks that are reached, and those that are not
	// up: the networks that the server named, the VPN's own last
	Networks []string `json:"networks,omitempty"`
	Left     []left   `json:"left,omitempty"`
	// whole: on, none, here, only-tcp, no-answer or failed; the name servers in use
	// (only-tcp: those that answer that way), and those left out beside them
	// up: only those that the server named
	// up: the address that it was reached at
	Server  string   `json:"server,omitempty"`
	DNS     string   `json:"dns,omitempty"`
	Servers []string `json:"servers,omitempty"`
	Silent  []string `json:"silent,omitempty"`
	// whole: name servers left out as their address is on a network here
	Here []string `json:"here,omitempty"`
}

const (
	connectWait = 15 * time.Second
	mostOpen    = 256
)

type run struct {
	out  *json.Encoder
	outM sync.Mutex
	gone chan struct{}

	mu       sync.Mutex
	started  bool
	ending   bool
	cmd      *exec.Cmd
	dir      string
	net      *network
	ready    chan struct{} // closed while there is a network that is up
	complete bool          // openvpn says that it is connected
	isUp     bool
	wasUp    bool
	exchange string
	pushed   []pushedDNS // the newer way, which openvpn only logs
	reason   string
	want     []service
	open     map[string]*listener
	slots    chan struct{}
	whole    whole
	watching bool

	joinM  sync.Mutex
	around string // where this computer was at the last join
	// The name servers that said nothing then, and where they were asked.
	silent   []string
	silentOn *network
	another  bool // one beside them answered
}

type listener struct {
	service
	ln    net.Listener
	mu    sync.Mutex
	conns map[net.Conn]bool
	ended bool
}

func newRun(w io.Writer) *run {
	return &run{out: json.NewEncoder(w), gone: make(chan struct{}), ready: make(chan struct{}),
		open: map[string]*listener{}, slots: make(chan struct{}, mostOpen)}
}

func (r *run) say(e event) {
	r.outM.Lock()
	defer r.outM.Unlock()
	r.out.Encode(e)
}

func (r *run) serve(in io.Reader) {
	sc := bufio.NewScanner(in)
	sc.Buffer(nil, 1<<20)
	for sc.Scan() {
		var o order
		if json.Unmarshal(sc.Bytes(), &o) != nil {
			r.finish("bad-message")
			return
		}
		switch {
		case o.Stop:
			return
		case o.Start != nil:
			if o.Services != nil {
				r.want = *o.Services
			}
			if o.Whole != nil {
				r.setWhole(*o.Whole)
			}
			if err := r.launch(*o.Start); err != nil {
				r.finish("program")
				return
			}
			r.offer(r.want)
		case o.Services != nil:
			r.offer(*o.Services)
		case o.Whole != nil:
			r.setWhole(*o.Whole)
		case o.Check != nil:
			go r.check(*o.Check)
		}
	}
}

// The options that Tunnels decides. They come after the profile, which
// Tunnels has written itself from the parts of the person's that it knows.
func arguments(self, socket string) []string {
	return []string{
		"--config", "stdin",
		"--dev", "tun", "--dev-node", "unix:" + self,
		"--script-security", "2", "--setenv", socketName, socket,
		"--route-noexec", "--dns-updown", "disable", "--persist-tun", "--persist-remote-ip", "--nobind",
		"--pull-filter", "ignore", "redirect-gateway",
		"--auth-retry", "none", "--connect-retry-max", "1", "--connect-timeout", strconv.Itoa(int(connectWait / time.Second)),
		"--verb", "3", "--suppress-timestamps",
	}
}

func (r *run) launch(s start) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.started || r.ending {
		return errors.New("started already")
	}
	r.started = true
	self, err := os.Executable()
	if err != nil {
		return err
	}
	// A folder that only this user can open. Short: a socket's path may not
	// be long.
	if r.dir, err = os.MkdirTemp("/tmp", "tunnels-"); err != nil {
		return err
	}
	socket := filepath.Join(r.dir, "s")
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: socket, Net: "unix"})
	if err != nil {
		return err
	}
	go r.networks(ln)
	go r.traffic()

	c := exec.Command(s.OpenVPN, arguments(self, socket)...)
	c.Env = []string{"PATH=/usr/bin:/bin"}
	c.Stdin = strings.NewReader(substitute(s.Profile, s.Hosts) + "\n")
	pr, pw, err := os.Pipe()
	if err != nil {
		return err
	}
	c.Stdout, c.Stderr = pw, pw
	r.say(event{Event: "state", State: "connecting"})
	err = c.Start()
	pw.Close()
	if err != nil {
		pr.Close()
		ln.Close()
		return err
	}
	r.cmd = c
	read := make(chan struct{})
	go func() {
		defer close(read)
		b := bufio.NewReaderSize(pr, 16<<10)
		for {
			line, long, err := b.ReadLine()
			if err != nil {
				return
			}
			if !long {
				r.heard(string(line))
			}
		}
	}()
	go func() {
		c.Wait()
		select {
		case <-read:
		case <-time.After(time.Second):
		}
		pr.Close()
		ln.Close()
		r.finish("ended")
	}()
	return nil
}

// traffic says how much went through the tunnel, while that changes.
func (r *run) traffic() {
	t := time.NewTicker(2 * time.Second)
	defer t.Stop()
	var down, up uint64
	moving := false
	for {
		select {
		case <-r.gone:
			return
		case <-t.C:
		}
		d, u := trafficDown.Load(), trafficUp.Load()
		// Once more when it stops, so that the other side sees it stop.
		if d != down || u != up || moving {
			moving = d != down || u != up
			down, up = d, u
			r.say(event{Event: "traffic", Down: d, Up: u})
		}
	}
}

// networks takes each network that openvpn sets up: one, and another when
// the server gives this computer another address.
func (r *run) networks(ln *net.UnixListener) {
	for {
		u, err := ln.AcceptUnix()
		if err != nil {
			return
		}
		t, err := receive(u)
		if err != nil {
			u.Close()
			continue
		}
		n, err := open(t)
		if err != nil {
			u.Close()
			r.note("no-address")
			r.stopOpenVPN()
			continue
		}
		r.mu.Lock()
		old, already := r.net, r.isUp
		n.names(asked(r.pushed))
		r.net = n
		r.mu.Unlock()
		if old != nil {
			old.close()
		}
		// After the server was away, openvpn may say that it is connected
		// before the new network arrives. All that was asked of the old one
		// since then is asked again.
		if already {
			r.tell()
		} else {
			r.up()
		}
		// Held open: the other end watches it.
		go func() { u.Read(make([]byte, 1)); u.Close() }()
	}
}

// heard reads openvpn's log. What it finds decides only what the person is
// told: whether something may connect is openvpn's own decision.
func (r *run) heard(line string) {
	r.say(event{Event: "log", Line: line})
	switch {
	case strings.HasPrefix(line, pushedReply):
		// It may come in several parts, all before the connection is complete.
		r.mu.Lock()
		if r.complete {
			r.pushed = nil
		}
		r.pushed = append(r.pushed, pushedNames(line)...)
		r.mu.Unlock()
	case strings.HasPrefix(line, "Control Channel: "):
		if _, x, ok := strings.Cut(line, "key agreement: "); ok {
			r.mu.Lock()
			r.exchange = strings.TrimSpace(x)
			r.mu.Unlock()
		}
	case strings.HasPrefix(line, "Initialization Sequence Completed"):
		r.mu.Lock()
		r.complete = true
		r.mu.Unlock()
		r.up()
	case strings.HasPrefix(line, "AUTH: Received control message: AUTH_FAILED"):
		r.note("sign-in")
	case strings.HasPrefix(line, "VERIFY ") && strings.Contains(line, "ERROR"), strings.Contains(line, "certificate hash verification failed"):
		r.note("certificate")
	case strings.HasPrefix(line, "RESOLVE: Cannot resolve"):
		r.note("no-name")
	case strings.HasPrefix(line, "Options error:"):
		r.note("settings")
	case strings.Contains(line, "process restarting"):
		r.down()
	}
}

// up is called when openvpn says so and when the network arrives: the two
// come from different programs, in either order.
func (r *run) up() {
	r.mu.Lock()
	if r.net == nil || !r.complete || r.isUp || r.ending {
		r.mu.Unlock()
		return
	}
	// The log may be read a little later than the network arrives.
	r.net.names(asked(r.pushed))
	r.isUp, r.wasUp, r.reason = true, true, ""
	close(r.ready)
	r.mu.Unlock()
	r.tell()
}

// tell says what there is on this network, and joins it if that is wanted.
func (r *run) tell() {
	r.mu.Lock()
	if r.net == nil || !r.isUp || r.ending {
		r.mu.Unlock()
		return
	}
	x, t := r.exchange, r.net.t
	all := r.want
	r.mu.Unlock()
	r.say(event{Event: "state", State: "up", Exchange: x, Networks: t.Networks, Servers: t.DNS, Server: t.Server})
	for _, s := range all {
		go r.check(s)
	}
	go r.join()
}

func (r *run) down() {
	r.mu.Lock()
	was := r.isUp
	r.complete = false
	r.pushed = nil
	if was {
		r.isUp = false
		r.ready = make(chan struct{})
	}
	r.mu.Unlock()
	if was {
		r.say(event{Event: "state", State: "reconnecting"})
		go r.pause()
	}
}

// note keeps the first reason: what follows is what came of it.
func (r *run) note(reason string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.reason == "" {
		r.reason = reason
	}
}

func (r *run) current(wait time.Duration) *network {
	r.mu.Lock()
	ready := r.ready
	r.mu.Unlock()
	select {
	case <-ready:
	case <-r.gone:
		return nil
	case <-time.After(wait):
		return nil
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.net
}

func why(err error) string {
	if errors.Is(err, errNoAddress) {
		return "no-address"
	}
	if err != nil && strings.Contains(err.Error(), "refused") {
		return "refused"
	}
	return "no-answer"
}

// check opens a connection and closes it, to say whether the service answers.
func (r *run) check(s service) {
	if !s.valid() {
		r.say(event{Event: "service", ID: s.ID, State: "bad-address"})
		return
	}
	n := r.current(connectWait)
	if n == nil {
		return
	}
	c, err := n.dial(s.Host, s.Port)
	if err != nil {
		r.say(event{Event: "service", ID: s.ID, State: why(err)})
		return
	}
	c.Close()
	r.say(event{Event: "service", ID: s.ID, State: "answers"})
}

// offer opens these services here and closes all others, with what was open
// through them.
func (r *run) offer(all []service) {
	r.mu.Lock()
	if r.ending {
		r.mu.Unlock()
		return
	}
	r.want = nil
	keep := map[string]bool{}
	var fresh []service
	var say []event
	for _, s := range all {
		if !s.valid() || s.Local == 0 || keep[s.ID] {
			say = append(say, event{Event: "service", ID: s.ID, State: "bad-address"})
			continue
		}
		keep[s.ID] = true
		r.want = append(r.want, s)
		if l := r.open[s.ID]; l == nil || l.service != s {
			fresh = append(fresh, s)
		}
	}
	for id, l := range r.open {
		if !keep[id] {
			l.close()
			delete(r.open, id)
		}
	}
	for _, s := range fresh {
		if l := r.open[s.ID]; l != nil {
			l.close()
			delete(r.open, s.ID)
		}
	}
	for _, s := range fresh {
		ln, err := net.Listen("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(s.Local)))
		if err != nil {
			say = append(say, event{Event: "service", ID: s.ID, State: "port-in-use"})
			continue
		}
		l := &listener{service: s, ln: ln, conns: map[net.Conn]bool{}}
		r.open[s.ID] = l
		go r.accept(l)
	}
	up := r.isUp
	r.mu.Unlock()
	for _, e := range say {
		r.say(e)
	}
	if up {
		for _, s := range fresh {
			go r.check(s)
		}
	}
}

func (l *listener) close() {
	l.ln.Close()
	l.mu.Lock()
	l.ended = true
	for c := range l.conns {
		c.Close()
	}
	l.mu.Unlock()
}

func (l *listener) keep(c net.Conn) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.ended {
		return false
	}
	l.conns[c] = true
	return true
}

func (l *listener) forget(c net.Conn) {
	l.mu.Lock()
	delete(l.conns, c)
	l.mu.Unlock()
}

func (r *run) accept(l *listener) {
	for {
		c, err := l.ln.Accept()
		if errors.Is(err, net.ErrClosed) {
			return
		}
		if err != nil {
			time.Sleep(50 * time.Millisecond) // out of files, say
			continue
		}
		select {
		case r.slots <- struct{}{}:
		default:
			c.Close()
			continue
		}
		go func() {
			defer func() { <-r.slots }()
			r.carry(l, c.(*net.TCPConn))
		}()
	}
}

func (r *run) carry(l *listener, c *net.TCPConn) {
	defer c.Close()
	if !l.keep(c) {
		return
	}
	defer l.forget(c)
	n := r.current(connectWait)
	if n == nil {
		return
	}
	far, err := n.dial(l.Host, l.Port)
	if err != nil {
		r.say(event{Event: "service", ID: l.ID, State: why(err)})
		return
	}
	defer far.Close()
	if !l.keep(far) {
		return
	}
	defer l.forget(far)
	done := make(chan struct{})
	go func() {
		defer close(done)
		if _, err := io.Copy(far, c); err != nil {
			far.Close()
			return
		}
		far.CloseWrite()
	}()
	if _, err := io.Copy(c, far); err == nil {
		c.CloseWrite()
		<-done
	}
}

func (r *run) stopOpenVPN() {
	r.mu.Lock()
	c := r.cmd
	r.mu.Unlock()
	if c == nil {
		return
	}
	c.Process.Signal(syscall.SIGTERM)
	time.AfterFunc(2*time.Second, func() { c.Process.Kill() })
}

// finish ends everything once. `reason`, if there is one, is said last,
// unless a better one is known.
func (r *run) finish(reason string) {
	r.mu.Lock()
	if r.ending {
		r.mu.Unlock()
		return
	}
	r.ending = true
	for id, l := range r.open {
		l.close()
		delete(r.open, id)
	}
	if reason == "ended" {
		if r.reason != "" {
			reason = r.reason
		} else if !r.wasUp {
			reason = "unreachable"
		}
	}
	c, n, dir := r.cmd, r.net, r.dir
	r.mu.Unlock()
	if n != nil {
		n.leave()
	}
	if c != nil {
		r.stopOpenVPN()
		for i := 0; i < 250 && c.Process.Signal(syscall.Signal(0)) == nil; i++ {
			time.Sleep(10 * time.Millisecond)
		}
	}
	if n != nil {
		n.close()
	}
	if dir != "" {
		os.RemoveAll(dir)
	}
	if reason != "" {
		r.say(event{Event: "failed", Reason: reason})
	}
	close(r.gone)
	if reason != "" {
		os.Exit(1)
	}
}
