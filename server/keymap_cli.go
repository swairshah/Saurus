package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"text/tabwriter"
)

const keymapHelp = `saurus keymap [--request FILE] [--json]
saurus keymap --raw-config

Show shortcuts in priority order, followed by modes and diagnostics.
The default request shows bindings from the server's Lua configuration.
Pass a client.keymap JSON request with defaults, overrides and actions
to see how a client resolves its shortcuts. Use - to read standard input.

  saurus keymap --request desktop.json
  saurus keymap --json | jq '.bindings[] | select(.keys[0] == "cmd+p")'

--raw-config returns Saurus Server's desktop configuration as JSON,
including the binding dictionary and ordered steps returned by 0.4.0.
Configuration errors exit with status 1 after the report is printed.`

func validateKeymap(args []string, opts map[string]string) error {
	if len(args) > 0 {
		return fmt.Errorf("unknown command %q for \"saurus keymap\"", args[0])
	}
	for k, v := range opts {
		switch k {
		case "-S", "--server", "-C", "--client", "--timeout", "--color", "-v", "--verbose", "--request":
		case "--json", "--autostart", "--raw-config":
			b, err := strconv.ParseBool(v)
			if err != nil {
				return fmt.Errorf("invalid argument %q for %q flag: must be true or false", v, k)
			}
			opts[k] = strconv.FormatBool(b)
		default:
			return fmt.Errorf("unknown flag: %s", k)
		}
	}
	if _, ok := opts["--request"]; ok && opts["--raw-config"] == "true" {
		return fmt.Errorf("choose either --raw-config or --request")
	}
	return nil
}

// Parse the file on the caller's machine, before starting or contacting a
// server. A request describes this connection and must not inherit the active
// terminal's session, block or client ID.
func readKeymapRequest(path string, stdin io.Reader) (M, error) {
	if path == "" {
		return M{}, nil
	}
	var data []byte
	var err error
	if path == "-" {
		path = "standard input"
		data, err = io.ReadAll(stdin)
	} else {
		data, err = os.ReadFile(path)
	}
	if err != nil {
		return nil, fmt.Errorf("reading the request: %w", err)
	}
	var request M
	if err := json.Unmarshal(data, &request); err != nil {
		if !json.Valid(data) {
			return nil, fmt.Errorf("decoding the request: %s is not valid JSON", path)
		}
		return nil, fmt.Errorf("decoding the request: expected a JSON object in %s", path)
	}
	if request == nil {
		request = M{}
	}
	return request, nil
}

func (r *publicClient) keymapCommand(request M, opts map[string]string, out io.Writer) error {
	method := "client.keymap"
	if opts["--raw-config"] == "true" {
		method = "saurus.keymap"
	}
	reply, err := r.call(method, request)
	if err != nil {
		return err
	}
	if opts["--json"] == "true" || method == "saurus.keymap" {
		encoder := json.NewEncoder(out)
		encoder.SetIndent("", "  ")
		err = encoder.Encode(reply)
	} else {
		err = printKeymap(out, reply)
	}
	if err == nil && hasErrors(asMaps(reply, "diagnostics")) {
		return fmt.Errorf("the configuration has errors")
	}
	return err
}

func keymapSequence(keys []any) string {
	strokes := make([]string, 0, len(keys))
	for _, raw := range keys {
		if key, ok := raw.(string); ok {
			strokes = append(strokes, clientText(key))
		}
	}
	return strings.Join(strokes, " ")
}

func printKeymap(out io.Writer, result M) error {
	w := tabwriter.NewWriter(out, 0, 2, 2, ' ', 0)
	fmt.Fprintln(w, "KEY\tACTION\tARGS\tSOURCE")
	for _, binding := range asMaps(result, "bindings") {
		path := keymapSequence(list(binding, "keys"))
		if name := str(binding, "mode"); name != "" {
			path = clientText(name) + "/" + path
		}
		args := "-"
		if value, ok := binding["args"]; ok {
			args = string(encoded(value))
		}
		fmt.Fprintf(w, "%s\t%s\t%s\t%s\n", path, clientText(str(binding, "action")), args, clientText(str(binding, "source")))
	}
	yesNo := func(v bool) string {
		if v {
			return "yes"
		}
		return "no"
	}
	if modes := asMaps(result, "modes"); len(modes) != 0 {
		fmt.Fprintln(w, "\nMODE\tEXCLUSIVE\tBLOCKED")
		for _, mode := range modes {
			var blocked []string
			for _, raw := range list(mode, "blocked") {
				if keys, ok := raw.([]any); ok {
					blocked = append(blocked, keymapSequence(keys))
				}
			}
			fmt.Fprintf(w, "%s\t%s\t%s\n", clientText(str(mode, "name")), yesNo(flag(mode, "exclusive", false)), first(strings.Join(blocked, ", "), "-"))
		}
	}
	config := obj(result, "config")
	fmt.Fprintf(w, "\nconfig: %s (exists: %s, generation: %v)\ninstance: %s\nhash: %s\n",
		clientText(str(config, "path")), yesNo(flag(config, "exists", false)), num(config, "generation", 0),
		clientText(str(config, "instance_id")), clientText(str(config, "hash")))
	for _, d := range asMaps(result, "diagnostics") {
		fmt.Fprintf(w, "%s %s: %s\n", clientText(str(d, "severity")), clientText(str(d, "source")), clientText(str(d, "message")))
	}
	return w.Flush()
}
