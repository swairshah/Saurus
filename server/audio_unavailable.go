//go:build !darwin || !cgo

package main

import "fmt"

func localAudioCommand(action string, options map[string]string) error {
	return fmt.Errorf("microphone %s requires the macOS app", action)
}

type pipeBackend struct{}

func (pipeBackend) open(bool) audioEndpoint { return nil }
func (pipeBackend) status(mic bool) M {
	command := "microphone listen -"
	if !mic {
		command = "speaker play -"
	}
	return M{"ready": false, "backend": "none", "listening": false, "problems": []M{{"code": "device_not_connected", "message": "Run saurus " + command + " on the server in this session to connect a PCM stream."}}}
}
