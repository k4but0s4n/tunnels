//go:build amd64 || arm64

package main

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"syscall"
	"unsafe"
)

// On the Mac the App Sandbox holds this program. On Linux it locks itself in
// before it reads its first command, with two parts of the kernel that need
// no root and no package. It can still accept connections, and that is all:
// it can't open a file, start a program, connect anywhere, or touch another
// process. Never allow another system call without a security review.
func harden() error {
	if err := closeInherited(); err != nil {
		return fmt.Errorf("open files: %w", err)
	}
	// A crash must not leave the identity in a core file.
	if err := syscall.Setrlimit(syscall.RLIMIT_CORE, &syscall.Rlimit{}); err != nil {
		return fmt.Errorf("core file: %w", err)
	}
	// Other programs of the same user can't trace it or read its memory.
	if err := onEveryThread(syscall.SYS_PRCTL, prSetDumpable, 0); err != nil {
		return fmt.Errorf("dumpable: %w", err)
	}
	if err := onEveryThread(syscall.SYS_PRCTL, prSetNoNewPrivs, 1); err != nil {
		return fmt.Errorf("privileges: %w", err)
	}
	if err := lockFiles(); err != nil {
		return fmt.Errorf("landlock: %w", err)
	}
	if err := lockCalls(); err != nil {
		return fmt.Errorf("seccomp: %w", err)
	}
	return nil
}

// closeInherited closes what the program that started this one left open by
// mistake, such as a connection to its control socket: it would stay usable
// in here. Go marks every file it opens itself as close-on-exec, and what
// came through the start can't have that mark.
func closeInherited() error {
	d, err := os.Open("/proc/self/fd")
	if err != nil {
		return err
	}
	names, err := d.Readdirnames(-1)
	d.Close()
	if err != nil {
		return err
	}
	for _, n := range names {
		fd, err := strconv.Atoi(n)
		if err != nil || fd <= 2 {
			continue
		}
		flags, _, e := syscall.RawSyscall(syscall.SYS_FCNTL, uintptr(fd), syscall.F_GETFD, 0)
		if e == 0 && flags&syscall.FD_CLOEXEC == 0 {
			syscall.Close(fd)
		}
	}
	return nil
}

const (
	prSetDumpable   = 4
	prSetNoNewPrivs = 38
)

func onEveryThread(call, a, b uintptr) error {
	if _, _, e := syscall.AllThreadsSyscall6(call, a, b, 0, 0, 0, 0); e != 0 {
		return e
	}
	return nil
}

// MARK: Landlock

const (
	sysLandlockCreateRuleset = 444
	sysLandlockRestrictSelf  = 446
)

// lockFiles takes away every file and, where the kernel can, connecting out
// and signals to others. lockCalls refuses the same, so a kernel without
// Landlock is fine. One that has it and fails is not.
func lockFiles() error {
	version, _, e := syscall.RawSyscall(sysLandlockCreateRuleset, 0, 0, 1)
	if e == syscall.ENOSYS || e == syscall.EOPNOTSUPP {
		return nil
	}
	if e != 0 {
		return e
	}
	// What the rules cover. No exception follows, so all of it is refused.
	rules := struct{ files, network, scope uint64 }{files: 1<<13 - 1}
	size := uintptr(8)
	if version >= 2 {
		rules.files |= 1 << 13 // moving between folders
	}
	if version >= 3 {
		rules.files |= 1 << 14 // truncating
	}
	if version >= 4 {
		rules.network, size = 1<<1, 16 // connecting over TCP
	}
	if version >= 5 {
		rules.files |= 1 << 15 // device commands
	}
	if version >= 6 {
		rules.scope, size = 1<<0|1<<1, 24 // abstract Unix sockets, signals
	}
	fd, _, e := syscall.RawSyscall(sysLandlockCreateRuleset, uintptr(unsafe.Pointer(&rules)), size, 0)
	if e != 0 {
		return e
	}
	defer syscall.Close(int(fd))
	return onEveryThread(sysLandlockRestrictSelf, fd, 0)
}

