package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"

	"github.com/gorilla/websocket"
	"golang.org/x/term"
)

const usage = `Saurus • persistent terminals

  saurus new [name] [-c directory] [-- command ...]
  saurus ls | session new [name] | session inspect [name] | session rename [target] name
  saurus session move [name] (--before TARGET | --after TARGET | --index N)
  saurus window new [name] | window ls | window inspect [target] | window rename [target] name
  saurus window focus [name|next|prev] [--wrap] | window close TARGET ...
  saurus window move [name] [--to SESSION] [--before TARGET | --after TARGET | --index N]
  saurus wait TARGET [--for 30s] | swap BLOCK OTHER | move [BLOCK] DIRECTION ANCHOR
  saurus run [--wait] [--keep-open] [-s session] [--split right] [-- command ...]
  saurus split [-b block] [--split left|right|above|below] [--ratio 30]
  saurus send [-b block] [--submit] [text] | send-key [-b block] [--action press|repeat|release] key ...
  saurus open [-C CLIENT] URL|FILE ...
  saurus insert -s SESSION -b BLOCK -- FILE ...
  saurus capture [--trim] [--unwrap] [--active] [--format text|vt|html] | attach [-b block]
  saurus focus [target] | zoom [block] [--on|--off] | kill SESSION ...
  saurus block ls | block inspect [block] | block focus [block] | block close BLOCK ...
  saurus block types | block call METHOD [JSON|@file|-] [-b block]
  saurus do action [key=value ...] | do -e 'return rex.session.list()'
  saurus microphone install [--from DRIVER] [--dry-run] | microphone access
  saurus microphone status | microphone send [--wait] FILE | microphone listen FILE
  saurus speaker status | speaker record [--duration 10s] FILE | speaker play FILE
    Add -s SESSION. Use a PCM WAV file, or - for raw samples on stdin/stdout.
  saurus whoami [--json]
  saurus completion bash|zsh|fish|powershell|nu
  saurus terminfo status|show|setup|remove [--entry-only] [--system] [--dry-run] [--json]
  saurus terminfo host install DESTINATION [-- SSH_OPTIONS...] | host forget HOST | host ls
  saurus skill status|setup|remove|show [--project] [--agent AGENT] [--dry-run] [--session-naming]
  saurus keymap [--request FILE] [--json] | keymap --raw-config
  saurus actions | config path | config check [PATH] | config reload | events
  saurus rexd setup | rexd install PLUGIN | rexd daemon | rexd status
  saurus rexd background on|off|status [--json]
  saurus client ls [-s SESSION] [--all] [-q | --json] | client inspect [CLIENT]
  saurus home [set ENDPOINT [--label NAME] | unset] [--json]
  saurus hosts check [LABEL...] [--timeout 10s] [--json]
  saurus hosts list | add LABEL ENDPOINT... [--icon NAME] | remove LABEL
  saurus hosts edit LABEL [--label NAME] [--endpoint ENDPOINT ...] [--icon NAME]
  saurus api list [-q] | api describe method | api call method [json]
  saurus server [run|start|status|stop]
  saurus server install|uninstall [--user] [--dry-run] [ssh://HOST] [-- SERVER-FLAGS...]
  saurus server logs [-n N | --all] [--follow] [--state-dir DIR]
  saurus server run|start [--listen /absolute/path] [--state-dir DIR] [--config PATH]
    [--log-format text|json] [--log-level debug|info|warn|error] [--log-max-size 50MiB]
    [--block-dir DIR]... [--block-plugin-reload] [--restore=false] [--exit-empty] [--no-fs]
    [--websocket-origin-pattern ORIGIN] [--max-sessions N] [--max-windows N] [--max-blocks N] [--max-panes N]
  saurus server pairing open [name] | close | confirm ID | reject ID | remove ID
  saurus pair -  (read a Saurus pairing link from stdin)
  saurus server tailscale on [--hostname NAME] [--outbound] [--allow-tailnet-members]
    [--auth-key-file FILE|-] [--advertise-tag TAG] [--control-url URL]
  saurus server tailscale status | login | rename NAME | off | logout | pair
  saurus server run|start --tailscale [--tailscale-hostname NAME] [--tailscale-outbound]
    [--tailscale-allow-tailnet-members] [--tailscale-auth-key-file FILE|-]
    [--tailscale-advertise-tag TAG] [--tailscale-control-url URL]
  saurus forward new -L localPort:localhost:port | -R remotePort:localhost:port
  saurus forward open [--url-only] URL|HOST:PORT|PORT|BLOCK
  saurus forward share URL|HOST:PORT|PORT
  saurus forward ssh-agent [-s SESSION] [--agent PATH]
  saurus forward ls [-A] [-q | --json] | forward close ID... | forward close --orphaned
  saurus -S https://host.tailnet.ts.net ls
  saurus -S ssh://host ls | cp file host:path | forward localPort:host:port -S host

Use --json for structured results. Targets accept IDs, unique labels and ID suffixes.`

