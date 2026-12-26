package main

import "syscall"

const (
	sysSeccomp = 317
	thisSystem = 0xC000003E // AUDIT_ARCH_X86_64
	// The x32 calls have the same system and other numbers.
	otherNumbering = 0x40000000
	// Here the runtime also sets the thread's own storage.
	threadFlags = plainThread | syscall.CLONE_SETTLS
)

// Calls that this processor has, or whose numbers the syscall package lacks.
var systemCalls = []uintptr{syscall.SYS_EPOLL_WAIT, syscall.SYS_ARCH_PRCTL, 318 /* getrandom */}