// MARK: seccomp

// One instruction of the kernel's filter program.
type filterStep struct {
	code   uint16
	yes    uint8 // steps to skip when a comparison holds
	no     uint8 // and when it doesn't
	number uint32
}

const (
	loadWord   = 0x20
	ifEqual    = 0x15
	ifAtLeast  = 0x35
	ifAnyBit   = 0x45
	keepBits   = 0x54
	verdict    = 0x06
	allow      = 0x7fff0000
	killAll    = 0x80000000
	refuse     = 0x00050000 | uint32(syscall.EPERM)
	callNumber = 0
	callSystem = 4
)

// argument is where the low half of a call's argument is. Both processors
// put it first. The values compared here are all ints to the kernel, which
// ignores the high half.
func argument(n uint32) uint32 { return 16 + 8*n }

// ifCall runs the steps, which end in an answer, for one system call.
func ifCall(number uintptr, steps ...filterStep) []filterStep {
	return append([]filterStep{{ifEqual, 0, uint8(len(steps)), uint32(number)}}, steps...)
}

// oneOf allows the call when the number loaded last is one of these.
func oneOf(values ...uint32) []filterStep {
	var f []filterStep
	for i, v := range values {
		f = append(f, filterStep{ifEqual, uint8(len(values) - i), 0, v})
	}
	return append(f, filterStep{verdict, 0, 0, refuse}, filterStep{verdict, 0, 0, allow})
}

// How the runtime makes a thread on every processor.
const plainThread = syscall.CLONE_VM | syscall.CLONE_FS | syscall.CLONE_FILES | syscall.CLONE_SIGHAND | syscall.CLONE_SYSVSEM | syscall.CLONE_THREAD

var socketOptions = [][2]uint32{
	{syscall.SOL_SOCKET, syscall.SO_REUSEADDR}, {syscall.SOL_SOCKET, syscall.SO_BROADCAST}, {syscall.SOL_SOCKET, syscall.SO_KEEPALIVE},
	{syscall.IPPROTO_TCP, syscall.TCP_NODELAY}, {syscall.IPPROTO_TCP, syscall.TCP_KEEPIDLE}, {syscall.IPPROTO_TCP, syscall.TCP_KEEPINTVL},
	{syscall.IPPROTO_TCP, syscall.TCP_KEEPCNT}, {syscall.IPPROTO_IPV6, syscall.IPV6_V6ONLY},
}

