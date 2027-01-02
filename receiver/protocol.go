package main

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"sync"

	"golang.org/x/crypto/ssh"
)

// The app and this program talk over this program's standard input and
// output: one JSON object per line, in both directions. Only the app holds
// the other ends. See docs/connect/decision.md.

const (
	protocolVersion = 1
	// The longest line the app may send. Sixteen devices fit many times over.
	maxLine = 64 << 10
	// Paired computers, and so sessions, at once.
	maxDevices = 16
)

// secret holds bytes that must never be printed. Every way of formatting it
// gives "hidden".
type secret []byte

func (secret) String() string               { return "hidden" }
func (secret) GoString() string             { return "hidden" }
func (secret) Format(f fmt.State, _ rune)   { io.WriteString(f, "hidden") }
func (secret) MarshalJSON() ([]byte, error) { return []byte(`"hidden"`), nil }

func (s *secret) UnmarshalJSON(b []byte) error {
	var text string
	if json.Unmarshal(b, &text) != nil {
		return errors.New("not a string")
	}
	raw, err := base64.StdEncoding.Strict().DecodeString(text)
	if err != nil {
		// Not err itself: it quotes where the input went wrong.
		return errors.New("not base64")
	}
	*s = raw
	return nil
}

func (s secret) wipe() { clear(s) }

// A command from the app.
type command struct {
	Command string `json:"command"`
	// start only
	Version  int    `json:"version,omitempty"`
	Identity secret `json:"identity,omitempty"`
	Listen   string `json:"listen,omitempty"`
	// Set only after the person confirmed listening on every network.
	EveryNetwork bool `json:"everyNetwork,omitempty"`
	// The app can keep the same setup on its computers: they may be told.
	Setup bool `json:"setup,omitempty"`
	// start and devices
	Devices []deviceEntry `json:"devices,omitempty"`
	// invite
	Token   secret `json:"token,omitempty"`
	Seconds int    `json:"seconds,omitempty"`
	// answer: the number from the pairing event
	Request uint64 `json:"request,omitempty"`
	Approve bool   `json:"approve,omitempty"`
	Name    string `json:"name,omitempty"`
	Ports   []int  `json:"ports,omitempty"`
	// setup: a part of a message for one session, in base64
	Session uint64 `json:"session,omitempty"`
	Data    string `json:"data,omitempty"`
}

type deviceEntry struct {
	ID  string `json:"id"`
	Key string `json:"key"`
	// What the owner approved for it: each service it offers, and the port
	// on 127.0.0.1 here that leads to it.
	Services []approvedService `json:"services,omitempty"`
	// It gets in only with post-quantum encryption.
	PostQuantum bool `json:"postQuantum,omitempty"`
}

// device is a computer that may connect.
type device struct {
	id       string
	ports    map[uint16]bool
	services []approvedService
	quantum  bool // only with post-quantum encryption
}

// readCommand reads one line. An unknown field or command is an error: a
// command that is only half understood must not run.
func readCommand(r *bufio.Reader) (command, error) {
	var c command
	line, err := r.ReadSlice('\n')
	if errors.Is(err, bufio.ErrBufferFull) {
		return c, errors.New("line too long")
	}
	if err != nil {
		return c, err // the app is gone
	}
	defer clear(line)
	d := json.NewDecoder(bytes.NewReader(line))
	d.DisallowUnknownFields()
	if err := d.Decode(&c); err != nil {
		// The error may quote the input, so it is not passed on.
		return c, errors.New("not a command")
	}
	if d.More() {
		return c, errors.New("more than one command on a line")
	}
	return c, nil
}

