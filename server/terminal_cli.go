package main

import (
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"strconv"
	"strings"

	"github.com/google/uuid"
	"golang.org/x/term"
)

const sendHelp = `Usage: saurus send [-s SESSION] [-w WINDOW] [-b BLOCK] [--submit] [TEXT]

Send TEXT exactly as given. Omit TEXT to read from stdin.
Use -- before text starting with a dash. A single - sends a literal dash.

      --submit              Paste the text and press Enter, dropping one final LF or CRLF
      --enter               Append a carriage return to a raw write
      --json                Print the terminal's reply
  -S, --server SERVER       Connect to a server address or saved host`

func sendText(args []string, opts map[string]string, in io.Reader) (string, error) {
	if len(args) > 1 {
		return "", fmt.Errorf("accepts at most 1 arg(s), received %d", len(args))
	}
	for k, v := range opts {
		switch k {
		case "-s", "--session", "-w", "--window", "-b", "--block", "-S", "--server",
			"-C", "--client", "--timeout", "--color", "-v", "--verbose":
		case "--submit", "--enter", "--json", "--autostart":
			b, err := strconv.ParseBool(v)
			if err != nil {
				return "", fmt.Errorf("invalid argument %q for %q flag: must be true or false", v, k)
			}
			opts[k] = strconv.FormatBool(b)
		default:
			return "", fmt.Errorf("unknown flag: %s", k)
		}
	}
	var text string
	if len(args) == 1 {
		text = args[0]
	} else {
		data, err := io.ReadAll(in)
		if err != nil {
			return "", err
		}
		text = string(data)
	}
	// Check before stripping a terminator. An empty pipe must never submit
	// a line already at the prompt. A single newline explicitly sends Enter.
	if text == "" {
		return "", fmt.Errorf("input must not be empty")
	}
	if opts["--submit"] == "true" {
		if line, ok := strings.CutSuffix(text, "\n"); ok {
			text = strings.TrimSuffix(line, "\r")
		}
	} else if opts["--enter"] == "true" {
		text += "\r"
	}
	return text, nil
}

const captureHelp = `Usage: saurus capture [-s SESSION] [-w WINDOW] [-b BLOCK] [flags]

Print a terminal's screen and scrollback, ending with a newline.
Select a window by name, ID or one-based number within its session.
Without a selection, use the calling pane or the focused pane of the only session.

  --format text|html|vt     Plain text (default), HTML or terminal escapes
  --trim                    Remove trailing blank lines
  --unwrap                  Join soft-wrapped lines
  --active                  Include only the visible screen
  --json                    Write a JSON object with a content field
  -S, --server SERVER       Connect to a server address or saved host`

func validateCapture(args, cmd []string, opts map[string]string) error {
	if len(args) != 0 || len(cmd) != 0 {
		return fmt.Errorf("unknown command %q for \"saurus capture\"", append(args, cmd...)[0])
	}
	for k, v := range opts {
		switch k {
		case "-s", "--session", "-w", "--window", "-b", "--block", "-S", "--server",
			"-C", "--client", "--timeout", "--color", "-v", "--verbose":
		case "--format":
			if v != "text" && v != "html" && v != "vt" {
				return fmt.Errorf("invalid format %q: want text, html, or vt", v)
			}
		case "--trim", "--unwrap", "--active", "--vt", "--json", "--autostart":
			b, err := strconv.ParseBool(v)
			if err != nil {
				return fmt.Errorf("invalid argument %q for %q flag: must be true or false", v, k)
			}
			opts[k] = strconv.FormatBool(b)
		default:
			return fmt.Errorf("unknown flag: %s", k)
		}
	}
	return nil
}

// Resolve all selectors together before reading or writing the terminal.
// Pin the resulting ID through the last key event or page of scrollback.
func (r *publicClient) attachPane(opts map[string]string, selector string) (M, error) {
	sid := first(opts["-s"], opts["--session"])
	wid := first(opts["-w"], opts["--window"])
	bid := first(selector, opts["-b"], opts["--block"])
	var ctx M
	if r.endpoint == "" {
		caller := first(os.Getenv("SAURUS_BLOCK"), os.Getenv("REX_BLOCK"))
		if id, ok := strings.CutPrefix(caller, "block:"); ok && uuid.Validate(id) == nil {
			ctx = M{"block_id": caller}
		}
	}
	t, err := r.targetWithContext(bid, "block", sid, wid, ctx)
	if err != nil {
		return nil, err
	}
	sid, bid = str(t, "session_id"), str(t, "block_id")
	if sid == "" || bid == "" {
		return nil, fmt.Errorf("incomplete terminal target")
	}
	if _, err = r.attach(sid); err != nil {
		return nil, err
	}
	return M{"session_id": sid, "block_id": bid}, nil
}

