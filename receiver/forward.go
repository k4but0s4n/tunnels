package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"sync"
	"syscall"
	"time"

	"golang.org/x/crypto/ssh"
)

// Forwarding. A connected computer may have ports opened on this Mac's
// 127.0.0.1, and only those that the owner approved for it. Whoever connects
// to one is carried to that computer, whose own ssh decides where it ends.
// Nothing here ever connects to anything.

// The one address where services are opened.
var serviceAddr = netip.AddrFrom4([4]byte{127, 0, 0, 1})

// forwards are the open ports of one session.
type forwards struct {
	s     *server
	se    *session
	slots chan struct{} // connections at once
	work  sync.WaitGroup

	mu    sync.Mutex
	ports map[uint16]*forward
	ended bool
}

// forward is one open port.
type forward struct {
	all  *forwards
	port uint16
	ln   net.Listener

	mu     sync.Mutex
	conns  map[net.Conn]struct{}
	closed bool
	state  string // the last one reported
}

// What ssh sends to have a port opened or closed.
type forwardRequest struct {
	Addr string
	Port uint32
}

// What it gets for each connection.
type forwardedChannel struct {
	Addr       string
	Port       uint32
	OriginAddr string
	OriginPort uint32
}

func newForwards(s *server, se *session) *forwards {
	return &forwards{s: s, se: se, slots: make(chan struct{}, s.lim.streams), ports: map[uint16]*forward{}}
}

// request answers one request to open or close a port.
func (f *forwards) request(r *ssh.Request) bool {
	var m forwardRequest
	if ssh.Unmarshal(r.Payload, &m) != nil || m.Addr != serviceAddr.String() || m.Port < 1024 || m.Port > 65535 {
		if r.Type == "tcpip-forward" {
			f.refuse(uint16(min(m.Port, 65535)))
		}
		return false
	}
	port := uint16(m.Port)
	if r.Type == "cancel-tcpip-forward" {
		return f.close(port)
	}
	return f.open(port)
}

// refuse is about a port nobody approved. It counts as a refusal, of which
// only so many are reported.
func (f *forwards) refuse(port uint16) {
	f.s.refused(event{Reason: "port-not-approved", From: from(f.se.conn), Device: f.se.device, Port: port})
}

func (f *forwards) report(port uint16, state, reason string) {
	f.s.report.send(event{Event: "service", Device: f.se.device, Session: f.se.number, Port: port, State: state, Reason: reason})
}

func (f *forwards) open(port uint16) bool {
	// Held until the port is in the map. A new list of devices is in force
	// before `keep` waits for this lock, so a port that is taken away
	// meanwhile is closed there.
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.ended || f.ports[port] != nil {
		return false
	}
	if !f.s.approved(f.se.key, port) {
		f.refuse(port)
		return false
	}
	ln, err := listenAlone(port)
	if err != nil {
		f.report(port, "refused", listenProblem(err))
		return false
	}
	p := &forward{all: f, port: port, ln: ln, conns: map[net.Conn]struct{}{}}
	f.ports[port] = p
	p.say("open", "")
	f.work.Add(2)
	go p.serve()
	go p.test()
	return true
}

func (f *forwards) close(port uint16) bool {
	f.mu.Lock()
	p := f.ports[port]
	delete(f.ports, port)
	f.mu.Unlock()
	if p == nil {
		return false
	}
	p.end()
	p.say("closed", "")
	return true
}

// keep closes every port that isn't approved any more.
func (f *forwards) keep(approved map[uint16]bool) {
	f.mu.Lock()
	var gone []uint16
	for port := range f.ports {
		if !approved[port] {
			gone = append(gone, port)
		}
	}
	f.mu.Unlock()
	for _, port := range gone {
		f.close(port)
	}
}

// shut closes every port and what goes through it.
func (f *forwards) shut() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.ended = true
	for _, p := range f.ports {
		p.end()
	}
}

// end is shut, and waits until nothing is left. The connection must be
// closed already, or a channel that is being opened would hold it up.
func (f *forwards) end() {
	f.shut()
	f.work.Wait()
}

func (p *forward) end() {
	p.ln.Close()
	p.mu.Lock()
	defer p.mu.Unlock()
	p.closed = true
	for c := range p.conns {
		c.Close()
	}
}

// say reports the port's state when it changes.
func (p *forward) say(state, speaks string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.state == state || p.closed && state != "closed" {
		return
	}
	p.state = state
	p.all.s.report.send(event{Event: "service", Device: p.all.se.device, Session: p.all.se.number, Port: p.port, State: state, Speaks: speaks})
}

func (p *forward) serve() {
	defer p.all.work.Done()
	for {
		c, err := p.ln.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return
			}
			time.Sleep(100 * time.Millisecond) // such as too many open files
			continue
		}
		if !p.take(c) {
			c.Close()
			continue
		}
		p.all.work.Add(1)
		go func() {
			defer p.all.work.Done()
			defer p.release(c)
			p.carry(c.(*net.TCPConn))
		}()
	}
}

