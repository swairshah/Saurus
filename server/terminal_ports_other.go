//go:build !darwin && !linux

package main

import "context"

func terminalListeners(context.Context, int) ([]terminalListener, string) { return nil, "unsupported" }
