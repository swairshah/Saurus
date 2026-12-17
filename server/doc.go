// Command saurus is one binary with two roles.
//
// As a server (saurus server run) it owns the sessions, windows and
// terminal panes, keeps them alive across client restarts, and answers
// requests on a WebSocket control channel. As a client it is the CLI, and
// also the bridge process the Mac app talks to. docs/ARCHITECTURE.md has
// the picture of how the processes fit together.
//
// Everything is in package main, so files are grouped by name:
//
// Server side
//
//	model.go              Server, Session, Window, Layer and the layout tree.
//	                      The locking rule is on the Server type.
//	wire.go               the control socket: accept, hello and welcome,
//	                      per-peer read loop, events and ordering
//	api.go                Server.call and Server.request, which resolve the
//	                      target of a request and pick its handler
//	request_*.go          one handler per method; request_tables.go lists them
//	catalog*.go           interfaceSpec, the text catalog of public methods
//	                      that drives validation, help and completion
//	terminal*.go          the PTY-backed pane (Block) and its state
//	ghost.go, *_ghostty.go    the libghostty emulator (-tags ghostty, cgo)
//	portable.go, *_portable.go the pure Go stand-in used without that tag
//	data.go, data_resume.go, byte_resume.go  the binary data channel for
//	                      terminal bytes and resuming it after a drop
//	resume*.go, agent_resume.go  restarting foreground programs and agent
//	                      conversations after the server restarts
//	plugin*.go, service*.go  executable block plugins and service panes
//	lua*.go, scripts.go, rex.lua  the Lua configuration runtime
//	audio*.go, wave.go    microphone and speaker devices and pipes
//	tailnet.go, tailroute.go, endpoint.go  embedded Tailscale. Nothing else
//	                      imports tailscale.com.
//	pairing.go, access.go, origins.go  who may connect, and from where
//
// Client side
//
//	main.go               argument parsing (parseCommandLine) and run, the
//	                      CLI dispatcher
//	*_cli.go, do*.go, hosts*.go, ssh.go, completion.go  CLI commands
//	forward_*.go, tunnel.go  port, socket and SSH agent forwarding
//	public_*.go           the adapter for servers that speak only the public
//	                      Rex API: it turns their state into what the Mac
//	                      app expects. public_bridge.go is its main loop.
//	rexd*.go              running the rexd automation daemon beside Saurus
//
// Shared
//
//	protocol.go           protocol constants and error helpers
//	internal/terminal     typed terminal launch options
//
// Platform variants end in _darwin, _linux or _other.
package main
