//go:build !linux && (!darwin || !cgo)

package main

func newAudioBackend(_ *Server) audioBackend { return pipeBackend{} }
