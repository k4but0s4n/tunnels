package main

const (
	sysSeccomp     = 277
	thisSystem     = 0xC00000B7 // AUDIT_ARCH_AARCH64
	otherNumbering = 0
	threadFlags    = plainThread
)

// Calls whose numbers the syscall package lacks.
var systemCalls = []uintptr{278 /* getrandom */}
