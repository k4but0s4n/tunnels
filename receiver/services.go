package main

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"time"

	"golang.org/x/crypto/ssh"
)

// The services message. A connected computer may open one session channel and
// name this command, with what it offers behind it. It runs nothing: the
// offer goes to the app, and the lines that come back say which services are
// approved and on which port, again each time that changes.
const servicesCommand = "tunnels-connect-services"

// approvedService is a service and the port here that leads to it.
type approvedService struct {
	service
	At uint16 `json:"at"`
}

type servicesNews struct {
	Services []approvedService `json:"services"`
	// This computer can keep the same setup: setupPart lines may follow.
	Setup int `json:"setup,omitempty"`
}

// setupPart is a line in either direction, after both sides said they can:
// a piece of a message between the two apps. It is passed on unread.
type setupPart struct {
	Setup string `json:"setup"`
}

// The longest part, in base64, and the longest line that holds one.
const (
	maxSetupPart = 8 << 10
	maxSetupLine = maxSetupPart + 64
)

func isSetupPart(s string) bool {
	if s == "" || len(s) > maxSetupPart {
		return false
	}
	_, err := base64.StdEncoding.Strict().DecodeString(s)
	return err == nil
}

type offer struct {
	Version  int       `json:"version"`
	Services []service `json:"services"`
}

// readOffer reads the command. The offer is base64, so that ssh and any
// shell on the way leave it alone.
func readOffer(command string) ([]service, error) {
	name, coded, _ := strings.Cut(command, " ")
	if name != servicesCommand || len(coded) > 2*maxPairLine {
		return nil, errors.New("not the services command")
	}
	b, err := base64.StdEncoding.Strict().DecodeString(coded)
	if err != nil {
		return nil, err
	}
	var o offer
	d := json.NewDecoder(bytes.NewReader(b))
	d.DisallowUnknownFields()
	if err := d.Decode(&o); err != nil || d.More() {
		return nil, errors.New("not an offer")
	}
	if o.Version != protocolVersion {
		return nil, errors.New("another version")
	}
	return o.Services, checkServices(o.Services)
}

// news gives the session the newest list, in place of one that it hasn't
// sent yet.
func (se *session) news(l []approvedService) {
	se.mu.Lock()
	defer se.mu.Unlock()
	select {
	case <-se.list:
	default:
	}
	se.list <- l
}

// services serves the one session channel until the connection ends.
func (s *server) services(se *session, chans <-chan ssh.NewChannel) {
	var offered []service
	ch := s.commandChannel(se, chans, func(command string) bool {
		o, err := readOffer(command)
		offered = o
		return err == nil
	})
	if ch == nil {
		refuseChannels(se, chans, s.lim.refusals)
		return
	}
	defer ch.Close()
	s.report.send(event{Event: "offer", Device: se.device, Session: se.number, Services: offered})
	out := json.NewEncoder(ch)
	can := 0
	if s.setup {
		can = 1
		go s.readSetup(se, ch)
	}
	for {
		select {
		case l := <-se.list:
			if l == nil {
				l = []approvedService{}
			}
			if out.Encode(servicesNews{l, can}) != nil {
				return
			}
		case part := <-se.setup:
			if out.Encode(setupPart{part}) != nil {
				return
			}
		case <-se.gone:
			return
		}
	}
}

// sendSetup passes a part on. One that finds no room is dropped: the other
// app sees that the message is not whole, and gets a new one later.
func (s *server) sendSetup(session uint64, part string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, se := range s.sessions {
		if se.number == session {
			select {
			case se.setup <- part:
			default:
			}
			return
		}
	}
}

// readSetup reports what the computer sends, up to a limit. Anything that is
// not exactly a part ends the session.
func (s *server) readSetup(se *session, ch io.Reader) {
	lines := bufio.NewReaderSize(ch, maxSetupLine)
	since, sent := time.Now(), 0
	for {
		line, err := lines.ReadSlice('\n')
		if errors.Is(err, bufio.ErrBufferFull) {
			se.end("bad-message")
			return
		}
		if err != nil {
			return
		}
		var p setupPart
		d := json.NewDecoder(bytes.NewReader(line))
		d.DisallowUnknownFields()
		if d.Decode(&p) != nil || d.More() || !isSetupPart(p.Setup) {
			se.end("bad-message")
			return
		}
		if time.Since(since) > s.lim.setupWindow {
			since, sent = time.Now(), 0
		}
		if sent += len(p.Setup); sent > s.lim.setupBytes {
			se.end("too-many-requests")
			return
		}
		s.report.send(event{Event: "setup", Device: se.device, Session: se.number, Data: p.Setup})
	}
}
