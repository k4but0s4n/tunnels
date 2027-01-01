package main

import (
	"bufio"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

func peer(u *net.UnixConn) int {
	uid := -1
	r, err := u.SyscallConn()
	if err != nil {
		return uid
	}
	r.Control(func(fd uintptr) {
		if x, err := unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED); err == nil {
			uid = int(x.Uid)
		}
	})
	return uid
}

func create() (int, string, error) {
	fd, err := unix.Socket(unix.AF_SYSTEM, unix.SOCK_DGRAM, 2)
	if err != nil {
		return 0, "", err
	}
	unix.CloseOnExec(fd)
	info := &unix.CtlInfo{}
	copy(info.Name[:], "com.apple.net.utun_control")
	if err := unix.IoctlCtlInfo(fd, info); err != nil {
		return 0, "", err
	}
	if err := unix.Connect(fd, &unix.SockaddrCtl{ID: info.Id}); err != nil {
		return 0, "", err
	}
	// SYSPROTO_CONTROL, UTUN_OPT_IFNAME
	name, err := unix.GetsockoptString(fd, 2, 2)
	return fd, name, err
}

func address(name string, me netip.Addr, mtu int) error {
	return command("/sbin/ifconfig", name, "inet", me.String(), me.String(), "netmask", "255.255.255.255", "mtu", strconv.Itoa(mtu), "up")
}

func route(name string, p netip.Prefix) error {
	return command("/sbin/route", "-n", "add", "-inet", "-net", p.String(), "-interface", name)
}

func family(a netip.Addr) string {
	if a.Is4() {
		return "-inet"
	}
	return "-inet6"
}

// wayTo is the router on the way to an address, if there is one, and the
// device.
func wayTo(a netip.Addr) (netip.Addr, string, error) {
	out, err := output("/sbin/route", "-n", "get", family(a), a.String())
	if err != nil {
		return netip.Addr{}, "", err
	}
	var gw netip.Addr
	dev := ""
	for _, l := range strings.Split(out, "\n") {
		k, v, _ := strings.Cut(strings.TrimSpace(l), ": ")
		switch k {
		case "gateway":
			gw, _ = netip.ParseAddr(v)
		case "interface":
			dev = v
		}
	}
	return gw, dev, nil
}

func way(verb string, a, gw netip.Addr, dev string) []string {
	args := []string{"/sbin/route", "-n", verb, family(a), "-host", a.String()}
	if gw.IsValid() {
		return append(args, gw.String())
	}
	return append(args, "-interface", dev)
}

// stopIPv6 refuses the IPv6 internet, so that programs take IPv4 at once.
// It goes with the device.
func stopIPv6(name string, _ *undo) error {
	if err := command("/sbin/ifconfig", name, "inet6", "fd74:756e:6e65:6c73::1", "prefixlen", "128"); err != nil {
		return err
	}
	for _, p := range []string{"2000::/3", "64:ff9b::/96"} {
		if err := command("/sbin/route", "-n", "add", "-inet6", "-net", p, "-interface", name, "-reject"); err != nil {
			return err
		}
	}
	return nil
}

// setDNS has macOS ask these servers. What scutil adds as temporary goes when
// scutil ends, and scutil ends when its input does: with this program,
// however that ends.
func setDNS(name string, d dns, back *undo) error {
	c := exec.Command("/usr/sbin/scutil")
	c.Env = []string{"LC_ALL=C"}
	in, err := c.StdinPipe()
	if err != nil {
		return err
	}
	out, err := c.StdoutPipe()
	if err != nil {
		return err
	}
	if err := c.Start(); err != nil {
		return err
	}
	end := func() {
		in.Close()
		t := time.AfterFunc(2*time.Second, func() { c.Process.Kill() })
		c.Wait()
		t.Stop()
	}
	key := "State:/Network/Service/tunnels-" + name + "/DNS"
	s := "d.init\nd.add ServerAddresses * " + strings.Join(d.Servers, " ") + "\n"
	if len(d.Domains) > 0 {
		s += "d.add SupplementalMatchDomains * " + strings.Join(d.Domains, " ") + "\n"
	} else {
		// Every name, before the usual servers.
		s += "d.add SupplementalMatchDomains * \"\"\nd.add SupplementalMatchOrders * # 1\n"
	}
	s += "d.add SupplementalMatchDomainsNoSearch # 1\nadd " + key + " temporary\nshow " + key + "\n"
	if _, err := io.WriteString(in, s); err != nil {
		end()
		return err
	}
	// It shows what it has, or says that there is no such key.
	said := make(chan bool, 1)
	go func() {
		b := bufio.NewScanner(out)
		ok := false
		for b.Scan() {
			l := b.Text()
			if strings.Contains(l, "No such key") {
				break
			}
			if strings.Contains(l, "ServerAddresses") {
				ok = true
				break
			}
		}
		said <- ok
		io.Copy(io.Discard, out)
	}()
	select {
	case ok := <-said:
		if ok {
			back.add(end)
			return nil
		}
	case <-time.After(3 * time.Second):
	}
	end()
	return errors.New("scutil")
}

// firewall is pf, with rules in a place of their own. What is there already,
// the person's own rules too, stays as it is.
type firewall struct {
	back  *undo
	place string
	on    bool
}

const pfctl = "/sbin/pfctl"

func (f *firewall) set(w wall) error {
	if out, err := output(pfctl, "-s", "rules"); err != nil {
		return err
	} else if !strings.Contains(out, pfPlace) {
		return errFirewall
	}
	mark := "tunnels" + strconv.Itoa(os.Getpid())
	if f.place == "" {
		f.place = "com.apple/" + mark
		for _, what := range []string{"Tables", "rules"} {
			f.back.command(pfctl, "-a", f.place, "-F", what)
		}
	}
	// It counts who wants it on. Something else may have turned it off for all.
	if out, _ := output(pfctl, "-s", "info"); !f.on || !strings.Contains(out, "Status: Enabled") {
		out, err := output(pfctl, "-E")
		_, token, ok := strings.Cut(out, "Token : ")
		if err != nil || !ok {
			return errors.New("pfctl -E: " + strings.TrimSpace(out))
		}
		f.back.command(pfctl, "-X", strings.Fields(token + " ?")[0])
		f.on = true
	}
	c := exec.Command(pfctl, "-a", f.place, "-f", "-")
	c.Env = []string{"LC_ALL=C"}
	c.Stdin = strings.NewReader(w.pfRules(mark))
	if out, err := c.CombinedOutput(); err != nil {
		return errors.New("pfctl: " + strings.TrimSpace(string(out)))
	}
	return nil
}

func (f *firewall) clear() error {
	if f.place == "" {
		return nil
	}
	return command(pfctl, "-a", f.place, "-F", "rules")
}
