//go:build !darwin && !(linux && (amd64 || arm64))

package main

import "errors"

// harden: nothing here can hold this program, so it doesn't run.
func harden() error { return errors.New("not supported on this system") }
