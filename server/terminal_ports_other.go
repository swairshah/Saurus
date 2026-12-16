//go:build !darwin && !linux

package main

import "context"

func readTerminalListeners(context.Context, []int) map[int]listenerResult { return nil }
