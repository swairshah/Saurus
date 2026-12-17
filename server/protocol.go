package main

import (
	"errors"
	"log"
	"runtime/debug"
)

// Protocol constants shared by the server, the CLI and the client adapter.
// A change here changes what goes on the wire, so each value has one home.
const (
	// controlProtocol is the WebSocket subprotocol of the control channel.
	controlProtocol = "rex.control.v1"

	// apiRevision is the newest public API revision this build speaks. The
	// server advertises it in welcome and status; clients send it in hello.
	apiRevision = 41

	// revClientCalls is the first revision whose clients answer prompts and
	// performed actions with a reply frame. Older clients get the one-way
	// frames and cannot report a result.
	revClientCalls = 17

	// maxMessageBytes is the largest control message either side accepts.
	// It is advertised in welcome as limits.max_message_bytes.
	maxMessageBytes = 16 << 20
)

// publicAPI reports whether the peer is a client of the public Rex API,
// as opposed to the native app or a private Saurus client. Those peers get
// the public shapes of sessions, blocks and errors.
func (p *Peer) publicAPI() bool { return p.revision > 0 && !p.gui }

// asRequestError finds a requestError anywhere in err's chain, so a caller
// that wraps one with %w keeps its code and status on the wire.
func asRequestError(err error) (*requestError, bool) {
	var failure *requestError
	ok := errors.As(err, &failure)
	return failure, ok
}

// asExitStatus finds an exitStatus anywhere in err's chain.
func asExitStatus(err error) (exitStatus, bool) {
	var status exitStatus
	ok := errors.As(err, &status)
	return status, ok
}

// reportPanic records a recovered panic with its stack in the server log.
func reportPanic(what string, v any) {
	log.Printf("panic in %s: %v\n%s", what, v, debug.Stack())
}

// survive is deferred around one unit of work whose failure should be
// logged, not fatal: the daemon holds every persistent terminal.
func survive(what string) {
	if v := recover(); v != nil {
		reportPanic(what, v)
	}
}
