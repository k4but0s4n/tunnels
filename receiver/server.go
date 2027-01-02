package main

import (
	"context"
	"crypto/ed25519"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"sync"
	"syscall"
	"time"

	"golang.org/x/crypto/ssh"
)

// limits holds every number that keeps a stranger, or a paired computer that
// misbehaves, from using up the Mac. Tests shrink them.
type limits struct {
	// Connections that have not logged in yet.
	waiting   int
	loginTime time.Duration
	keyTries  int
	// After this many failed logins in failWindow, each new connection waits
	// slowDown before it is served.
	failures   int
	failWindow time.Duration
	slowDown   time.Duration
	// A session is asked for a sign of life every aliveEvery and closed after
	// aliveMisses without one.
	aliveEvery  time.Duration
	aliveMisses int
	// How long an old session has to answer when the same key logs in again.
	takeover time.Duration
	// How long the end may take before the program leaves anyway.
	closeTime time.Duration
	// Requests a session may have refused before it is closed.
	refusals int
	// At most one refused event in this time.
	refusedEvery time.Duration
	// An invitation lasts no longer than this, and closes after tokenTries
	// wrong tokens.
	inviteAtMost time.Duration
	tokenTries   int
	// Logins as "pair" at once, and how long one may take with the owner's
	// answer included.
	pairAtOnce int
	pairAtMost time.Duration
	// Connections through one computer's ports, and through all of them.
	streams, allStreams int
	// Setup messages: parts that wait to be sent to one computer, and what
	// one may send in setupWindow.
	setupParts, setupBytes int
	setupWindow            time.Duration
	// How long the other computer may take to reach its service, and how
	// long the first test waits for the service to speak.
	openTime, greetingTime time.Duration
}

var standardLimits = limits{
	waiting: 8, loginTime: 10 * time.Second, keyTries: 3,
	failures: 30, failWindow: time.Minute, slowDown: 2 * time.Second,
	aliveEvery: 15 * time.Second, aliveMisses: 3, takeover: 3 * time.Second, closeTime: time.Second,
	refusals: 100, refusedEvery: time.Second,
	inviteAtMost: 10 * time.Minute, tokenTries: 5,
	pairAtOnce: 4, pairAtMost: 10 * time.Minute,
	setupParts: 256, setupBytes: 6 << 20, setupWindow: time.Minute,
	streams: 32, allStreams: 128, openTime: 15 * time.Second, greetingTime: 3 * time.Second,
}

// The account name of an approved computer. The only other one is pairUser.
const connectUser = "connect"

type server struct {
	lim      limits
	report   *reporter
	setup    bool // set before anyone connects
	config   *ssh.ServerConfig
	public   ssh.PublicKey
	listener net.Listener
	slots    chan struct{}
	// Logins as "pair".
	pairSlots chan struct{}
	// Connections through the opened ports.
	streams chan struct{}

	mu       sync.Mutex
	devices  map[string]device // by public key (wire form)
	sessions map[string]*session
	// Keys with a login that waits for an older session to answer or end.
	takeovers map[string]bool
	// Every open connection, logged in or not.
	conns    map[net.Conn]struct{}
	last     uint64
	failed   []time.Time
	reported time.Time
	skipped  int
	stopped  bool
	invited  *invitation
	pending  *pairing
	quit     chan struct{} // closed with stopped
	work     sync.WaitGroup
}

type session struct {
	number uint64
	device string
	key    string
	conn   *ssh.ServerConn
	ports  *forwards     // nil for a computer that pairs
	gone   chan struct{} // closed when its ports are closed too
	list   chan []approvedService
	setup  chan string

	mu     sync.Mutex
	probe  chan struct{} // closed when the question in flight is answered
	reason string
}

func newServer(seed secret, devices map[string]device, lim limits, report *reporter) (*server, error) {
	if len(seed) != ed25519.SeedSize {
		return nil, errors.New("the identity is not an Ed25519 seed")
	}
	signer, err := ssh.NewSignerFromKey(ed25519.NewKeyFromSeed(seed))
	if err != nil {
		return nil, errors.New("the identity can't be used")
	}
	s := &server{
		lim: lim, report: report, devices: devices, public: signer.PublicKey(),
		slots:     make(chan struct{}, lim.waiting),
		pairSlots: make(chan struct{}, lim.pairAtOnce),
		streams:   make(chan struct{}, lim.allStreams),
		takeovers: map[string]bool{},
		sessions:  map[string]*session{}, conns: map[net.Conn]struct{}{},
		quit: make(chan struct{}),
	}
	s.config = &ssh.ServerConfig{
		Config: ssh.Config{
			KeyExchanges: []string{ssh.KeyExchangeMLKEM768X25519, ssh.KeyExchangeCurve25519},
			Ciphers:      []string{ssh.CipherChaCha20Poly1305, ssh.CipherAES256GCM, ssh.CipherAES128GCM},
			MACs:         []string{ssh.HMACSHA256ETM, ssh.HMACSHA512ETM},
		},
		// A key is the only way in: no password, no keyboard-interactive, no
		// certificate, and "none" is refused.
		PublicKeyAuthAlgorithms: []string{ssh.KeyAlgoED25519},
		PublicKeyCallback:       s.checkKey,
		MaxAuthTries:            lim.keyTries,
		ServerVersion:           "SSH-2.0-TunnelsConnect",
	}
	s.config.AddHostKey(signer)
	return s, nil
}