func main() {
	args := os.Args[1:]
	if filepath.Base(os.Args[0]) == "saurus-open" {
		args = append([]string{"open", "--"}, args...)
	}
	if e := run(args); e != nil {
		if s, ok := asExitStatus(e); ok {
			os.Exit(int(s))
		}
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}

// commandLine is argv split into positional words, flags and the command
// after "--", before any verb is looked at.
type commandLine struct {
	args    []string
	cmd     []string
	options map[string]string
	// forwards, agents, hostEndpoints and env collect flags that repeat.
	forwards                          []forwardSpec
	remoteArgs, agents, hostEndpoints []string
	env                               M
	// start is the index after the last -S/--server value: the words a
	// remote invocation passes on begin there.
	start int
}

// valueFlags are the flags that take a value, as --flag=value or as the
// next word. Any other flag is a switch and reads as "true". A flag missing
// from this set silently swallows nothing and leaves its value as a
// positional word, so add new value flags here.
var valueFlags = func() map[string]bool {
	set := map[string]bool{}
	for _, k := range []string{
		"--request", "-p", "--port", "--bind", "--color", originFlag, "--block-dir", "--timeout", "--endpoint", "--icon", "--auth-key-file", "--advertise-tag", "--tailscale-hostname", "--tailscale-control-url", "--tailscale-auth-key-file", "--tailscale-advertise-tag", "--duration", "--from",
		"--agent", "--log-format", "--log-level", "--log-max-size", "--lines", "-n", "--before", "--after", "--index", "--listen", "--state-dir", "--config", "--max-sessions", "--max-blocks", "--max-windows", "--max-panes", "--for", "--delta", "-L", "--local", "-R", "--remote", "--hostname", "--control-url", "--advertise-tags", "--format", "-c", "--cwd", "-s", "--session",
		"-w", "--window", "-b", "--block", "--ratio", "--split", "-C", "--client", "-S", "--server",
		"-e", "--eval", "--args", "--action", "-a", "--origin", "--env", "--shell", "--label", "--direction", "--to",
	} {
		set[k] = true
	}
	return set
}()

func parseCommandLine(argv []string) (*commandLine, error) {
	c := &commandLine{args: []string{}, cmd: []string{}, options: map[string]string{}, env: M{}}
	for i := 0; i < len(argv); i++ {
		v := argv[i]
		if v == "--" {
			c.cmd = argv[i+1:]
			break
		}
		if !strings.HasPrefix(v, "-") || v == "-" {
			c.args = append(c.args, v)
			continue
		}
		pos := i
		k, val, has := strings.Cut(v, "=")
		if valueFlags[k] {
			if !has {
				i++
				if i == len(argv) {
					return nil, fmt.Errorf("missing value for %s", k)
				}
				val = argv[i]
			}
			if k == "-L" || k == "-R" || k == "--local" || k == "--remote" {
				c.forwards = append(c.forwards, forwardSpec{k == "-R" || k == "--remote", val})
			}
			if k == "--endpoint" {
				c.hostEndpoints = append(c.hostEndpoints, val)
			}
			if k == "--agent" && !slices.Contains(c.agents, val) {
				c.agents = append(c.agents, val)
			}
			if k == "--env" {
				key, value, set := strings.Cut(val, "=")
				if !set {
					value = os.Getenv(key)
				}
				c.env[key] = value
			}
		} else if !has {
			val = "true"
		}
		if k == "-S" || k == "--server" {
			c.remoteArgs = append(c.remoteArgs, argv[c.start:pos]...)
			c.start = i + 1
		}
		if k == "--block-dir" && c.options[k] != "" {
			val = c.options[k] + "\x00" + val
		}
		if k == originFlag {
			if _, e := normalizeOrigin(val, true); e != nil {
				return nil, e
			}
		}
		if (k == originFlag || k == "--advertise-tag" || k == "--tailscale-advertise-tag") && c.options[k] != "" {
			val = c.options[k] + "," + val
		}
		c.options[k] = val
	}
	return c, nil
}

func run(argv []string) error {
	if len(argv) > 0 && argv[0] == "rexd" {
		return rexdCLI(argv[1:])
	}
	if len(argv) == 1 && argv[0] == "__resume" {
		return execResumeProgram()
	}
	if len(argv) == 3 && argv[0] == "tail-ssh" {
		return tailSSHCommand(argv[1], argv[2])
	}
	if len(argv) > 0 && argv[0] == "__complete" {
		for _, s := range suggestions(argv[1:]) {
			fmt.Println(s)
		}
		return nil
	}
	if len(argv) == 2 && argv[0] == "update-source" {
		return updateSource(argv[1], os.Stdin, os.Stdout)
	}
	parsed, err := parseCommandLine(argv)
	if err != nil {
		return err
	}
	args, cmd, options, forwards := parsed.args, parsed.cmd, parsed.options, parsed.forwards
	remoteArgs, agents, hostEndpoints, start, env := parsed.remoteArgs, parsed.agents, parsed.hostEndpoints, parsed.start, parsed.env
	arg := func(i int) string {
		if i < 0 || i >= len(args) {
			return ""
		}
		return args[i]
	}
	if arg(0) == "block" {
		switch arg(1) {
		case "send", "send-key", "capture", "zoom", "move", "swap":
			args = args[1:]
		}
	} else if arg(0) == "session" && (arg(1) == "new" || arg(1) == "kill") {
		args = args[1:]
	}
	verb, sub := arg(0), arg(1)
	if verb == "server" && sub == "tailscale" {
		if arg(2) == "" || options["--help"] != "" || options["-h"] != "" {
			fmt.Println(tailHelp)
			return nil
		}
		if len(cmd) > 0 || (arg(2) == "rename" && len(args) != 4) || (arg(2) != "rename" && len(args) != 3) {
			return fmt.Errorf("unexpected arguments, see saurus server tailscale --help")
		}
	}
	if verb == "" || verb == "help" || options["--help"] != "" || options["-h"] != "" {
		topic := verb
		if topic == "help" {
			topic = sub
		}
		switch topic {
		case "forward", "fwd":
			if verb == "help" {
				sub = arg(2)
			}
			switch sub {
			case "open":
				fmt.Println(forwardOpenHelp)
				return nil
			case "share":
				fmt.Println(forwardShareHelp)
				return nil
			case "ssh-agent":
				fmt.Println(forwardAgentHelp)
				return nil
			}
			fmt.Println(forwardHelp)
		case "capture":
			fmt.Println(captureHelp)
		case "send":
			fmt.Println(sendHelp)
		case "send-key":
			fmt.Println(sendKeyHelp)
		case "do":
			fmt.Println(doHelp)
		case "actions":
			fmt.Println(actionsHelp)
		case "keymap":
			fmt.Println(keymapHelp)
		case "client":
			fmt.Println(clientHelp)
		default:
			fmt.Println(usage)
		}
		return nil
	}
	var keymapRequest M
	if verb == "keymap" {
		if err := validateKeymap(append(args[1:], cmd...), options); err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			fmt.Fprintln(os.Stderr, keymapHelp)
			return exitStatus(2)
		}
		var err error
		keymapRequest, err = readKeymapRequest(options["--request"], os.Stdin)
		if err != nil {
			return doError(err)
		}
	}
	if verb == "capture" {
		if err := validateCapture(args[1:], cmd, options); err != nil {
			fmt.Fprintf(os.Stderr, "Error: %v\n\nUsage:\n  saurus capture [flags]\n\nRun \"saurus capture --help\" for more information.\n", err)
			return exitStatus(2)
		}
	}
	if verb == "client" {
		if sub == "" {
			fmt.Println(clientHelp)
			return nil
		}
		if err := validateClientCommand(args[1:], cmd, options); err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			fmt.Fprintln(os.Stderr, clientHelp)
			return exitStatus(2)
		}
	}
	if verb == "completion" {
		return shellCompletion(sub)
	}
	if verb == "terminfo" {
		return terminfoCommand(args[1:], options, cmd)
	}
	if verb == "skill" {
		if len(cmd) > 0 {
			return fmt.Errorf("unexpected skill arguments")
		}
		return skillCommand(args, agents, options)
	}
	if verb == "run" && len(cmd) == 0 {
		return fmt.Errorf("run requires -- COMMAND")
	}
	if (verb == "new" || verb == "run" || verb == "split" || (verb == "window" && sub == "new")) && options["--interactive"] == "true" && (len(cmd) == 0 || options["--shell"] == "none") {
		return fmt.Errorf("--interactive requires a command run through a shell")
	}
	if verb == "version" {
		if options["--json"] == "true" {
			fmt.Println(string(encoded(versionInfo())))
			return nil
		}
		fmt.Println("Saurus", version)
		return nil
	}
	if verb == "server" && (sub == "install" || sub == "uninstall") {
		return serviceCommand(args, options, cmd)
	}
	if verb == "server" && sub == "logs" {
		if len(args) != 2 || len(cmd) > 0 {
			return fmt.Errorf("use server logs [-n N | --all] [--follow]")
		}
		return readLogs(options, os.Stdout)
	}
	if verb == "server" && sub == "run" {
		if len(args) != 2 || len(cmd) > 0 {
			return fmt.Errorf("unexpected arguments for server run")
		}
		if options["-v"] != "" || options["--verbose"] != "" {
			options["--log-level"] = first(options["--log-level"], "debug")
			delete(options, "-v")
			delete(options, "--verbose")
		}
		opts, e := parseServerOptions(options)
		if e != nil {
			return e
		}
		return serve(opts)
	}
	if verb == "microphone" && (sub == "access" || sub == "install") {
		if len(args) != 2 || len(cmd) != 0 {
			return fmt.Errorf("unexpected arguments for microphone %s", sub)
		}
		for key := range options {
			if sub != "install" || (key != "--from" && key != "--dry-run") {
				return fmt.Errorf("unexpected option %s for local microphone %s", key, sub)
			}
		}
		return localAudioCommand(sub, options)
	}
	if verb == "config" && sub == "check" {
		if len(args) > 3 || len(cmd) > 0 {
			return fmt.Errorf("use saurus config check [PATH] [--json] on this machine")
		}
		return checkConfig(arg(2), options["--json"] == "true")
	}
	if verb == "config" && sub != "path" && sub != "reload" {
		return fmt.Errorf("use saurus config path, check [PATH], or reload")
	}
	if verb == "config" && sub == "path" {
		fmt.Println(configPath())
		return nil
	}
	if verb == "home" {
		return homeCLI(args[1:], options)
	}
	if verb == "hosts" {
		return hostCLI(args, options, hostEndpoints)
	}
	if verb == "pair" {
		if sub != "-" {
			return fmt.Errorf("use saurus pair - with a link on stdin")
		}
		data, e := io.ReadAll(io.LimitReader(os.Stdin, 8192))
		if e != nil {
			return e
		}
		name, _ := os.Hostname()
		result, e := pairingClient(context.Background(), strings.TrimSpace(string(data)), name)
		if e != nil {
			return e
		}
		fmt.Println(string(encoded(result)))
		return nil
	}
	host := first(options["-S"], options["--server"])
	if verb == "insert" {
		return insertFiles(host, first(options["-s"], options["--session"]), first(options["-b"], options["--block"]), cmd)
	}
	var paths []string
	recursive := options["-r"] != "" || options["--recursive"] != ""
	upload := false
	if verb == "cp" {
		var err error
		paths, host, upload, err = transferArgs(args, host)
		if err != nil {
			return err
		}
	}
	var keys keyBatch
	if verb == "send-key" {
		var err error
		keys, err = parseSendKeys(append(args[1:], cmd...), options)
		if err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			return exitStatus(2)
		}
	}
	var shortcut *forwardTarget
	if (verb == "forward" || verb == "fwd") && (sub == "open" || sub == "share") {
		targets := append(args[2:], cmd...)
		if len(targets) != 1 || len(forwards) != 0 {
			fmt.Fprintf(os.Stderr, "usage: saurus forward %s [options] TARGET\n", sub)
			return exitStatus(2)
		}
		var err error
		shortcut, err = parseForwardTarget(sub, targets[0], options)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return exitStatus(2)
		}
	}
	var agentPath string
	if (verb == "forward" || verb == "fwd") && sub == "ssh-agent" {
		if len(args) != 2 || len(cmd) > 0 || len(forwards) != 0 {
			fmt.Fprintln(os.Stderr, "usage: saurus forward ssh-agent [-s SESSION] [--agent PATH]")
			return exitStatus(2)
		}
		var err error
		agentPath, err = selectedAgentSocket(options)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return exitStatus(2)
		}
	}
	host = normalizeHostEndpoint(host)
	if strings.HasPrefix(host, "unix://") && !socketEndpoint(host) {
		return fmt.Errorf("expected unix:///absolute/path")
	}
	if host != "" && !socketEndpoint(host) && !strings.Contains(host, ":") {
		preference, err := readHome()
		if err != nil {
			return err
		}
		if !preference.Local {
			d, err := openDirectory(options)
			if err != nil {
				return err
			}
			row := d.find(host)
			d.close()
			if row != nil {
				host, err = chooseHost(row.Record)
				if err != nil {
					return err
				}
			}
		} else if local, e := dial(options["--autostart"] != "false"); e == nil {
			v, err := rpc(local, "hosts.list", M{})
			local.Close()
			if err != nil {
				return err
			}
			if h := namedHost(v, host); h != nil {
				host, err = chooseHost(h)
				if err != nil {
					return err
				}
			}
		}
	}
	forwardContext := context.Background()
	if host != "" && !networkEndpoint(host) && !socketEndpoint(host) {
		if agentPath != "" {
			return sshAgentForward(host, first(options["-s"], options["--session"]), agentPath)
		}
		if shortcut == nil && verb != "drop-file" && verb != "keymap" {
			return sshRun(host, verb, sub, append(remoteArgs, argv[start:]...), paths, recursive, upload, forwards)
		}
		ctx, endpoint, closeSocket, err := sshForwardSocket(host, options["--autostart"] != "false", shortcut)
		if err != nil {
			return err
		}
		defer closeSocket()
		forwardContext, host = ctx, endpoint
	}
	var text string
	if verb == "send" {
		var err error
		text, err = sendText(append(args[1:], cmd...), options, os.Stdin)
		if err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			fmt.Fprintln(os.Stderr, sendHelp)
			return exitStatus(2)
		}
	}
	var invocation *doInvocation
	if verb == "do" {
		var err error
		invocation, err = parseDo(append(args[1:], cmd...), options, os.Stdin)
		if err != nil {
			return doError(err)
		}
	}
	var c *websocket.Conn
	var hello M
	var input io.Reader = os.Stdin
	desktopRecovery := verb == "bridge" && options["--raw"] != "true" && options["--desktop-recovery"] == "true"
	if verb == "bridge" && options["--raw"] != "true" {
		hello = M{"kind": "app"}
		if desktopRecovery {
			hello["platform"] = "macos"
			// A fresh connection starts with a blank line, which older SSH
			// bridges also accept as whitespace before the first JSON request.
			// Keep the token off argv and pass any read-ahead on to the bridge.
			reader := bufio.NewReaderSize(os.Stdin, 256)
			token, err := reader.ReadSlice('\n')
			if err != nil {
				return err
			}
			hello["reconnect_token"] = string(token[:len(token)-1])
			input = reader
		}
	}
	var e error
	switch {
	case verb == "server" && sub == "start" && !networkEndpoint(host):
		if len(args) != 2 || len(cmd) > 0 {
			return fmt.Errorf("unexpected arguments for server start")
		}
		launch, err := serverStart(options, env)
		if err != nil {
			return err
		}
		c, e = dialWithStart(true, launch, &hello)
	case networkEndpoint(host):
		c, host, e = dialControl(context.Background(), host, websocket.Dialer{}, &hello)
	case socketEndpoint(host):
		if _, err := hostTarget(host); err != nil {
			return err
		}
		os.Setenv("SAURUS_SOCKET", socketURLPath(host))
		c, e = dial(false, &hello)
	default:
		c, e = dial(options["--autostart"] != "false" && !(verb == "server" && (sub == "status" || sub == "stop")), &hello)
	}
	if e != nil {
		if options["--autostart"] == "false" {
			fmt.Fprintln(os.Stderr, e)
			return exitStatus(4)
		}
		return e
	}
	if verb == "bridge" {
		defer c.Close()
	} else {
		defer gracefulClose(c)
	}
	if desktopRecovery {
		client := obj(hello, "client")
		state := M{"type": "saurus.recovery", "client_id": str(client, "id"), "resumed": flag(client, "resumed", false)}
		if endpoint, err := url.Parse(host); err == nil && endpoint.Scheme == "https" {
			state["endpoint_port"] = endpoint.Port()
		}
		if token := str(client, "reconnect_token"); len(token) <= 255 && !strings.ContainsAny(token, "\r\n") {
			state["token"] = token
		}
		if err := json.NewEncoder(os.Stdout).Encode(state); err != nil {
			return err
		}
	}
	if verb == "open" {
		return openItems(c, host, append(args[1:], cmd...), options)
	}
	public := str(obj(hello, "server"), "name") != "saurus"
	// Only adapted clients start the public control reader. Raw API calls
	// and native Saurus bridges continue to use their own wire format.
	connect := func() *publicClient {
		r := publicConnection(c, host)
		r.apiRevision = int(num(hello, "api_revision", num(hello, "api_server_revision", 0)))
		return r
	}
	if verb == "bridge" {
		if public && options["--raw"] != "true" {
			return connect().desktopBridge(input, os.Stdout, desktopRecovery)
		}
		frames := !public && options["--raw"] != "true" && flag(obj(hello, "server"), "terminal_frames", false)
		return bridge(c, host == "" && options["--raw"] != "true", input, desktopRecovery, frames)
	}
	if verb == "block" && slices.Contains([]string{"call", "focus", "inspect", "rename"}, sub) {
		return doError(connect().blockCLI(sub, append(args[2:], cmd...), options, public))
	}
	if verb == "send" || verb == "send-key" || verb == "capture" {
		return doError(connect().terminalCLI(verb, options, text, keys, os.Stdout))
	}
	sid := first(options["-s"], options["--session"])
	if verb == "client" {
		return doError(connect().clientCommand(args[1:], options, str(obj(hello, "client"), "id")))
	}
	if verb == "keymap" {
		return doError(connect().keymapCommand(keymapRequest, options, os.Stdout))
	}
	if verb == "actions" {
		if len(args) > 1 || len(cmd) > 0 {
			return fmt.Errorf("actions takes no arguments")
		}
		client := first(options["-C"], options["--client"])
		if host == "" {
			client = first(client, os.Getenv("SAURUS_CLIENT"))
		}
		return doError(connect().listActions(client, options["--json"] == "true"))
	}
	if verb == "preview-stream" {
		return previewStream(c, host, sid, first(options["-b"], options["--block"]), cmd, os.Stdout)
	}
	if verb == "drop-file" {
		ctx, stop := signal.NotifyContext(forwardContext, os.Interrupt, syscall.SIGTERM)
		defer stop()
		return dropFile(ctx, c, host, sid, first(options["-b"], options["--block"]), options["--cwd"], cmd, public, os.Stdout)
	}
	if verb == "microphone" || verb == "speaker" {
		if len(args) > 3 || len(cmd) > 0 {
			return fmt.Errorf("unexpected audio argument")
		}
		return audioCLI(c, host, sid, verb, sub, arg(2), options, public)
	}
	if verb == "insert-stream" {
		resolved, err := cliTarget(c, sid, "session", "", "")
		if err != nil {
			return err
		}
		sid = str(resolved, "session_id")
		if _, err = rpc(c, "session.attach", M{"session_id": sid}); err != nil {
			return err
		}
		bid := first(options["-b"], options["--block"])
		if !strings.HasPrefix(bid, "block:") {
			v, err := cliTarget(c, bid, "block", sid, "")
			if err != nil {
				return err
			}
			bid = str(v, "block_id")
		}
		return insertStream(c, host, sid, bid, os.Stdin)
	}
	if verb == "cp" {
		return doError(connect().copyFiles(sid, paths, upload, recursive))
	}
	p := M{}
	if verb == "forward" || verb == "fwd" {
		if strings.Contains(sub, ":") {
			forwards = append(forwards, forwardSpec{false, sub})
		}
		if sub == "new" || len(forwards) > 0 || agentPath != "" || shortcut != nil {
			// A named pane can belong to any session when -s is omitted.
			if sid != "" || public && (shortcut == nil || shortcut.block == "") {
				target, err := cliTarget(c, sid, "session", "", "")
				if err != nil {
					return err
				}
				sid = str(target, "session_id")
			}
			if shortcut != nil {
				sid, e = shortcut.resolve(c, sid)
				if e != nil {
					return e
				}
				forwards = []forwardSpec{{reverse: shortcut.share, spec: shortcut.bind + ":" + shortcut.address}}
			}
			return forwardCLI(forwardContext, c, host, sid, forwards, agentPath, options["--watch-stdin"] == "true", shortcut, str(obj(hello, "client"), "reconnect_token"))
		}
		if sub == "" {
			return fmt.Errorf("expected forward new, open, share, ssh-agent, ls or close")
		}
		return showForward(c, sid, sub, args[2:], options)
	}
	wid := first(options["-w"], options["--window"])
	bid := first(options["-b"], options["--block"])
	if host == "" && sid == "" && wid == "" && bid == "" && !(verb == "do" && options["--all"] == "true") {
		bid = os.Getenv("SAURUS_BLOCK")
	}
	if sid != "" {
		p["session_id"] = sid
	}
	if wid != "" {
		p["window_id"] = wid
	}
	if bid != "" {
		p["block_id"] = bid
	}
	if v := first(options["-C"], options["--client"]); v != "" && verb != "do" {
		id, err := clientTarget(c, v, false)
		if err != nil {
			return err
		}
		p["client_id"] = id
	}
	method := ""
	outKey := ""
	layout := func() M {
		opts := M{"env": env, "shell": options["--shell"]}
		if cwd := first(options["-c"], options["--cwd"]); cwd != "" {
			opts["cwd"] = cwd
		}
		if len(cmd) > 0 {
			opts["command"] = cmd
			if options["--shell"] == "none" {
				opts["login"] = false
			}
			opts["exit"] = M{"on_completion": options["--keep-open"] != "true"}
			opts["interactive"] = options["--interactive"] == "true"
		}
		return M{"block": M{"flavor": terminal + ".shell", "label": options["--label"], "options": opts}}
	}
	switch verb {
	case "server":
		method = "server." + sub
		if sub == "stop" && options["--if-idle"] == "true" {
			p["if_idle"] = true
		}
		if sub == "pairing" {
			method = "server.pairing." + arg(2)
			p = M{"name": arg(3), "device_id": arg(3)}
		}
		if sub == "tailscale" {
			if options["--auth-key-file"] != "" && networkEndpoint(host) {
				return fmt.Errorf("enrollment requires a local server")
			}
			if options["--auth-key"] != "" {
				return fmt.Errorf("use --auth-key-file instead of a command line key")
			}
			method, p, e = tailRequest(arg(2), arg(3), options)
			if e != nil {
				return e
			}
			outKey = "tailscale"
		}
		if sub == "start" || sub == "" || sub == "status" {
			method = "server.status"
			if !public && flag(obj(hello, "server"), "extended_status", false) {
				method = "saurus.status"
			}
		}
	case "whoami":
		if len(args) != 1 || len(cmd) > 0 {
			return fmt.Errorf("use saurus whoami [--json]")
		}
		return whoami(c, host, options["--json"] == "true")
	case "ls", "list":
		method = "session.list"
		outKey = "sessions"
	case "new":
		method = "session.create"
		p["label"] = sub
		p["initial_windows"] = []M{{"layout": layout(), "window_label": wid}}
	case "kill":
		selectors := args[1:]
		if len(selectors) == 0 && sid != "" {
			selectors = []string{sid}
		}
		return closeResources(c, "session", selectors, "", "")
	case "block", "session", "window":
		if verb == "block" && sub == "types" {
			method = "block_creator.list"
			p = M{}
			outKey = "creators"
			break
		}
		if sub == "move" && (verb == "window" || verb == "session") {
			if len(args) > 3 {
				return fmt.Errorf("expected one %s to move", verb)
			}
			q := arg(2)
			if verb == "window" {
				q = first(q, wid)
			} else {
				q = first(q, sid)
			}
			if q == "" && bid != "" {
				t, err := cliTarget(c, bid, "block", sid, "")
				if err != nil {
					return err
				}
				q = str(t, verb+"_id")
			}
			return reorderCLI(c, verb, q, sid, options)
		}
		if sub == "close" || sub == "kill" {
			selectors := args[2:]
			if len(selectors) == 0 {
				if key := str(p, verb+"_id"); key != "" {
					selectors = []string{key}
				}
			}
			if verb != "block" {
				wid = ""
			}
			return closeResources(c, verb, selectors, sid, wid)
		}
		if sub == "focus" && verb == "window" {
			if len(args) > 3 {
				return fmt.Errorf("expected a single target")
			}
			if arg(2) == "next" || arg(2) == "prev" {
				method = "session.focus_next_window"
				if arg(2) == "prev" {
					method = "session.focus_previous_window"
				}
				p["wrap"] = options["--wrap"] == "true"
				break
			}
			q := first(arg(2), str(p, verb+"_id"))
			if q == "" && bid != "" {
				method = "session.focus_block"
				break
			}
			t, err := cliTarget(c, q, verb, sid, "")
			if err != nil {
				return err
			}
			method = "session.focus_" + verb
			p = M{"session_id": t["session_id"], verb + "_id": t[verb+"_id"]}
			break
		}
		if sub == "new" && verb == "window" {
			method = "session.new_window"
			p["focus"] = options["--focus"] != "false"
			p["window_label"] = arg(2)
			p["layout"] = layout()
			break
		}
		if sub == "rename" {
			method = map[string]string{"session": "session.set_label", "window": "session.set_window_label"}[verb]
			if len(args) < 3 || len(args) > 4 {
				return fmt.Errorf("use %s rename [TARGET] LABEL", verb)
			}
			if len(args) == 4 {
				delete(p, "block_id")
				p[verb+"_id"] = arg(2)
			}
			p["label"] = args[len(args)-1]
			break
		}
		if arg(2) != "" {
			p[verb+"_id"] = arg(2)
			if verb != "block" {
				delete(p, "block_id")
			}
		}
		switch sub {
		case "inspect":
			if verb == "window" {
				q := first(arg(2), wid)
				kind := "window"
				if q == "" && bid != "" {
					kind = "block"
					q = bid
				}
				t, err := cliTarget(c, q, kind, sid, "")
				if err != nil {
					return err
				}
				p = M{"session_id": t["session_id"], "window_id": t["window_id"]}
			}
			method = "session.view"
			outKey = "view"
		case "ls", "list", "":
			method = map[string]string{"session": "session.list", "block": "session.list_blocks", "window": "session.view"}[verb]
			outKey = verb + "s"
		}
	case "wait":
		if public {
			result, err := connect().waitResource(sub, options)
			if err != nil {
				return err
			}
			if options["--json"] != "" {
				fmt.Println(string(encoded(result)))
			}
			return childStatus(result)
		}
		return waitCLI(c, sub, options, false)
	case "swap", "move":
		firstKey, dir, anchor := sub, arg(2), arg(3)
		if verb == "swap" {
			anchor = dir
			dir = ""
		} else if anchor == "" {
			firstKey, dir, anchor = bid, sub, arg(2)
		}
		if anchor == "" {
			return fmt.Errorf("missing second block")
		}
		one, e := cliTarget(c, firstKey, "block", sid, wid)
		if e != nil {
			return e
		}
		two, e := cliTarget(c, anchor, "block", str(one, "session_id"), "")
		if e != nil {
			return e
		}
		p = M{"block_id": one["block_id"], "other_block_id": two["block_id"]}
		method = "session.swap_blocks"
		if verb == "move" {
			if dir != "left" && dir != "right" && dir != "above" && dir != "below" {
				return fmt.Errorf("expected left, right, above or below")
			}
			method = "session.move_block"
			delete(p, "other_block_id")
			p["anchor_block_id"] = two["block_id"]
			n, e := strconv.Atoi(first(options["--ratio"], "50"))
			if e != nil || n <= 0 || n >= 100 {
				return fmt.Errorf("invalid ratio")
			}
			p["direction"] = "horizontal"
			if dir == "below" || dir == "above" {
				p["direction"] = "vertical"
			}
			p["side"] = "before"
			if dir == "right" || dir == "below" {
				p["side"] = "after"
				n = 100 - n
			}
			p["ratio"] = float64(n) / 100
		}
	case "resize":
		method = "session.resize_pane"
		if sub != "" {
			p["block_id"] = sub
		}
		p["direction"] = first(options["--direction"], "horizontal")
		n, e := strconv.Atoi(first(options["--ratio"], "50"))
		if e != nil || n <= 0 || n >= 100 {
			return fmt.Errorf("invalid ratio")
		}
		p["ratio"] = float64(n) / 100
	case "run", "split":
		p["layout"] = layout()
		p["focus"] = options["--no-focus"] == "" && options["--focus"] != "false"
		method = "session.new_window"
		if verb == "split" || options["--split"] != "" {
			method = "session.new_split"
			dir := options["--split"]
			p["direction"] = "horizontal"
			if dir == "below" || dir == "above" || dir == "up" || dir == "down" {
				p["direction"] = "vertical"
			}
			switch dir {
			case "", "left", "right", "up", "down", "above", "below":
			default:
				return fmt.Errorf("invalid split direction")
			}
			percent, err := strconv.Atoi(first(options["--ratio"], "50"))
			if err != nil || percent < 1 || percent > 99 {
				return fmt.Errorf("invalid split ratio")
			}
			ratio := float64(percent) / 100
			if dir == "left" || dir == "above" || dir == "up" {
				p["side"] = "before"
				p["ratio"] = ratio
			} else {
				p["side"] = "after"
				p["ratio"] = 1 - ratio
			}
		}
	case "attach":
		if public {
			return connect().attachTTY(p)
		}
		return attach(c, p)
	case "zoom":
		method = "session.zoom_block"
		if sub != "" {
			p["block_id"] = sub
		}
		if options["--on"] != "" || options["--off"] != "" {
			p["zoom"] = options["--on"] != ""
		}
	case "focus":
		method = "session.focus_block"
		if sub != "" {
			if strings.HasPrefix(sub, "window:") {
				method = "session.focus_window"
				p["window_id"] = sub
				delete(p, "block_id")
			} else {
				p["block_id"] = sub
			}
		}
	case "config":
		method = "server.config_reload"
	case "do":
		client := connect()
		if !public && !flag(obj(hello, "server"), "action_replies", false) {
			client.legacyActionCaller = str(hello, "client_id")
		}
		return doError(invocation.run(client, p, options))
	case "events":
		method = "session.attach_all"
		if options["--all"] == "true" {
			p["event_scope"] = "all"
		} else {
			p["event_scope"] = "session"
		}
		if sid != "" {
			method = "session.attach"
		}
	case "api":
		if sub == "list" || sub == "describe" {
			v, e := rpc(c, "help.all", M{})
			if e != nil {
				return e
			}
			if sub == "describe" && arg(2) == "" {
				return fmt.Errorf("expected method name")
			}
			return printCatalog(v, arg(2), options["-q"] != "" || options["--quiet"] != "", options["--json"] != "")
		}
		if sub != "call" {
			return fmt.Errorf("use api list, api describe METHOD or api call METHOD [JSON]")
		}
		method = arg(2)
		if data := arg(3); data != "" {
			if data == "-" {
				buf, _ := io.ReadAll(os.Stdin)
				data = string(buf)
			}
			if e := json.Unmarshal([]byte(data), &p); e != nil {
				return e
			}
		}
	}
	if method == "" {
		return fmt.Errorf("unknown command. See saurus help")
	}
	var result M
	var ext *publicClient
	if public && verb != "events" && verb != "api" {
		ext = connect()
		if options["--wait"] == "true" && method == "session.create" {
			if _, e = ext.call("session.attach_all", M{"event_scope": "all"}); e != nil {
				return e
			}
		}
		result, e = ext.request(method, p)
	} else {
		if public && verb == "events" && method == "session.attach" {
			t, err := cliTarget(c, sid, "session", "", "")
			if err != nil {
				return err
			}
			p = M{"session_id": t["session_id"]}
		}
		attachAPI := verb == "api" && (public || blockOperation(method))
		if (attachAPI || !public && (method == "client.action" || method == "client.key")) && method != "session.attach" && str(p, "session_id") != "" {
			if _, e = rpc(c, "session.attach", M{"session_id": p["session_id"]}); e != nil {
				return e
			}
		}
		result, e = rpc(c, method, p)
	}
	if outKey == "tailscale" && e == nil {
		result = obj(result, "tailscale")
		if arg(2) == "pair" {
			return printTailAddress(result, options["--json"] == "true")
		}
	}
	if e != nil {
		return e
	}
	if !public && verb != "api" {
		creationIDs(method, result)
	}
	if (verb == "run" || verb == "split" || verb == "new") && options["--wait"] == "true" {
		fmt.Println(string(encoded(result)))
		if ext != nil {
			key := str(result, "block_id")
			if key == "" {
				return fmt.Errorf("server returned no terminal ID")
			}
			v, e := ext.waitExit(key, 0)
			if e != nil {
				return e
			}
			return childStatus(v)
		}
		return waitCLI(c, str(result, "block_id"), options, true)
	}
	if verb == "events" {
		for {
			_, data, e := c.ReadMessage()
			if e != nil {
				return e
			}
			var frame M
			if json.Unmarshal(data, &frame) == nil && str(frame, "type") == "event" {
				fmt.Println(string(encoded(frame["payload"])))
			}
		}
	}
	if verb == "config" && sub == "reload" {
		diagnostics := asMaps(result, "diagnostics")
		if options["--json"] == "true" {
			fmt.Println(string(encoded(result)))
		} else {
			fmt.Printf("generation: %v\n", result["generation"])
			for _, item := range diagnostics {
				fmt.Printf("%s %s: %s\n", item["severity"], item["source"], item["message"])
			}
		}
		if hasErrors(diagnostics) {
			return fmt.Errorf("the configuration has errors")
		}
		return nil
	}
	if verb == "window" && sub == "inspect" {
		row := findRow(result, "windows", "window_id", str(p, "window_id"))
		if row == nil {
			return fmt.Errorf("window unavailable")
		}
		row["session_id"] = p["session_id"]
		result = row
	}
	if options["--json"] != "" {
		fmt.Println(string(encoded(result)))
		return nil
	}
	if outKey == "tailscale" {
		printTailStatus(result)
		return nil
	}
	if items := list(result, outKey); items != nil {
		for _, v := range items {
			o, _ := v.(M)
			if outKey == "sessions" && (options["-q"] == "true" || options["--quiet"] == "true") {
				fmt.Println(str(o, "session_id"))
				continue
			}
			if outKey == "creators" {
				fmt.Println(string(encoded(o)))
				continue
			}
			fmt.Printf("%s\t%s\n", first(str(o, strings.TrimSuffix(outKey, "s")+"_id"), str(o, "window_id")), first(str(o, "label"), str(o, "title"), str(o, "program")))
		}
		return nil
	}
	if len(result) > 0 {
		buf, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(buf))
	}
	return nil
}
func external(name string, args ...string) error {
	path, err := exec.LookPath(name)
	if err != nil {
		return err
	}
	// The UI owns the lifetime of its SSH clients. Replacing the CLI ensures
	// that closing the bridge or cancelling a forward terminates SSH itself.
	return syscall.Exec(path, append([]string{name}, args...), os.Environ())
}
func attach(c *websocket.Conn, p M) error {
	if sid := str(p, "session_id"); strings.HasPrefix(sid, "session:") {
		if _, err := rpc(c, "session.attach", M{"session_id": sid}); err != nil {
			return err
		}
	}
	v, e := rpc(c, "session.describe_block", p)
	if e != nil {
		return e
	}
	key := str(obj(v, "block"), "block_id")
	state, e := term.MakeRaw(0)
	if e != nil {
		return e
	}
	defer term.Restore(0, state)
	if e := c.WriteJSON(M{"method": "saurus.watch", "payload": M{"blocks": []string{key}}}); e != nil {
		return e
	}
	done := make(chan error, 1)
	go func() {
		for {
			var msg struct{ Data []byte }
			if e := c.ReadJSON(&msg); e != nil {
				done <- e
				return
			}
			os.Stdout.Write(msg.Data)
		}
	}()
	input := make(chan []byte)
	go func() {
		for {
			buf := make([]byte, 4096)
			n, e := os.Stdin.Read(buf)
			if e != nil {
				close(input)
				return
			}
			input <- buf[:n]
		}
	}()
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGWINCH)
	defer signal.Stop(sig)
	sig <- syscall.SIGWINCH
	for {
		var method string
		var a M
		select {
		case err := <-done:
			return err
		case data := <-input:
			if len(data) == 0 || data[0] == 0x1d {
				return nil
			}
			method = "write"
			a = M{"data": string(data)}
		case <-sig:
			cols, rows, _ := term.GetSize(0)
			method = "resize"
			a = M{"cols": cols, "rows": rows}
		}
		if e := c.WriteJSON(M{"method": "block.method", "payload": M{"block_id": key, "method": method, "args": a}}); e != nil {
			return e
		}
	}
}