func (r *publicClient) blockCLI(sub string, args []string, opts map[string]string, publicAPI bool) error {
	var selector, method string
	var params M
	switch sub {
	case "call":
		if len(args) < 1 || len(args) > 2 || args[0] == "" {
			return fmt.Errorf("use block call METHOD [JSON|@file|-]")
		}
		method = "block.method"
		params = M{"method": args[0]}
		if len(args) == 2 {
			value, err := readObjectArg(args[1])
			if err != nil {
				return err
			}
			if value != nil {
				params["args"] = value
			}
		}
	case "focus", "inspect":
		if len(args) > 1 {
			return fmt.Errorf("expected a single block")
		}
		if len(args) > 0 {
			selector = args[0]
		}
		method = "session.focus_block"
		if sub == "inspect" {
			method = "session.describe_block"
		}
	case "rename":
		if len(args) < 1 || len(args) > 2 {
			return fmt.Errorf("use block rename [TARGET] LABEL")
		}
		if len(args) == 2 {
			selector = args[0]
		}
		method = "session.set_block_label"
		params = M{"label": args[len(args)-1]}
	default:
		return fmt.Errorf("unknown block command %q", sub)
	}
	request, err := r.attachPane(opts, selector)
	if err != nil {
		return err
	}
	if sub == "call" && publicAPI {
		request, err = blockParameters(str(request, "session_id"), str(request, "block_id"), params)
		if err != nil {
			return err
		}
	} else {
		maps.Copy(request, params)
	}
	result, err := r.call(method, request)
	if err != nil {
		return err
	}
	if sub == "inspect" {
		result["session_id"] = request["session_id"]
	}
	if sub != "inspect" && sub != "call" && opts["--json"] != "true" {
		return nil
	}
	encoder := json.NewEncoder(os.Stdout)
	if opts["--json"] != "true" && (sub != "call" || term.IsTerminal(int(os.Stdout.Fd()))) {
		encoder.SetIndent("", "  ")
	}
	return encoder.Encode(result)
}

func (r *publicClient) terminalCLI(verb string, opts map[string]string, text string, keys keyBatch, out io.Writer) error {
	t, err := r.attachPane(opts, "")
	if err != nil {
		return err
	}
	sid, bid := str(t, "session_id"), str(t, "block_id")
	switch verb {
	case "send-key":
		return keys.send(r, sid, bid)
	case "capture":
		return r.captureCLI(sid, bid, opts, out)
	}
	var result M
	if opts["--submit"] == "true" {
		result, err = r.submit(sid, bid, text)
	} else {
		result, err = r.terminal(sid, bid, "write", M{"data": text})
	}
	if err == nil && opts["--json"] == "true" {
		return json.NewEncoder(out).Encode(result)
	}
	return err
}

func (r *publicClient) submit(sid, bid, text string) (M, error) {
	result, err := r.terminal(sid, bid, "input", M{"parts": []M{{"paste": text}, {"key": "enter"}}})
	// Falling back after a lost acknowledgment could run a command twice.
	// Only retry when the server explicitly lacks the input method.
	if failure, ok := asRequestError(err); !ok || failure.code != "method_not_found" {
		return result, err
	}
	// Older servers encode bracketed paste and keyboard modes themselves.
	// Pin every event to the original pane and wait for paste to succeed
	// before sending Enter. Direct events bypass Lua shortcuts.
	event := func(kind string, payload M) (M, error) {
		return r.call("block.event", M{
			"session_id": sid, "block_id": bid,
			"event": M{"type": kind, "payload": payload},
		})
	}
	if _, err := event("paste", M{"text": text}); err != nil {
		return nil, err
	}
	enter := inputKey{name: "enter"}
	if _, err := event("key", enter.event("press")); err != nil {
		return nil, err
	}
	return event("key", enter.event("release"))
}

func (r *publicClient) captureCLI(sid, bid string, opts map[string]string, out io.Writer) error {
	const limit = 512 << 10
	args := M{"trim": opts["--trim"] == "true", "unwrap": opts["--unwrap"] == "true", "max_bytes": limit}
	if opts["--active"] == "true" {
		args["area"] = M{"from": M{"tag": "active", "x": 0, "y": 0}}
	}
	if format := opts["--format"]; format != "" {
		args["format"] = format
	}
	if opts["--vt"] == "true" {
		args["format"] = "vt"
	}
	page, err := r.terminal(sid, bid, "format", args)
	if err != nil {
		return err
	}

	// The page budget is for escaped JSON. Offsets count actual UTF-8 bytes.
	dst := out
	var buf strings.Builder
	if opts["--json"] == "true" {
		dst = &buf
	}
	part := str(page, "content")
	total := int(num(page, "total", float64(len(part))))
	for offset := 0; ; {
		if _, err := io.WriteString(dst, part); err != nil {
			return err
		}
		offset += len(part)
		if offset >= total {
			break
		}
		if len(part) == 0 || page["id"] == nil {
			return fmt.Errorf("capture ended early")
		}
		next, err := r.terminal(sid, bid, "blob_read", M{"id": page["id"], "offset": offset, "max_bytes": limit})
		if err != nil {
			return err
		}
		part = str(next, "data")
	}
	if opts["--json"] == "true" {
		return json.NewEncoder(out).Encode(M{"content": buf.String()})
	}
	if !strings.HasSuffix(part, "\n") {
		_, err = io.WriteString(out, "\n")
	}
	return err
}
