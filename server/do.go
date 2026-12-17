package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	lua "github.com/yuin/gopher-lua"
	"github.com/yuin/gopher-lua/parse"
)

const doSynopsis = "saurus do (ACTION | SCRIPT | -e CODE) [KEY=VALUE...] [flags]"
const doHelp = doSynopsis + `

Run a configured action, a Lua file, or an inline Lua script.
Use - as the script name to read Lua from stdin.

  -e, --eval CODE       Evaluate Lua in the calling process
  -a, --action NAME     Run an action declared by SCRIPT
      --args JSON       Pass an object, @file or - for stdin
      --origin SOURCE   Set the action origin (cli, api, key, palette)
  -s, --session NAME    Select a session
  -b, --block NAME      Select a block
  -C, --client NAME     Select a connected client
      --all             Listen to every session
      --for DURATION    Limit listener time after the script returns
      --fail-fast       Stop on the first callback error
  -v, --verbose         Include debug logs
      --json            Pretty-print the return value, including null`

type doFailure struct {
	status  int
	message string
	usage   bool
}

func (f *doFailure) Error() string { return f.message }

func doUsage(format string, args ...any) error {
	return &doFailure{status: 2, message: fmt.Sprintf(format, args...), usage: true}
}

type doInvocation struct {
	args       doArguments
	action     string
	scriptName string
	scriptFile string // Only set when this process read a script from disk.
	code       string
	origin     string
	json       bool
	failFast   bool
	duration   time.Duration
}

func parseDo(args []string, options map[string]string, stdin io.Reader) (*doInvocation, error) {
	cmd := &doInvocation{
		action:   first(options["-a"], options["--action"]),
		origin:   first(options["--origin"], "cli"),
		json:     options["--json"] == "true",
		failFast: options["--fail-fast"] == "true",
	}
	inline, hasCode := options["-e"]
	if !hasCode {
		inline, hasCode = options["--eval"]
	}
	if len(args) == 0 && !hasCode {
		return nil, doUsage("requires an ACTION or a SCRIPT")
	}
	var target string
	if len(args) > 0 {
		target = args[0]
	}
	file := target == "-" || strings.HasSuffix(target, ".lua") || strings.Contains(target, "/")
	if hasCode && file {
		return nil, doUsage("use -e or a script file, not both")
	}
	if cmd.action != "" && !file {
		return nil, doUsage("--action needs a SCRIPT file")
	}
	if target == "-" && options["--args"] == "-" {
		return nil, doUsage("read the script or --args from stdin, not both")
	}
	switch cmd.origin {
	case "cli", "api", "key", "palette":
	default:
		return nil, doUsage("--origin must be key, palette, api, or cli, not %q", cmd.origin)
	}
	if !hasCode {
		args = args[1:]
	}
	_, timed := options["--for"]
	all := options["--all"] == "true"
	for _, option := range []struct {
		name string
		set  bool
	}{{"--all", all}, {"--for", timed}, {"--fail-fast", cmd.failFast}} {
		if !option.set {
			continue
		}
		if !hasCode && !file {
			return nil, doUsage("%s needs a SCRIPT", option.name)
		}
		if cmd.action != "" {
			return nil, doUsage("use %s or --action, not both", option.name)
		}
	}
	if all {
		if first(options["-s"], options["--session"]) != "" {
			return nil, doUsage("use --all or --session, not both")
		}
		if first(options["-b"], options["--block"]) != "" {
			return nil, doUsage("use --all or --block, not both")
		}
		if first(options["-w"], options["--window"]) != "" {
			return nil, doUsage("use --all or --window, not both")
		}
	}
	if timed {
		d, err := time.ParseDuration(options["--for"])
		if err != nil {
			return nil, doUsage(`invalid argument %q for "--for" flag: must be a duration like "30s" or "5m"`, options["--for"])
		}
		if d <= 0 {
			return nil, doUsage("--for must be greater than zero")
		}
		cmd.duration = d
	}
	values, err := readDoArguments(args, options, stdin)
	if err != nil {
		return nil, doUsage("%v", err)
	}
	cmd.args = values
	switch {
	case hasCode:
		cmd.code, cmd.scriptName = inline, "-e"
	case file:
		var body []byte
		cmd.scriptName = target
		if target == "-" {
			cmd.scriptName = "stdin"
			body, err = io.ReadAll(stdin)
		} else {
			body, err = os.ReadFile(target)
			if err == nil {
				cmd.scriptFile, err = filepath.Abs(target)
			}
		}
		if err != nil {
			return nil, doUsage("reading script: %v", err)
		}
		cmd.code = string(body)
	default:
		cmd.action = target
	}
	return cmd, nil
}

