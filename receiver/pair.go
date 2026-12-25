package main

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/crypto/ssh"
)

// Pairing. While an invitation is open, any computer may log in as "pair"
// with a key of its own. It can do one thing: send one message that proves it
// holds the invitation. Then it waits for the owner's answer. Its key opens
// nothing until the owner approves it and the app puts it on the list.

const (
	pairUser = "pair"
	// The one command that a pairing login may ask for. It runs nothing.
	pairCommand = "tunnels-connect-pair"
	// The longest line from a computer that pairs.
	maxPairLine = 4 << 10
	// 128 random bits.
	tokenSize = 16
	// Services one computer may offer.
	maxServices = 16
)

// An invitation. Only the token's hash is kept.
type invitation struct {
	hash  [sha256.Size]byte
	until time.Time
	tries int
	timer *time.Timer
}

// pairing is a computer that showed the token and waits for the owner.
type pairing struct {
	number uint64
	key    string
	answer chan answer // holds one
	gone   bool        // no longer waits; guarded by server.mu
}

type answer struct {
	approve bool
	name    string
	ports   []int
}

// What the other computer sends.
type pairRequest struct {
	Version int    `json:"version"`
	Token   secret `json:"token"`
	Name    string `json:"name"`
	// "linux" or "macos", as it says.
	System   string    `json:"system"`
	Services []service `json:"services"`
}

// A service the other computer offers. Its host and port are what that
// computer says: this side can't see where a forward ends.
type service struct {
	Name string `json:"name"`
	Host string `json:"host"`
	Port int    `json:"port"`
}

// What it gets back, one line each.
type pairReply struct {
	Status string `json:"status"` // waiting, approved or refused
	Reason string `json:"reason,omitempty"`
	// approved: this Mac's name, and the local port of each service offered,
	// in the same order. 0 is a service that the owner left out.
	Name  string `json:"name,omitempty"`
	Ports []int  `json:"ports,omitempty"`
}

// invite opens an invitation and closes the one before it.
func (s *server) invite(token secret, lasts time.Duration) error {
	if len(token) != tokenSize || lasts <= 0 || lasts > s.lim.inviteAtMost {
		return errors.New("not an invitation")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closeInvitation("replaced")
	s.dropPending("replaced")
	// The timer stands still while the Mac sleeps, so the end is also kept as
	// clock time (that is what Round does).
	i := &invitation{hash: sha256.Sum256(token), until: time.Now().Add(lasts).Round(0)}
	i.timer = time.AfterFunc(lasts, func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.invited == i {
			s.closeInvitation("expired")
		}
	})
	s.invited = i
	s.report.send(event{Event: "invited"})
	return nil
}

func (s *server) uninvite() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closeInvitation("cancelled")
	s.dropPending("cancelled")
}

// closeInvitation needs the lock.
func (s *server) closeInvitation(reason string) {
	if s.invited == nil {
		return
	}
	s.invited.timer.Stop()
	s.invited = nil
	s.report.send(event{Event: "invitation-closed", Reason: reason})
}

// dropPending refuses the computer that waits, if any. It needs the lock.
func (s *server) dropPending(reason string) {
	p := s.pending
	if p == nil {
		return
	}
	s.pending = nil
	p.gone = true
	p.answer <- answer{}
	s.report.send(event{Event: "pairing-ended", Request: p.number, Reason: reason})
}

// decide passes the owner's answer on. The app puts an approved key on the
// list first; approving one that is not there is an error.
func (s *server) decide(number uint64, a answer) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.pending
	if p == nil || p.number != number {
		return nil // it stopped waiting, and the app has been told
	}
	if a.approve && s.devices[p.key].id == "" {
		return errors.New("approved a key that is not on the list")
	}
	if !a.approve {
		s.dropPending("refused")
		return nil
	}
	select {
	case p.answer <- a:
	default: // answered already
	}
	return nil
}

// mayPair says whether a login as "pair" is open to this key now. It needs
// the lock.
func (s *server) mayPair(key string) bool {
	return s.invited != nil && time.Now().Before(s.invited.until) && s.devices[key].id == ""
}

// redeem checks the token. The right one closes the invitation at once, so it
// works once whatever happens next.
func (s *server) redeem(token secret, key string) (*pairing, bool) {
	hash := sha256.Sum256(token)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.stopped || !s.mayPair(key) {
		return nil, false
	}
	if subtle.ConstantTimeCompare(hash[:], s.invited.hash[:]) != 1 {
		if s.invited.tries++; s.invited.tries >= s.lim.tokenTries {
			s.closeInvitation("too-many-tries")
		}
		return nil, false
	}
	s.closeInvitation("used")
	s.last++
	s.pending = &pairing{number: s.last, key: key, answer: make(chan answer, 2)}
	return s.pending, true
}

