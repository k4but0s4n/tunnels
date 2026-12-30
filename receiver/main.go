// tunnels-receiver is the side of Tunnels Connect that others connect to: it
// accepts logins from the computers its owner approved, and nothing else.
//
// The Tunnels app, or tunnelsd on Linux, starts it and holds the other ends
// of its standard input and output. When the app goes away, so does it. It
// takes no arguments and reads no environment variable and no file.
package main

import (
	"bufio"
	"encoding/base64"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
	"time"

	"golang.org/x/crypto/ssh"
)

func main() {
	if len(os.Args) > 1 {
		fmt.Fprintln(os.Stderr, "tunnels-receiver is started by the Tunnels app and takes no arguments.")
		os.Exit(2)
	}
	if err := harden(); err != nil {
		// Others can reach this program, so it doesn't run without its locks.
		fmt.Fprintln(os.Stderr, "tunnels-receiver:", err)
		newReporter(os.Stdout).send(event{Event: "failed", Reason: "bad-sandbox"})
		os.Exit(1)
	}
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	gone := make(chan struct{})
	go watchParent(gone)
	quit := make(chan struct{})
	go func() {
		select {
		case <-stop:
		case <-gone:
		}
		close(quit)
	}()
	os.Exit(run(os.Stdin, os.Stdout, standardLimits, quit))
}

// watchParent closes gone when the app has ended. Standard input closing says
// the same, except when another program that the app started still holds it.
func watchParent(gone chan<- struct{}) {
	parent := os.Getppid()
	for os.Getppid() == parent {
		time.Sleep(time.Second)
	}
	close(gone)
}

// run serves until the input ends, the app says stop, or quit closes. It
// returns the exit code: 0 for a normal end, 1 when it could not do its work.
func run(in io.Reader, out io.Writer, lim limits, quit <-chan struct{}) int {
	report := newReporter(out)
	failed := func(reason string) int {
		report.send(event{Event: "failed", Reason: reason})
		return 1
	}
	commands, ended := make(chan command), make(chan error, 1)
	done := make(chan struct{})
	defer close(done)
	go func() {
		r := bufio.NewReaderSize(in, maxLine)
		for {
			c, err := readCommand(r)
			if err != nil {
				ended <- err
				return
			}
			select {
			case commands <- c:
			case <-done:
				return
			}
		}
	}()

	var first command
	select {
	case first = <-commands:
	case err := <-ended:
		if err == io.EOF {
			return 0
		}
		return failed("bad-command")
	case <-quit:
		return 0
	}
	if first.Command != "start" || first.Version != protocolVersion {
		return failed("bad-command")
	}
	address, err := parseListen(first.Listen, first.EveryNetwork)
	if err != nil {
		return failed("bad-address")
	}
	devices, err := parseDevices(first.Devices)
	if err != nil {
		return failed("bad-devices")
	}
	s, err := newServer(first.Identity, devices, lim, report)
	first.Identity.wipe()
	if s != nil {
		s.setup = first.Setup
	}
	if err != nil {
		return failed("bad-identity")
	}
	if err := s.listen(address); err != nil {
		return failed(listenProblem(err))
	}
	report.send(event{Event: "listening", Version: protocolVersion, Address: s.listener.Addr().String(), HostKey: s.hostKey()})
	stopped := make(chan error, 1)
	go func() { stopped <- s.serve() }()
	defer s.close()
	for {
		select {
		case c := <-commands:
			switch c.Command {
			case "devices":
				list, err := parseDevices(c.Devices)
				if err != nil {
					// Keeping the old list could keep a revoked key.
					return failed("bad-devices")
				}
				s.setDevices(list)
				report.send(event{Event: "devices"})
			case "invite":
				err := s.invite(c.Token, time.Duration(c.Seconds)*time.Second)
				c.Token.wipe()
				if err != nil {
					return failed("bad-command")
				}
			case "uninvite":
				s.uninvite()
			case "answer":
				if s.decide(c.Request, answer{c.Approve, c.Name, c.Ports}) != nil {
					return failed("bad-command")
				}
			case "setup":
				if !isSetupPart(c.Data) {
					return failed("bad-command")
				}
				s.sendSetup(c.Session, c.Data)
				// The app keeps one part at a time in the pipe, so that a
				// new list of devices never has to wait for room.
				report.send(event{Event: "setup-next"})
			case "stop":
				return 0
			default:
				return failed("bad-command")
			}
		case err := <-ended:
			if err == io.EOF {
				return 0
			}
			return failed("bad-command")
		case <-stopped:
			return failed("stopped-listening")
		case <-quit:
			return 0
		}
	}
}

// hostKey is the public half of the identity, as one line.
func (s *server) hostKey() string {
	return authorizedLine(string(s.public.Marshal()))
}

// authorizedLine writes an Ed25519 public key as one line.
func authorizedLine(wire string) string {
	return ssh.KeyAlgoED25519 + " " + base64.StdEncoding.EncodeToString([]byte(wire))
}