// take gives a connection a place, if there is one.
func (p *forward) take(c net.Conn) bool {
	if !p.place() {
		p.all.s.refused(event{Reason: "too-many-connections", From: from(c), Device: p.all.se.device, Port: p.port})
		return false
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		p.leavePlace()
		return false
	}
	p.conns[c] = struct{}{}
	return true
}

func (p *forward) release(c net.Conn) {
	c.Close()
	p.mu.Lock()
	delete(p.conns, c)
	p.mu.Unlock()
	p.leavePlace()
}

func (p *forward) place() bool {
	select {
	case p.all.slots <- struct{}{}:
	default:
		return false
	}
	select {
	case p.all.s.streams <- struct{}{}:
		return true
	default:
		<-p.all.slots
		return false
	}
}

func (p *forward) leavePlace() {
	<-p.all.s.streams
	<-p.all.slots
}

// channel asks the other computer to take a connection. It says yes only
// once it has reached the service. `late` runs if that takes too long; the
// wait goes on, because the question can't be taken back.
func (p *forward) channel(origin net.Addr, late func()) (ssh.Channel, <-chan *ssh.Request, bool) {
	m := forwardedChannel{Addr: serviceAddr.String(), Port: uint32(p.port), OriginAddr: serviceAddr.String()}
	if a, ok := origin.(*net.TCPAddr); ok {
		m.OriginPort = uint32(a.Port)
	}
	timer := time.AfterFunc(p.all.s.lim.openTime, func() {
		p.say("unreachable", "")
		late()
	})
	ch, reqs, err := p.all.se.conn.OpenChannel("forwarded-tcpip", ssh.Marshal(m))
	inTime := timer.Stop()
	if err != nil {
		var no *ssh.OpenChannelError
		if errors.As(err, &no) {
			p.say("unreachable", "")
		}
		return nil, nil, false
	}
	if !inTime {
		go ssh.DiscardRequests(reqs)
		ch.Close()
		return nil, nil, false
	}
	return ch, reqs, true
}

// carry copies both ways until both have ended. One side may stop sending
// long before the other does.
func (p *forward) carry(c *net.TCPConn) {
	ch, reqs, ok := p.channel(c.RemoteAddr(), func() { c.Close() })
	if !ok {
		return
	}
	defer ch.Close()
	p.say("available", "")
	gone := make(chan struct{})
	go func() { ssh.DiscardRequests(reqs); close(gone) }()
	sent := make(chan struct{})
	go func() {
		defer close(sent)
		if _, err := io.Copy(ch, c); err != nil {
			c.Close()
			ch.Close()
			return
		}
		ch.CloseWrite()
	}()
	if _, err := io.Copy(c, ch); err != nil {
		c.Close()
		ch.Close()
	}
	c.CloseWrite()
	select {
	case <-sent:
	case <-gone: // the other side closed it: nobody is left to send to
		c.Close()
		<-sent
	}
}

// test tries the service once when its port opens, so the app can say
// whether it answers before anyone uses it. An SSH server speaks first; for
// anything else a connection is all that is asked for.
func (p *forward) test() {
	defer p.all.work.Done()
	if !p.place() {
		return
	}
	defer p.leavePlace()
	ch, reqs, ok := p.channel(nil, func() {})
	if !ok {
		return
	}
	go ssh.DiscardRequests(reqs)
	timer := time.AfterFunc(p.all.s.lim.greetingTime, func() { ch.Close() })
	defer timer.Stop()
	defer ch.Close()
	b := make([]byte, 4)
	speaks := ""
	if _, err := io.ReadFull(ch, b); err == nil && string(b) == "SSH-" {
		speaks = "ssh"
	}
	p.say("available", speaks)
}

// listenAlone opens a port on 127.0.0.1, unless any program listens on it
// already, on this address or on all of them. macOS would allow the second
// case, and that program's visitors would then come to us.
func listenAlone(port uint16) (net.Listener, error) {
	if err := usedEverywhere(port); err != nil {
		return nil, err
	}
	var lc net.ListenConfig
	return lc.Listen(context.Background(), "tcp4", netip.AddrPortFrom(serviceAddr, port).String())
}

// usedEverywhere tries to bind the port on all addresses. It never listens
// there, so nothing can connect to it.
func usedEverywhere(port uint16) error {
	for _, a := range []struct {
		family int
		addr   syscall.Sockaddr
	}{{syscall.AF_INET, &syscall.SockaddrInet4{Port: int(port)}}, {syscall.AF_INET6, &syscall.SockaddrInet6{Port: int(port)}}} {
		syscall.ForkLock.RLock()
		fd, err := syscall.Socket(a.family, syscall.SOCK_STREAM, 0)
		if err == nil {
			syscall.CloseOnExec(fd)
		}
		syscall.ForkLock.RUnlock()
		if err != nil {
			continue // no IPv6 here
		}
		// Ports that were closed a moment ago are free.
		err = syscall.SetsockoptInt(fd, syscall.SOL_SOCKET, syscall.SO_REUSEADDR, 1)
		if err == nil {
			err = syscall.Bind(fd, a.addr)
		}
		syscall.Close(fd)
		if errors.Is(err, syscall.EADDRINUSE) {
			return err
		}
	}
	return nil
}
