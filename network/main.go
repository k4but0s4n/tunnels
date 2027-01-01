// tunnels-network lets Tunnels reach services on a network behind an OpenVPN
// server, and nothing else there. It runs the openvpn program as the person's
// own user and keeps that network inside itself: no network device, no route
// and no administrator. Each service gets a port on 127.0.0.1.
//
// Tunnels talks to it with one JSON object a line. The profile, with its
// private key and the password, comes in on the input only: never as an
// argument, in the environment or in a file. When the input closes, all ends.
package main

import (
	"fmt"
	"os"
	"os/signal"
	"syscall"
)

func main() {
	if len(os.Args) == 2 && os.Args[1] == "guard" {
		guardMain(os.Stdin, os.Stdout)
		return
	}
	if len(os.Args) != 1 {
		fmt.Fprintln(os.Stderr, "tunnels-network is started by Tunnels.")
		os.Exit(2)
	}
	// openvpn starts this same program for its network device.
	if os.Getenv("TUNTAP_SOCKET_FD") != "" {
		os.Exit(handOver())
	}
	r := newRun(os.Stdout)
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	go func() { <-sig; r.finish("") }()
	r.serve(os.Stdin)
	r.finish("")
	<-r.gone
}
