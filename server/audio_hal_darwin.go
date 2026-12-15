//go:build darwin && cgo

package main

/*
#cgo CFLAGS: -fblocks
#cgo LDFLAGS: -framework AVFoundation -framework CoreAudio -framework Foundation -framework CoreFoundation
int saurusAudioState(int);
int saurusRequestAccess(void);
void *saurusOpenAudio(int);
void saurusCloseAudio(void *);
int saurusAudioPending(void *);
int saurusTransferAudio(void *,void *,int);
*/
import "C"

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
	"unsafe"
)

type halDevice struct{ p unsafe.Pointer }

func (e halDevice) transfer(samples []byte) int {
	if len(samples) == 0 {
		return 0
	}
	return int(C.saurusTransferAudio(e.p, unsafe.Pointer(&samples[0]), C.int(len(samples))))
}
func (e halDevice) pending() int { return int(C.saurusAudioPending(e.p)) }
func (e halDevice) close()       { C.saurusCloseAudio(e.p) }
func micFlag(mic bool) C.int {
	if mic {
		return 1
	}
	return 0
}

type halBackend struct {
	mu     sync.Mutex
	states [2]struct {
		updated time.Time
		state   int
		reading bool
	}
}

func newAudioBackend(_ *Server) audioBackend { return &halBackend{} }
func (h *halBackend) open(mic bool) audioEndpoint {
	handle := C.saurusOpenAudio(micFlag(mic))
	if handle == nil {
		return nil
	}
	return halDevice{handle}
}

// The server lock protects session ownership. Never stall that lock waiting
// for a system daemon. Refresh device metadata in the background.
func (h *halBackend) state(mic bool) int {
	if _, err := os.Stat(filepath.Join(halDirectory, driverName)); err != nil {
		return -3
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	slot := &h.states[micFlag(mic)]
	if !slot.reading && time.Since(slot.updated) > 150*time.Millisecond {
		slot.reading = true
		go func() {
			n := int(C.saurusAudioState(micFlag(mic)))
			h.mu.Lock()
			slot.state, slot.updated, slot.reading = n, time.Now(), false
			h.mu.Unlock()
		}()
	}
	if slot.updated.IsZero() {
		return -4
	}
	return slot.state
}

func (h *halBackend) status(mic bool) M {
	n := h.state(mic)
	state := M{"ready": n >= 0, "backend": "coreaudio_driver", "listening": false}
	issue := func(code, msg string) M { state["problems"] = []M{{"code": code, "message": msg}}; return state }
	switch n {
	case -4:
		return issue("driver_starting", "Checking the Saurus audio driver.")
	case -3:
		return issue("driver_not_installed", "The Saurus Microphone driver isn't installed on this Mac. Run sudo saurus microphone install on the Mac.")
	case -2:
		return issue("access_required", "Run saurus microphone access on the Mac to allow the server to read the virtual speaker.")
	case -1:
		return issue("driver_unavailable", "The Saurus driver is installed but its virtual devices are unavailable.")
	}
	if mic {
		state["device"] = "Saurus Microphone"
		state["listening"] = n == 1
	} else {
		state["device"] = "Saurus Speaker"
		if n == 1 {
			state["playing"] = true
		}
	}
	return state
}

func localAudioCommand(action string, options map[string]string) error {
	if action == "access" {
		if C.saurusRequestAccess() != 0 {
			fmt.Println("granted")
			return nil
		}
		fmt.Println("denied")
		return fmt.Errorf("microphone access denied")
	}
	return installAudioDriver(options)
}