// checkKey runs before the other side has proven that it holds the key, so
// nothing but the answer may depend on it. The library hands back the
// permissions of the key that was proven.
func (s *server) checkKey(c ssh.ConnMetadata, k ssh.PublicKey) (*ssh.Permissions, error) {
	if k.Type() != ssh.KeyAlgoED25519 {
		return nil, errors.New("key type")
	}
	s.mu.Lock()
	key := string(k.Marshal())
	_, known := s.devices[key]
	welcome := known && c.User() == connectUser || c.User() == pairUser && s.mayPair(key)
	s.mu.Unlock()
	if !welcome {
		return nil, unknownKey{ssh.FingerprintSHA256(k)}
	}
	return &ssh.Permissions{ExtraData: map[any]any{keyData{}: key}}, nil
}

type keyData struct{}

type unknownKey struct{ fingerprint string }

func (unknownKey) Error() string { return "unknown key" }

// plainTCP listens without Multipath TCP, which Go would use: nobody here
// needs that much more of the kernel.
func plainTCP() *net.ListenConfig {
	var c net.ListenConfig
	c.SetMultipathTCP(false)
	return &c
}

// listen opens the one address it was given, and never another one.
func (s *server) listen(a netip.AddrPort) error {
	network := "tcp4"
	if a.Addr().Is6() {
		network = "tcp6"
	}
	l, err := plainTCP().Listen(context.Background(), network, a.String())
	if err != nil {
		return err
	}
	s.listener = l
	return nil
}

func listenProblem(err error) string {
	switch {
	case errors.Is(err, syscall.EADDRINUSE):
		return "port-in-use"
	case errors.Is(err, syscall.EADDRNOTAVAIL):
		return "address-missing"
	case errors.Is(err, syscall.EACCES), errors.Is(err, syscall.EPERM):
		return "not-allowed"
	}
	return "listen-failed"
}

// serve accepts connections until close.
func (s *server) serve() error {
	for {
		c, err := s.listener.Accept()
		if err != nil {
			s.mu.Lock()
			stopped := s.stopped
			s.mu.Unlock()
			if stopped {
				return nil
			}
			if errors.Is(err, syscall.EMFILE) || errors.Is(err, syscall.ENFILE) || errors.Is(err, syscall.ECONNABORTED) {
				time.Sleep(100 * time.Millisecond)
				continue
			}
			return err
		}
		select {
		case s.slots <- struct{}{}:
			if !s.track(c) {
				<-s.slots
				c.Close()
				continue
			}
			go s.handle(c)
		default:
			c.Close()
			s.refused(event{Reason: "busy", From: from(c)})
		}
	}
}

func (s *server) track(c net.Conn) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.stopped {
		return false
	}
	s.conns[c] = struct{}{}
	s.work.Add(1)
	return true
}

func (s *server) handle(c net.Conn) {
	defer s.work.Done()
	defer func() {
		c.Close()
		s.mu.Lock()
		delete(s.conns, c)
		s.mu.Unlock()
	}()
	conn, chans, reqs, key, ok := s.login(c)
	<-s.slots
	if !ok {
		return
	}
	if conn.User() != connectUser {
		s.pair(conn, chans, reqs, key)
		return
	}
	se, problem := s.admit(conn, key)
	if problem != "" {
		drain(chans, reqs)
		conn.Close()
		e := event{Reason: problem, From: from(c), Fingerprint: fingerprint(key)}
		if problem == "already-connected" || problem == "encryption" {
			// Two computers may have the same key, and one that is kept out
			// for its encryption can be helped: the owner has to know whose.
			s.mu.Lock()
			e.Device = s.devices[key].id
			s.mu.Unlock()
		}
		s.refused(e)
		return
	}
	done := make(chan struct{})
	go se.watch(s.lim, done)
	go s.services(se, chans)
	se.requests(reqs, s.lim.refusals)
	close(done)
	conn.Close()
	se.ports.end()
	s.leave(se)
	close(se.gone)
}