// parseListen accepts one exact IP address and port, never a name.
func parseListen(s string, everyNetwork bool) (netip.AddrPort, error) {
	a, err := netip.ParseAddrPort(s)
	if err != nil {
		return a, errors.New("listen needs one IP address and port")
	}
	// ::ffff:0.0.0.0 is 0.0.0.0.
	a = netip.AddrPortFrom(a.Addr().Unmap(), a.Port())
	switch {
	case a.Port() < 1024:
		return a, errors.New("listen needs a port from 1024")
	case a.Addr().IsMulticast():
		return a, errors.New("listen can't use a multicast address")
	case a.Addr().IsUnspecified() && !everyNetwork:
		return a, errors.New("listening on every network was not confirmed")
	}
	return a, nil
}

// parseDevices turns the app's list into keys to accept. The map's key is the
// public key's wire form.
func parseDevices(list []deviceEntry) (map[string]device, error) {
	if len(list) > maxDevices {
		return nil, errors.New("too many devices")
	}
	keys, ids, taken := map[string]device{}, map[string]bool{}, map[uint16]bool{}
	for _, d := range list {
		if d.ID == "" || len(d.ID) > 64 {
			return nil, errors.New("a device has no usable id")
		}
		k, _, options, rest, err := ssh.ParseAuthorizedKey([]byte(d.Key))
		if err != nil || len(options) > 0 || len(rest) > 0 || k.Type() != ssh.KeyAlgoED25519 {
			return nil, errors.New("a device's key is not one Ed25519 public key")
		}
		wire := string(k.Marshal())
		if keys[wire].id != "" || ids[d.ID] {
			return nil, errors.New("a device is listed twice")
		}
		var services []service
		ports := map[uint16]bool{}
		for _, v := range d.Services {
			if v.At < 1024 || taken[v.At] {
				return nil, errors.New("a port is wrong or listed twice")
			}
			taken[v.At], ports[v.At] = true, true
			services = append(services, v.service)
		}
		if err := checkServices(services); err != nil {
			return nil, err
		}
		keys[wire], ids[d.ID] = device{d.ID, ports, d.Services, d.PostQuantum}, true
	}
	return keys, nil
}

// An event for the app. It holds public keys and fingerprints only. Name,
// System and Services are the other computer's own words, from one that
// showed the token or that is approved; nothing else here is.
type event struct {
	Event string `json:"event"`
	// listening
	Version int    `json:"version,omitempty"`
	Address string `json:"address,omitempty"`
	HostKey string `json:"hostKey,omitempty"`
	// connected, disconnected, refused
	Device      string `json:"device,omitempty"`
	Session     uint64 `json:"session,omitempty"`
	From        string `json:"from,omitempty"`
	Exchange    string `json:"exchange,omitempty"` // connected: how the keys were agreed on
	Fingerprint string `json:"fingerprint,omitempty"`
	Reason      string `json:"reason,omitempty"`
	// refused: how many like it were left out since the last one
	Skipped int `json:"skipped,omitempty"`
	// service: open, available, unreachable, closed or refused, and "ssh"
	// when that is what answered
	Port   uint16 `json:"port,omitempty"`
	State  string `json:"state,omitempty"`
	Speaks string `json:"speaks,omitempty"`
	// pairing, paired and pairing-ended. Services also in offer.
	Request  uint64    `json:"request,omitempty"`
	Key      string    `json:"key,omitempty"`
	Name     string    `json:"name,omitempty"`
	System   string    `json:"system,omitempty"`
	Services []service `json:"services,omitempty"`
	// setup: what an approved computer sent, in base64. Not looked at here.
	Data string `json:"data,omitempty"`
}

// reporter writes events, one line each.
type reporter struct {
	mu  sync.Mutex
	out *json.Encoder
}

func newReporter(w io.Writer) *reporter {
	out := json.NewEncoder(w)
	out.SetEscapeHTML(false) // plain JSON, and no longer than what came in
	return &reporter{out: out}
}

func (r *reporter) send(e event) {
	r.mu.Lock()
	defer r.mu.Unlock()
	// A failed write means that the app is gone; standard input says so too.
	_ = r.out.Encode(e)
}
