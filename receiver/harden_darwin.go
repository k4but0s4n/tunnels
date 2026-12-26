package main

import "syscall"

// RLIMIT_NPROC, which the syscall package leaves out.
const processLimit = 7

// harden gives up what this program never needs. A crash must not leave the
// identity in a core file, and nothing here may start another program: the
// App Sandbox would hold that program too, but it is simpler to have none.
func harden() error {
	_ = syscall.Setrlimit(syscall.RLIMIT_CORE, &syscall.Rlimit{})
	_ = syscall.Setrlimit(processLimit, &syscall.Rlimit{})
	return nil
}
