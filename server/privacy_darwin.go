//go:build darwin && cgo

package main

/*
#cgo LDFLAGS: -framework CoreGraphics -framework ApplicationServices
#include <CoreGraphics/CoreGraphics.h>
#include <ApplicationServices/ApplicationServices.h>
*/
import "C"

// Read preflight results only. The server must never prompt for permissions.
func services() []M {
	state := func(granted bool) string {
		if granted {
			return "granted"
		}
		return "denied"
	}
	return []M{
		{"service": "screen_capture", "status": state(bool(C.CGPreflightScreenCaptureAccess()))},
		{"service": "accessibility", "status": state(C.AXIsProcessTrusted() != 0)},
	}
}