// login does the key exchange and the login, within the time limit.
func (s *server) login(c net.Conn) (*ssh.ServerConn, <-chan ssh.NewChannel, <-chan *ssh.Request, string, bool) {
	if s.tooManyFailures() {
		select {
		case <-time.After(s.lim.slowDown):
		case <-s.quit:
		}
	}
	c.SetDeadline(time.Now().Add(s.lim.loginTime))
	conn, chans, reqs, err := ssh.NewServerConn(c, s.config)
	if err != nil {
		s.loginFailed(c, err)
		return nil, nil, nil, "", false
	}
	c.SetDeadline(time.Time{})
	key, _ := conn.Permissions.ExtraData[keyData{}].(string)
	return conn, chans, reqs, key, true
}

func (s *server) loginFailed(c net.Conn, err error) {
	var auth *ssh.ServerAuthError
	if !errors.As(err, &auth) {
		// It hung up, or never spoke SSH. A port scan or a health check looks
		// like this too.
		s.refused(event{Reason: "no-login", From: from(c)})
		return
	}
	s.mu.Lock()
	s.failed = append(s.failed, time.Now())
	if len(s.failed) > s.lim.failures {
		s.failed = s.failed[1:]
	}
	s.mu.Unlock()
	e := event{Reason: "login-refused", From: from(c)}
	for _, one := range auth.Errors {
		var k unknownKey
		if errors.As(one, &k) {
			e.Reason, e.Fingerprint = "unknown-key", k.fingerprint
		}
	}
	s.refused(e)
}

func (s *server) tooManyFailures() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.failed) >= s.lim.failures && time.Since(s.failed[0]) < s.lim.failWindow
}

// exchange says how the keys of a connection were agreed on.
func exchange(conn *ssh.ServerConn) string {
	if c, ok := conn.Conn.(ssh.AlgorithmsConnMetadata); ok {
		return c.Algorithms().KeyExchange
	}
	return ""
}

// tooWeak says whether the owner asks this device for more than the
// connection has.
func (d device) tooWeak(conn *ssh.ServerConn) bool {
	return d.quantum && exchange(conn) != ssh.KeyExchangeMLKEM768X25519
}

// admit starts the session, unless the key was removed while it logged in or
// a session with the same key is still alive.
func (s *server) admit(conn *ssh.ServerConn, key string) (*session, string) {
	s.mu.Lock()
	if s.devices[key].tooWeak(conn) {
		s.mu.Unlock()
		return nil, "encryption"
	}
	old := s.sessions[key]
	if old != nil && s.takeovers[key] {
		s.mu.Unlock()
		return nil, "busy" // one at a time waits for the old session's answer
	}
	if old != nil {
		s.takeovers[key] = true
		defer func() {
			s.mu.Lock()
			delete(s.takeovers, key)
			s.mu.Unlock()
		}()
	}
	s.mu.Unlock()
	if old != nil {
		if old.answers(s.lim.takeover) {
			return nil, "already-connected"
		}
		old.end("replaced")
		// Its ports have to be free for the new one.
		select {
		case <-old.gone:
		case <-time.After(s.lim.takeover):
			return nil, "already-connected"
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	d, known := s.devices[key]
	if !known || s.stopped {
		return nil, "unknown-key"
	}
	if d.tooWeak(conn) {
		return nil, "encryption"
	}
	if now := s.sessions[key]; now != nil && now != old {
		// Another login with this key got here first.
		return nil, "already-connected"
	}
	s.last++
	se := &session{number: s.last, device: d.id, key: key, conn: conn, gone: make(chan struct{}), list: make(chan []approvedService, 1),
		setup: make(chan string, s.lim.setupParts)}
	se.ports = newForwards(s, se)
	se.news(d.services)
	s.sessions[key] = se
	s.report.send(event{Event: "connected", Device: d.id, Session: se.number, From: from(conn), Exchange: exchange(conn)})
	return se, ""
}

func (s *server) leave(se *session) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sessions[se.key] == se {
		delete(s.sessions, se.key)
	}
	s.report.send(event{Event: "disconnected", Device: se.device, Session: se.number, Reason: se.why()})
}

// setDevices replaces the list. A session whose key is no longer on it ends
// at once, and so does a port that is no longer approved, and a session whose
// encryption is no longer enough.
func (s *server) setDevices(devices map[string]device) {
	s.mu.Lock()
	s.devices = devices
	var gone, weak, stay []*session
	for key, se := range s.sessions {
		if devices[key].id != se.device {
			gone = append(gone, se)
		} else if devices[key].tooWeak(se.conn) {
			weak = append(weak, se)
		} else {
			stay = append(stay, se)
		}
	}
	s.mu.Unlock()
	for _, se := range gone {
		se.end("revoked")
		se.ports.shut() // before the app hears that the list is in force
	}
	for _, se := range weak {
		se.end("encryption")
		se.ports.shut()
	}
	for _, se := range stay {
		se.ports.keep(devices[se.key].ports)
		se.news(devices[se.key].services)
	}
}

// approved says whether the owner approved this port for this key.
func (s *server) approved(key string, port uint16) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return !s.stopped && s.devices[key].ports[port]
}

