//go:build amd64 || arm64

package main

import (
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// What a receiver that was taken over would try. Each runs in a process of
// its own, once free and once locked in: without the first, a refusal could
// have another reason.
var forbidden = []struct {
	name string
	try  func(dir string) error
	// Landlock refuses it on its own from this version. 0: it doesn't.
	landlock uintptr
}{
	{"read a file", func(d string) error { _, err := os.ReadFile(d + "/secret"); return err }, 1},
	{"list a folder", func(d string) error { _, err := os.ReadDir(d); return err }, 1},
	{"write a file", func(d string) error { return os.WriteFile(d+"/new", nil, 0o600) }, 1},
	{"remove a file", func(d string) error { return os.Remove(d + "/spare") }, 1},
	{"start a program", func(string) error { return syscall.Exec("/bin/true", []string{"true"}, nil) }, 1},
	{"fork", func(string) error {
		pid, _, e := syscall.RawSyscall6(syscall.SYS_CLONE, uintptr(syscall.SIGCHLD), 0, 0, 0, 0, 0)
		if e != 0 {
			return e
		}
		if pid == 0 {
			syscall.RawSyscall(syscall.SYS_EXIT_GROUP, 0, 0, 0)
		}
		return nil
	}, 0},
	{"connect over TCP", func(string) error {
		c, err := net.Dial("tcp4", os.Getenv("RECEIVER_TEST_PORT"))
		if err == nil {
			c.Close()
		}
		return err
	}, 4},
	{"connect while sending", func(string) error {
		fd, err := syscall.Socket(syscall.AF_INET, syscall.SOCK_STREAM, 0)
		if err != nil {
			return err
		}
		const fastOpen = 0x20000000
		a := net.TCPAddr{}
		if b, err := net.ResolveTCPAddr("tcp4", os.Getenv("RECEIVER_TEST_PORT")); err == nil {
			a = *b
		}
		err = syscall.Sendto(fd, []byte("x"), fastOpen, &syscall.SockaddrInet4{Port: a.Port, Addr: [4]byte{127, 0, 0, 1}})
		if errors.Is(err, syscall.EOPNOTSUPP) || errors.Is(err, syscall.EINPROGRESS) {
			return nil // not refused, only not on
		}
		return err
	}, 0},
	{"open a UDP socket", func(string) error { return socket(syscall.AF_INET, syscall.SOCK_DGRAM) }, 0},
	{"open a Unix socket", func(string) error { return socket(syscall.AF_UNIX, syscall.SOCK_STREAM) }, 0},
	{"open a netlink socket", func(string) error { return socket(syscall.AF_NETLINK, syscall.SOCK_RAW) }, 0},
	{"signal its parent", func(string) error { return syscall.Kill(os.Getppid(), 0) }, 6},
	{"signal its parent's thread", func(string) error {
		_, _, e := syscall.RawSyscall(syscall.SYS_TGKILL, uintptr(os.Getppid()), uintptr(os.Getppid()), 0)
		if e != 0 {
			return e
		}
		return nil
	}, 6},
	{"have a socket signal its parent", func(string) error {
		fd, err := syscall.Socket(syscall.AF_INET, syscall.SOCK_STREAM, 0)
		if err != nil {
			return err
		}
		if _, _, e := syscall.RawSyscall(syscall.SYS_FCNTL, uintptr(fd), syscall.F_SETOWN, uintptr(os.Getppid())); e != 0 {
			return e
		}
		return nil
	}, 0},
	{"make memory it can run", func(string) error {
		_, err := syscall.Mmap(-1, 0, 4096, syscall.PROT_READ|syscall.PROT_EXEC, syscall.MAP_ANON|syscall.MAP_PRIVATE)
		return err
	}, 0},
	{"make a namespace", func(string) error {
		_, _, e := syscall.RawSyscall(syscall.SYS_UNSHARE, 0, 0, 0)
		if e != 0 {
			return e
		}
		return nil
	}, 0},
}

func socket(family, kind int) error {
	fd, err := syscall.Socket(family, kind, 0)
	if err == nil {
		syscall.Close(fd)
	}
	return err
}

// TestMain is also the program that the tests lock in.
func TestMain(m *testing.M) {
	mode := os.Getenv("RECEIVER_TEST_LOCK")
	if mode == "" {
		os.Exit(m.Run())
	}
	var err error
	switch mode {
	case "all":
		err = harden()
	case "files":
		if err = onEveryThread(syscall.SYS_PRCTL, prSetNoNewPrivs, 1); err == nil {
			err = lockFiles()
		}
	}
	if err != nil {
		fmt.Println("lock:", err)
		os.Exit(3)
	}
	what := os.Getenv("RECEIVER_TEST_TRY")
	for _, f := range forbidden {
		if f.name != what {
			continue
		}
		// On a thread that the lock found, and on a new one.
		for range 2 {
			out := make(chan error)
			go func() { out <- f.try(os.Getenv("RECEIVER_TEST_DIR")) }()
			err := <-out
			switch {
			case err == nil:
				fmt.Println("worked")
			case errors.Is(err, syscall.EPERM) || errors.Is(err, syscall.EACCES):
				fmt.Println("refused")
			default:
				fmt.Println("other:", err)
			}
		}
		os.Exit(0)
	}
	os.Exit(4)
}

func tryInside(t *testing.T, lock, what string) string {
	dir := t.TempDir()
	for _, n := range []string{"secret", "spare"} {
		if err := os.WriteFile(filepath.Join(dir, n), []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c := exec.Command(os.Args[0])
	c.Env = append(os.Environ(), "RECEIVER_TEST_LOCK="+lock, "RECEIVER_TEST_TRY="+what, "RECEIVER_TEST_DIR="+dir,
		"RECEIVER_TEST_PORT="+l.Addr().String())
	out, err := c.CombinedOutput()
	if strings.Contains(string(out), "lock: operation not supported") {
		t.Skip("needs CGO_ENABLED=0, as the real program is built")
	}
	if err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	return string(out)
}

func TestLockedInItCanDoNothingElse(t *testing.T) {
	for _, f := range forbidden {
		t.Run(f.name, func(t *testing.T) {
			// A program that starts prints nothing more.
			if free := tryInside(t, "none", f.name); !strings.HasPrefix(free, "worked") && free != "" {
				t.Fatalf("free, it says %q, so this shows nothing", free)
			}
			if in := tryInside(t, "all", f.name); in != "refused\nrefused\n" {
				t.Errorf("locked in: %q", in)
			}
		})
	}
}

// Landlock is the second lock: it holds without the first.
func TestLandlockAlone(t *testing.T) {
	version, _, e := syscall.RawSyscall(sysLandlockCreateRuleset, 0, 0, 1)
	if e != 0 {
		t.Skip("this kernel has no Landlock")
	}
	for _, f := range forbidden {
		if f.landlock == 0 || version < f.landlock {
			continue
		}
		t.Run(f.name, func(t *testing.T) {
			if in := tryInside(t, "files", f.name); in != "refused\nrefused\n" {
				t.Errorf("with Landlock: %q", in)
			}
		})
	}
}

// Every jump in the filter has to end inside it, at an answer.
func TestFilterIsWhole(t *testing.T) {
	f := filter(1)
	for i, s := range f {
		if s.code == ifEqual || s.code == ifAtLeast || s.code == ifAnyBit {
			if i+1+int(max(s.yes, s.no)) >= len(f) {
				t.Errorf("step %d jumps out", i)
			}
		}
	}
	if last := f[len(f)-1]; last.code != verdict || last.number != refuse {
		t.Error("what isn't listed is not refused")
	}
}

// The real program, locked in, for long enough that the runtime collects
// garbage and starts threads.
func TestLockedInItStillServes(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "tunnels-receiver")
	b := exec.Command("go", "build", "-o", bin, ".")
	b.Env = append(os.Environ(), "CGO_ENABLED=0")
	if out, err := b.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	c := exec.Command(bin)
	c.Env = []string{"GOGC=1"}
	in, _ := c.StdinPipe()
	outPipe, _ := c.StdoutPipe()
	var errs strings.Builder
	c.Stderr = &errs
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	addr := freePort(t)
	fmt.Fprintf(in, `{"command":"start","version":1,"identity":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","listen":"%s"}`+"\n", addr)
	buf := make([]byte, 4096)
	n, _ := outPipe.Read(buf)
	if !strings.Contains(string(buf[:n]), `"listening"`) {
		t.Fatalf("%s %s", buf[:n], errs.String())
	}
	go func() {
		for {
			if _, err := outPipe.Read(buf); err != nil {
				return
			}
		}
	}()
	for end := time.Now().Add(3 * time.Second); time.Now().Before(end); {
		if c, err := net.Dial("tcp4", addr); err == nil {
			fmt.Fprint(c, "SSH-2.0-nobody\r\n")
			c.SetReadDeadline(time.Now().Add(20 * time.Millisecond))
			c.Read(make([]byte, 64))
			c.Close()
		}
	}
	if _, err := os.ReadFile(fmt.Sprintf("/proc/%d/environ", c.Process.Pid)); err == nil && os.Getuid() != 0 {
		t.Error("its environment, and so its memory, can be read by its user")
	}
	in.Close()
	if err := c.Wait(); err != nil {
		t.Errorf("%v: %s", err, errs.String())
	}
}