// filter is the list of what this program may ask of the kernel.
func filter(pid int) []filterStep {
	f := []filterStep{
		{loadWord, 0, 0, callSystem}, {ifEqual, 1, 0, thisSystem}, {verdict, 0, 0, killAll},
		{loadWord, 0, 0, callNumber},
	}
	if otherNumbering != 0 {
		f = append(f, filterStep{ifAtLeast, 0, 1, otherNumbering}, filterStep{verdict, 0, 0, killAll})
	}
	for _, c := range append(systemCalls,
		syscall.SYS_READ, syscall.SYS_WRITE, syscall.SYS_CLOSE, syscall.SYS_PREAD64,
		// The runtime: memory, threads, time and its own signals.
		syscall.SYS_MUNMAP, syscall.SYS_MADVISE, syscall.SYS_FUTEX, syscall.SYS_NANOSLEEP, syscall.SYS_SCHED_YIELD,
		syscall.SYS_SCHED_GETAFFINITY, syscall.SYS_CLOCK_GETTIME, syscall.SYS_GETTIMEOFDAY, syscall.SYS_GETPID, syscall.SYS_GETPPID,
		syscall.SYS_GETTID, syscall.SYS_RT_SIGACTION, syscall.SYS_RT_SIGPROCMASK, syscall.SYS_RT_SIGRETURN,
		syscall.SYS_SIGALTSTACK, syscall.SYS_RESTART_SYSCALL, syscall.SYS_EXIT, syscall.SYS_EXIT_GROUP,
		// Waiting for connections and serving them. No connect, and no
		// sendto, which can connect too.
		syscall.SYS_EPOLL_CREATE1, syscall.SYS_EPOLL_CTL, syscall.SYS_EPOLL_PWAIT, syscall.SYS_EVENTFD2, syscall.SYS_PIPE2,
		syscall.SYS_BIND, syscall.SYS_LISTEN, syscall.SYS_ACCEPT4, syscall.SYS_SHUTDOWN, syscall.SYS_GETSOCKNAME,
		syscall.SYS_GETPEERNAME, syscall.SYS_GETSOCKOPT,
	) {
		f = append(f, ifCall(c, filterStep{verdict, 0, 0, allow})...)
	}
	// TCP over IPv4 and IPv6.
	f = append(f, ifCall(syscall.SYS_SOCKET, append([]filterStep{
		{loadWord, 0, 0, argument(0)}, {ifEqual, 2, 0, syscall.AF_INET}, {ifEqual, 1, 0, syscall.AF_INET6}, {verdict, 0, 0, refuse},
		{loadWord, 0, 0, argument(1)}, {keepBits, 0, 0, 0xf}, {ifEqual, 1, 0, syscall.SOCK_STREAM}, {verdict, 0, 0, refuse},
		{loadWord, 0, 0, argument(2)},
	}, oneOf(0, syscall.IPPROTO_TCP)...)...)...)
	// The options that Go sets on a connection and a listener. Others load
	// parts of the kernel, or programs into it.
	var options []filterStep
	for _, o := range socketOptions {
		options = append(options, filterStep{loadWord, 0, 0, argument(1)}, filterStep{ifEqual, 0, 3, o[0]},
			filterStep{loadWord, 0, 0, argument(2)}, filterStep{ifEqual, 0, 1, o[1]}, filterStep{verdict, 0, 0, allow})
	}
	f = append(f, ifCall(syscall.SYS_SETSOCKOPT, append(options, filterStep{verdict, 0, 0, refuse})...)...)
	// Threads exactly as the runtime makes them, never another process or a
	// namespace.
	f = append(f, ifCall(syscall.SYS_CLONE, append([]filterStep{{loadWord, 0, 0, argument(0)}}, oneOf(threadFlags)...)...)...)
	// The runtime signals its own threads.
	f = append(f, ifCall(syscall.SYS_TGKILL, append([]filterStep{{loadWord, 0, 0, argument(0)}}, oneOf(uint32(pid))...)...)...)
	// Flags of a socket. F_SETOWN could signal other processes.
	f = append(f, ifCall(syscall.SYS_FCNTL, append([]filterStep{{loadWord, 0, 0, argument(1)}},
		oneOf(syscall.F_GETFD, syscall.F_SETFD, syscall.F_GETFL, syscall.F_SETFL, syscall.F_DUPFD_CLOEXEC)...)...)...)
	// Memory, but never more code.
	for _, c := range []uintptr{syscall.SYS_MMAP, syscall.SYS_MPROTECT} {
		f = append(f, ifCall(c, filterStep{loadWord, 0, 0, argument(2)},
			filterStep{ifAnyBit, 0, 1, syscall.PROT_EXEC}, filterStep{verdict, 0, 0, refuse}, filterStep{verdict, 0, 0, allow})...)
	}
	return append(f, filterStep{verdict, 0, 0, refuse})
}

// lockCalls sets the filter on every thread, for good.
func lockCalls() error {
	steps := filter(os.Getpid())
	program := struct {
		length uint16
		steps  *filterStep
	}{uint16(len(steps)), &steps[0]}
	const setFilter, allThreads = 1, 1
	r, _, e := syscall.RawSyscall(sysSeccomp, setFilter, allThreads, uintptr(unsafe.Pointer(&program)))
	if e != 0 {
		return e
	}
	if r != 0 {
		return errors.New("a thread could not be locked in")
	}
	return nil
}