// pair serves one login as "pair" from start to end.
func (s *server) pair(conn *ssh.ServerConn, chans <-chan ssh.NewChannel, reqs <-chan *ssh.Request, key string) {
	defer conn.Close()
	select {
	case s.pairSlots <- struct{}{}:
		defer func() { <-s.pairSlots }()
	default:
		drain(chans, reqs)
		s.refused(event{Reason: "busy", From: from(conn), Fingerprint: fingerprint(key)})
		return
	}
	// No longer than this whatever the other side does. An answer from the
	// owner may take most of it.
	end := time.AfterFunc(s.lim.pairAtMost, func() { conn.Close() })
	defer end.Stop()
	// It must send its message soon; only the wait for the owner is long.
	hurry := time.AfterFunc(s.lim.loginTime, func() { conn.Close() })
	defer hurry.Stop()

	se := &session{conn: conn}
	go se.requests(reqs, s.lim.refusals)
	ch := s.commandChannel(se, chans, func(c string) bool { return c == pairCommand })
	if ch == nil {
		drain(chans, nil)
		s.refused(event{Reason: "no-token", From: from(conn), Fingerprint: fingerprint(key)})
		return
	}
	defer ch.Close()
	lines := bufio.NewReaderSize(io.LimitReader(ch, 2*maxPairLine), maxPairLine)
	reply := func(r pairReply) bool { return json.NewEncoder(ch).Encode(r) == nil }

	m, err := readPairRequest(lines)
	defer m.Token.wipe()
	if err != nil {
		reply(pairReply{Status: "refused", Reason: "not-understood"})
		s.refused(event{Reason: "bad-message", From: from(conn), Fingerprint: fingerprint(key)})
		return
	}
	p, ok := s.redeem(m.Token, key)
	if !ok {
		reply(pairReply{Status: "refused", Reason: "invitation"})
		s.refused(event{Reason: "wrong-token", From: from(conn), Fingerprint: fingerprint(key)})
		return
	}
	hurry.Stop()
	s.mu.Lock()
	if !p.gone {
		s.report.send(event{Event: "pairing", Request: p.number, From: from(conn), Fingerprint: fingerprint(key),
			Key: authorizedLine(key), Name: m.Name, System: m.System, Services: m.Services})
	}
	s.mu.Unlock()

	left := make(chan struct{})
	go func() { conn.Wait(); close(left) }()
	reply(pairReply{Status: "waiting"})
	var a answer
	select {
	case a = <-p.answer:
	case <-left:
		s.pairEnded(p, "left")
		return
	}
	if !a.approve {
		reply(pairReply{Status: "refused", Reason: "owner"})
		return
	}
	if len(a.ports) != len(m.Services) {
		a.ports = make([]int, len(m.Services))
	}
	// Both sides keep the pairing only once the other one has it too: the
	// app takes the key off the list again unless this ends in "paired".
	hurry = time.AfterFunc(s.lim.loginTime, func() { conn.Close() })
	defer hurry.Stop()
	if reply(pairReply{Status: "approved", Name: a.name, Ports: a.ports}) {
		if line, err := lines.ReadSlice('\n'); err == nil && string(line) == "saved\n" && s.pairDone(p) {
			reply(pairReply{Status: "done"})
			return
		}
	}
	s.pairEnded(p, "left")
}

// pairDone reports a finished pairing, unless it was dropped meanwhile.
func (s *server) pairDone(p *pairing) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if p.gone {
		return false
	}
	p.gone, s.pending = true, nil
	s.report.send(event{Event: "paired", Request: p.number})
	return true
}

func (s *server) pairEnded(p *pairing, reason string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.pending == p {
		s.dropPending(reason)
	}
}

// commandChannel waits for the one session a login may open, with the one
// command it may name. Everything else is refused.
func (s *server) commandChannel(se *session, chans <-chan ssh.NewChannel, known func(string) bool) ssh.Channel {
	n := 0
	for c := range chans {
		if n++; n > s.lim.refusals {
			break
		}
		if c.ChannelType() != "session" {
			c.Reject(ssh.Prohibited, "not allowed")
			continue
		}
		ch, reqs, err := c.Accept()
		if err != nil {
			return nil
		}
		go refuseChannels(se, chans, s.lim.refusals)
		for r := range reqs {
			var x struct{ Command string }
			ok := r.Type == "exec" && ssh.Unmarshal(r.Payload, &x) == nil && known(x.Command)
			if r.WantReply {
				r.Reply(ok, nil)
			}
			if ok {
				go se.requests(reqs, s.lim.refusals)
				return ch
			}
			if n++; n > s.lim.refusals {
				break
			}
		}
		go ssh.DiscardRequests(reqs)
		ch.Close()
		return nil
	}
	return nil
}

func readPairRequest(r *bufio.Reader) (pairRequest, error) {
	var m pairRequest
	line, err := r.ReadSlice('\n')
	defer clear(line)
	if err != nil {
		return m, errors.New("no message")
	}
	d := json.NewDecoder(bytes.NewReader(line))
	d.DisallowUnknownFields()
	if d.Decode(&m) != nil || d.More() {
		return m, errors.New("not a message")
	}
	if m.Version != protocolVersion || !isLabel(m.Name, 64) || (m.System != "linux" && m.System != "macos") || checkServices(m.Services) != nil {
		return m, errors.New("not a message")
	}
	return m, nil
}

func checkServices(l []service) error {
	if len(l) > maxServices {
		return errors.New("too many services")
	}
	for _, v := range l {
		if !isLabel(v.Name, 32) || !isHost(v.Host) || v.Port < 1 || v.Port > 65535 {
			return errors.New("not a service")
		}
	}
	return nil
}

// isLabel accepts a short name of visible characters and single spaces.
func isLabel(s string, most int) bool {
	if s == "" || !utf8.ValidString(s) || utf8.RuneCountInString(s) > most || s[0] == ' ' || s[len(s)-1] == ' ' {
		return false
	}
	for _, r := range s {
		if !unicode.IsPrint(r) {
			return false
		}
	}
	return true
}

func isHost(s string) bool {
	if s == "" || len(s) > 253 {
		return false
	}
	if net.ParseIP(s) != nil {
		return true
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '.' || r == '-' || r == '_') {
			return false
		}
	}
	return s[0] != '-'
}
