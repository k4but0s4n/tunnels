//go:build !darwin

package main

import "syscall"

// harden: see harden_darwin.go. Linux counts threads as processes, so only
// the core file is ruled out here, where this program is only ever tested.
func harden() { _ = syscall.Setrlimit(syscall.RLIMIT_CORE, &syscall.Rlimit{}) }