func (cmd *doInvocation) printResult(value any) error {
	if value == true {
		value = nil
	}
	if value == nil && !cmd.json {
		return nil
	}
	encoder := json.NewEncoder(os.Stdout)
	if cmd.json {
		encoder.SetIndent("", "  ")
	}
	return encoder.Encode(value)
}

func doError(err error) error {
	if err == nil {
		return nil
	}
	if _, ok := asExitStatus(err); ok {
		return err
	}
	status := 1
	var failure *doFailure
	if errors.As(err, &failure) {
		status = failure.status
	}
	message, _, _ := strings.Cut(err.Error(), "\nstack traceback:")
	var target *targetError
	if errors.As(err, &target) {
		message = target.message()
		status = 3
	}
	var api *lua.ApiError
	if errors.As(err, &api) {
		if issue, ok := api.Cause.(*parse.Error); ok && issue.Pos.Line > 0 {
			message = fmt.Sprintf("%s:%d: %s near '%s'", issue.Pos.Source, issue.Pos.Line, issue.Message, issue.Token)
		}
	}
	fmt.Fprintln(os.Stderr, "Error:", strings.TrimSpace(message))
	if failure != nil && failure.usage {
		fmt.Fprintf(os.Stderr, "\nUsage:\n  %s\n\nRun \"saurus do --help\" for more information.\n", doSynopsis)
	}
	return exitStatus(status)
}

func (cmd *doInvocation) run(r *publicClient, p M, options map[string]string) error {
	p["origin"] = cmd.origin
	if client := first(options["-C"], options["--client"]); client != "" {
		t, err := r.target(client, "client", "", "")
		if err != nil {
			return err
		}
		p["client_id"] = t["client_id"]
	}
	if wid := str(p, "window_id"); wid != "" {
		window, err := r.target(wid, "window", str(p, "session_id"), "")
		if err != nil {
			return err
		}
		block, err := r.target(str(p, "block_id"), "block", str(window, "session_id"), str(window, "window_id"))
		if err != nil {
			return err
		}
		p["session_id"], p["block_id"] = block["session_id"], block["block_id"]
		delete(p, "window_id")
	}
	if cmd.scriptName == "" {
		return cmd.named(r, p)
	}
	args, err := cmd.args.resolve(nil)
	if err != nil {
		return doUsage("%v", err)
	}
	p["script"], p["script_name"], p["args"] = cmd.code, first(cmd.scriptFile, cmd.scriptName), args
	p["verbose"] = options["-v"] == "true" || options["--verbose"] == "true"
	p["all"] = options["--all"] == "true"
	out, err := r.runLua(p, cmd)
	if err != nil {
		return err
	}
	if code, _ := out["exit_code"].(int); code != 0 {
		return exitStatus(code)
	}
	return nil
}

var actionToken = regexp.MustCompile(`^[a-zA-Z0-9_.:-]+$`)