// close stops listening, ends every connection and waits for them.
func (s *server) close() {
	s.mu.Lock()
	s.stopped = true
	close(s.quit)
	s.closeInvitation("stopped")
	s.dropPending("stopped")
	open := make([]net.Conn, 0, len(s.conns))
	for c := range s.conns {
		open = append(open, c)
	}
	for _, se := range s.sessions {
		se.because("stopped")
	}
	s.mu.Unlock()
	s.listener.Close()
	for _, c := range open {
		c.Close()
	}
	// The program ends next, whatever another computer still holds up.
	done := make(chan struct{})
	go func() {
		s.work.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(s.lim.closeTime):
	}
}

// refused reports a refusal, at most one every refusedEvery: someone who
// keeps knocking must not be able to flood the app.
func (s *server) refused(e event) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if time.Since(s.reported) < s.lim.refusedEvery {
		s.skipped++
		return
	}
	e.Event, e.Skipped = "refused", s.skipped
	s.reported, s.skipped = time.Now(), 0
	s.report.send(e)
}

// because sets why the session ends. The first reason stays.
func (se *session) because(reason string) {
	se.mu.Lock()
	defer se.mu.Unlock()
	if se.reason == "" {
		se.reason = reason
	}
}

func (se *session) why() string {
	se.mu.Lock()
	defer se.mu.Unlock()
	if se.reason == "" {
		return "closed"
	}
	return se.reason
}

func (se *session) end(reason string) {
	se.because(reason)
	se.conn.Close()
}

// answers asks the other side for a sign of life. One question is in flight
// at a time; a second caller waits for the same answer.
func (se *session) answers(within time.Duration) bool {
	se.mu.Lock()
	p := se.probe
	if p == nil {
		p = make(chan struct{})
		se.probe = p
		go func() {
			// Any answer will do, "no" included.
			if _, _, err := se.conn.SendRequest("keepalive@openssh.com", true, nil); err != nil {
				return
			}
			se.mu.Lock()
			se.probe = nil
			se.mu.Unlock()
			close(p)
		}()
	}
	se.mu.Unlock()
	select {
	case <-p:
		return true
	case <-time.After(within):
		return false
	}
}

func (se *session) watch(lim limits, done <-chan struct{}) {
	for {
		select {
		case <-done:
			return
		case <-time.After(lim.aliveEvery):
		}
		if !se.answers(lim.aliveEvery * time.Duration(lim.aliveMisses-1)) {
			se.end("no-answer")
			return
		}
	}
}

// requests answers what the other side asks for until the connection ends.
// Only an approved port is ever granted: there is no shell, command or file.
func (se *session) requests(reqs <-chan *ssh.Request, most int) {
	n := 0
	for r := range reqs {
		alive := r.Type == "keepalive@openssh.com"
		ok := false
		if se.ports != nil && (r.Type == "tcpip-forward" || r.Type == "cancel-tcpip-forward") {
			ok = se.ports.request(r)
		}
		if r.WantReply {
			r.Reply(ok, nil)
		}
		if n++; !alive && n > most {
			se.end("too-many-requests")
		}
		if alive {
			n--
		}
	}
}

// drain reads what nobody will answer. A connection whose requests are not
// read never notices that it was closed.
func drain(chans <-chan ssh.NewChannel, reqs <-chan *ssh.Request) {
	go func() {
		for c := range chans {
			c.Reject(ssh.Prohibited, "not allowed")
		}
	}()
	if reqs != nil {
		go ssh.DiscardRequests(reqs)
	}
}

func refuseChannels(se *session, chans <-chan ssh.NewChannel, most int) {
	n := 0
	for c := range chans {
		c.Reject(ssh.Prohibited, "not allowed")
		if n++; n > most {
			se.end("too-many-requests")
		}
	}
}

func from(c interface{ RemoteAddr() net.Addr }) string {
	if a, ok := c.RemoteAddr().(*net.TCPAddr); ok {
		return a.AddrPort().Addr().Unmap().String()
	}
	return ""
}

func fingerprint(wire string) string {
	k, err := ssh.ParsePublicKey([]byte(wire))
	if err != nil {
		return fmt.Sprintf("unreadable key (%d bytes)", len(wire))
	}
	return ssh.FingerprintSHA256(k)
}
