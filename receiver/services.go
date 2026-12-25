package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"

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
	for {
		select {
		case l := <-se.list:
			if l == nil {
				l = []approvedService{}
			}
			if out.Encode(servicesNews{l}) != nil {
				return
			}
		case <-se.gone:
			return
		}
	}
}
