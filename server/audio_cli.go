package main

import (
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/gorilla/websocket"
	"golang.org/x/term"
)

func audioCLI(c *websocket.Conn, host, sid, kind, action, path string, opts map[string]string, public bool) error {
	mic := kind == "microphone"
	device := action == "listen" || action == "play"
	writing := action == "send" || action == "play"
	if action != "status" && !((mic && (action == "send" || action == "listen")) || (!mic && (action == "record" || action == "play"))) {
		return fmt.Errorf("unknown %s command", kind)
	}
	if (action == "status") != (path == "") {
		return fmt.Errorf("status takes no file, streaming requires a WAV path or -")
	}
	if device && (public || host != "" && !strings.HasPrefix(host, "unix://")) {
		return fmt.Errorf("listen and play require a local Saurus server")
	}
	var duration time.Duration
	if action == "record" || opts["--duration"] != "" {
		t, err := time.ParseDuration(first(opts["--duration"], "10s"))
		if writing || err != nil || t <= 0 || t > 6*time.Hour {
			return fmt.Errorf("expected a recording duration of up to 6h")
		}
		duration = t
	}
	format, protocol := speakerPCM, speakerProtocol
	if mic {
		format, protocol = microphonePCM, micProtocol
	}
	var input io.Reader = os.Stdin
	if writing && path != "-" {
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		defer f.Close()
		input, err = format.readWave(f)
		if err != nil {
			return err
		}
	}
	if path == "-" && !writing && term.IsTerminal(int(os.Stdout.Fd())) {
		return fmt.Errorf("redirect raw PCM output to a file or pipe")
	}
	if host == "" && sid == "" {
		sid = os.Getenv("SAURUS_BLOCK")
	}
	if sid == "" {
		sessions, e := rpc(c, "session.list", M{})
		if e != nil {
			return e
		}
		rows := asMaps(sessions, "sessions")
		if len(rows) != 1 {
			return fmt.Errorf("select one session with -s")
		}
		sid = str(rows[0], "session_id")
	} else {
		target, e := cliTarget(c, sid, "session", "", "")
		if e != nil {
			return e
		}
		sid = str(target, "session_id")
	}
	if _, e := rpc(c, "session.attach", M{"session_id": sid}); e != nil {
		return e
	}
	view, e := rpc(c, "session.list_blocks", M{"session_id": sid})
	if e != nil {
		return e
	}
	flavor := audio + "." + kind
	bid := str(findRow(view, "blocks", "flavor", flavor), "block_id")
	if bid == "" {
		if action == "status" {
			if opts["--json"] == "true" {
				fmt.Println("{}")
			} else {
				cmd := "microphone send"
				if !mic {
					cmd = "speaker record"
				}
				fmt.Printf("No %s in this session yet. saurus %s, or the %s in Saurus on another device, adds one.\n", kind, cmd, kind)
			}
			return nil
		}
		created, err := rpc(c, "session.new_block", M{"session_id": sid, "flavor": flavor})
		if err != nil {
			return err
		}
		bid = str(created, "block_id")
		if device {
			if _, e = rpc(c, "session.disown_block", M{"session_id": sid, "block_ids": []string{bid}}); e != nil {
				return e
			}
		}
	}
	if !device && action != "status" {
		if _, e = rpc(c, "session.own_block", M{"session_id": sid, "block_ids": []string{bid}, "mode": "take"}); e != nil {
			return e
		}
		defer rpc(c, "session.disown_block", M{"session_id": sid, "block_ids": []string{bid}})
	}
	if !device {
		var starting time.Time
		for {
			status, err := rpc(c, "block.method", M{"session_id": sid, "block_id": bid, "method": "status"})
			if err != nil {
				return err
			}
			if problems := asMaps(status, "problems"); len(problems) > 0 && str(problems[0], "code") == "driver_starting" {
				if starting.IsZero() {
					starting = time.Now()
				}
				if time.Since(starting) < 2*time.Second {
					time.Sleep(50 * time.Millisecond)
					continue
				}
			}
			if action == "status" {
				if opts["--json"] == "true" {
					fmt.Println(string(encoded(status)))
				} else {
					printAudioStatus(status, mic)
				}
				return nil
			}
			wait := opts["--wait"] == "true"
			if flag(status, "ready", false) && (!mic || !wait || flag(status, "listening", false)) {
				break
			}
			if !wait || public && !flag(status, "ready", false) {
				message := kind + " is unavailable"
				if problems := asMaps(status, "problems"); len(problems) > 0 {
					message = str(problems[0], "message")
				}
				return fmt.Errorf("%s", message)
			}
			time.Sleep(200 * time.Millisecond)
		}
	}
	ref := "audio"
	if device {
		ref, protocol = "device", deviceProtocol
	}
	v, e := rpc(c, "data.connect", M{"session_id": sid, "block_id": bid, "data_ref_id": ref, "subprotocol": protocol})
	if e != nil {
		return e
	}
	ws, _, e := openDataStream(host, str(v, "ticket"), protocol)
	if e != nil {
		return e
	}
	defer ws.Close()
	if writing {
		if device {
			ws.SetReadDeadline(time.Time{})
			typ, msg, err := ws.ReadMessage()
			if err != nil {
				return err
			}
			if typ != websocket.BinaryMessage || len(msg) != 1 || msg[0] != 1 {
				return fmt.Errorf("expected a connected receiver")
			}
		}
		return format.transmit(ws, input)
	}
	if path == "-" {
		_, e := format.receive(ws, os.Stdout, duration)
		return e
	}
	f, e := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if e != nil {
		return e
	}
	defer f.Close()
	if _, e = f.Write(format.header(0)); e != nil {
		return e
	}
	n, streamErr := format.receive(ws, f, duration)
	if _, e = f.WriteAt(format.header(n), 0); e != nil {
		return e
	}
	if streamErr != nil {
		return streamErr
	}
	return f.Sync()
}

func printAudioStatus(status M, mic bool) {
	field := "playing"
	if mic {
		field = "listening"
	}
	yn := func(k string) string {
		if flag(status, k, false) {
			return "yes"
		}
		return "no"
	}
	src := obj(status, "source")
	source := first(str(src, "client_id"), "none")
	if source != "none" {
		if flag(src, "streaming", false) {
			source += " (streaming: yes)"
		} else {
			source += " (streaming: no)"
		}
	}
	fmt.Printf("backend    %s\nready      %s\n%-11s%s\nsource     %s\n", str(status, "backend"), yn("ready"), field, yn(field), source)
	for _, p := range asMaps(status, "problems") {
		fmt.Printf("problem    %s\n           %s\n", str(p, "code"), str(p, "message"))
	}
}