// Client rejections are not command line parsing errors, even when the
// client reports bad_request. Keep the client's explanation and exit code.
func clientActionError(err *requestError, target string) error {
	message := strings.TrimPrefix(err.message, "client.perform: ")
	status := 1
	switch err.code {
	case "bad_request":
		status = 2
	case "not_found":
		status = 3
	case "client_unavailable":
		status = 4
	case "not_supported":
		message += fmt.Sprintf(` Run "saurus -C %s actions" to see what it offers.`, target)
	case "timeout":
		message += "; the action may still run."
	case "refused", "internal", "conflict", "too_large":
	default:
		if actionToken.MatchString(err.code) {
			message += " (" + err.code + ")"
		}
	}
	return &doFailure{status: status, message: message}
}

// Server actions are advertised by the keymap. A desktop instead advertises
// its own catalog via client.inspect and receives an explicit client.perform.
func (cmd *doInvocation) named(r *publicClient, p M) error {
	catalog, err := r.actionCatalog("")
	if err != nil {
		return err
	}
	spec := findRow(catalog, "actions", "name", cmd.action)
	method := "client.action"
	var targetName string
	if spec == nil {
		id := str(p, "client_id")
		if id == "" {
			target, err := r.target("", "client", "", "")
			if err != nil {
				var missing *targetError
				if !errors.As(err, &missing) || missing.status != "not_found" {
					return err
				}
			}
			id = str(target, "client_id")
		}
		if id == "" {
			return fmt.Errorf(`no action named %q. Run "saurus actions" to list them.`, cmd.action)
		}
		info, err := r.actionCatalog(id)
		if err != nil {
			return err
		}
		spec = findRow(info, "actions", "name", cmd.action)
		if spec == nil {
			return fmt.Errorf(`no action named %q. Run "saurus actions" to list them.`, cmd.action)
		}
		p["client_id"] = id
		targetName = str(obj(obj(info, "client"), "info"), "label")
		if !actionToken.MatchString(targetName) || strings.HasPrefix(targetName, "-") {
			targetName = id
		}
		method = "client.perform"
	}
	args, err := cmd.args.resolve(obj(spec, "args"))
	if err != nil {
		return doUsage("%v", err)
	}
	p["action"] = cmd.action
	if len(args) > 0 {
		p["args"] = args
	}
	if str(spec, "kind") == "block" && str(p, "session_id") == "" && str(p, "block_id") == "" && str(p, "window_id") == "" {
		sid, _, bid, err := r.scope(p)
		if err != nil {
			return err
		}
		p["session_id"], p["block_id"] = sid, bid
	}
	params, err := r.actionParameters(p)
	if err != nil {
		return err
	}
	if method == "client.perform" {
		params["client_id"] = p["client_id"]
	}
	out, err := r.call(method, params)
	if err != nil {
		var failure *requestError
		if method == "client.perform" && errors.As(err, &failure) {
			return clientActionError(failure, targetName)
		}
		return err
	}
	if err := cmd.printResult(out["result"]); err != nil {
		return err
	}
	if method == "client.action" {
		return r.deliverQueue(cmd.action, str(p, "client_id"), cmd.origin, out, true)
	}
	return nil
}

func (cmd *doInvocation) scriptAction(vm *Runtime) (any, error) {
	meta, err := vm.invoke("_metadata")
	if err != nil {
		return nil, err
	}
	metadata, _ := meta.(M)
	spec, exists := obj(metadata, "actions")[cmd.action].(M)
	if !exists {
		keys, err := vm.invoke("_keys")
		if err != nil {
			return nil, err
		}
		entries, _ := keys.(M)
		var names []string
		for _, a := range asMaps(entries, "actions") {
			names = append(names, str(a, "name"))
		}
		message := fmt.Sprintf("%s defines no action named %q. It defines", cmd.scriptName, cmd.action)
		if len(names) == 0 {
			message += " no actions."
		} else {
			message += ": " + strings.Join(names, ", ") + "."
		}
		return nil, &doFailure{status: 3, message: message}
	}
	args, err := cmd.args.resolve(obj(spec, "args"))
	if err != nil {
		return nil, doUsage("%v", err)
	}
	return vm.invoke("_script_action", cmd.action, args)
}
