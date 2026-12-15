package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"strings"
	"syscall"

	"github.com/gorilla/websocket"
	"golang.org/x/term"
)

const usage = `Saurus • persistent terminals

  saurus new [name] [-c directory] [-- command ...]
  saurus ls | session inspect [name] | session rename name
  saurus window new [name] | window ls | window rename name
  saurus wait TARGET [--for 30s] | swap BLOCK OTHER | move [BLOCK] DIRECTION ANCHOR
  saurus run [--wait] [--keep-open] [-s session] [--split right] [-- command ...]
  saurus split [-b block] [--split left|right|above|below] [--ratio 30]
  saurus send [-b block] [--enter] text | send-key [-b block] key ...
  saurus capture [--trim] [--active] [--vt] | attach [-b block]
  saurus focus [target] | zoom [block] [--on|--off] | kill [session]
  saurus block ls | block inspect [block] | block close [block]
  saurus do action [key=value ...] | do -e 'return rex.session.list()'
  saurus actions | keymap | config path | config reload | events
  saurus client ls | hosts [add label ssh://host|remove label]
  saurus api list [-q] | api describe method | api call method [json]
  saurus server [run|start|status|stop]
  saurus server run [--listen unix:///path] [--state-dir DIR] [--config PATH]
    [--restore=false] [--exit-empty] [--no-fs]
    [--max-sessions N] [--max-windows N] [--max-blocks N] [--max-panes N]
  saurus server pairing open [name] | close | confirm ID | reject ID | remove ID
  saurus pair -  (read a Saurus pairing link from stdin)
  saurus server tailscale enable [--hostname NAME] | login | rename NAME | disable | logout
  saurus forward new -L localPort:localhost:port | -R remotePort:localhost:port
  saurus forward ls | forward close BLOCK
  saurus -S https://host.tailnet.ts.net ls
  saurus -S ssh://host ls | cp file host:path | forward localPort:host:port -S host

Use --json for structured results. Targets accept IDs, unique labels and ID suffixes.`

func main() {
	if e := run(os.Args[1:]); e != nil {
		if s, ok := e.(exitStatus); ok {
			os.Exit(int(s))
		}
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}
func run(argv []string) error {
	args := []string{}
	cmd := []string{}
	options := map[string]string{}
	var forwards []forwardSpec
	env := M{}
	for i := 0; i < len(argv); i++ {
		v := argv[i]
		if v == "--" {
			cmd = argv[i+1:]
			break
		}
		if !strings.HasPrefix(v, "-") || v == "-" {
			args = append(args, v)
			continue
		}
		k, val, has := strings.Cut(v, "=")
		switch k {
		case "--listen", "--state-dir", "--config", "--max-sessions", "--max-blocks", "--max-windows", "--max-panes", "--for", "--delta", "-L", "--local", "-R", "--remote", "--hostname", "--control-url", "--advertise-tags", "--format", "-c", "--cwd", "-s", "--session", "-w", "--window", "-b", "--block", "--ratio", "--split", "-C", "--client", "-S", "--server", "-e", "--env", "--shell", "--label", "--direction", "--to":
			if !has {
				i++
				if i == len(argv) {
					return fmt.Errorf("missing value for %s", k)
				}
				val = argv[i]
			}
			if k == "-L" || k == "-R" || k == "--local" || k == "--remote" {
				forwards = append(forwards, forwardSpec{k == "-R" || k == "--remote", val})
			}
			if k == "--env" {
				key, value, set := strings.Cut(val, "=")
				if !set {
					value = os.Getenv(key)
				}
				env[key] = value
			}
		default:
			if !has {
				val = "true"
			}
		}
		options[k] = val
	}
	arg := func(i int) string {
		if i < 0 || i >= len(args) {
			return ""
		}
		return args[i]
	}
	verb, sub := arg(0), arg(1)
	if verb == "" || verb == "help" || options["--help"] != "" || options["-h"] != "" {
		fmt.Println(usage)
		return nil
	}
	if verb == "run" && len(cmd) == 0 {
		return fmt.Errorf("run requires -- COMMAND")
	}
	if (verb == "new" || verb == "run" || verb == "split" || (verb == "window" && sub == "new")) && options["--interactive"] == "true" && (len(cmd) == 0 || options["--shell"] == "none") {
		return fmt.Errorf("--interactive requires a command run through a shell")
	}
	if verb == "version" {
		fmt.Println("Saurus", version)
		return nil
	}
	if verb == "server" && sub == "run" {
		if len(args) != 2 || len(cmd) > 0 {
			return fmt.Errorf("unexpected arguments for server run")
		}
		opts, e := parseServerOptions(options)
		if e != nil {
			return e
		}
		return serve(opts)
	}
	if verb == "config" && sub == "path" {
		fmt.Println(configPath())
		return nil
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
	if host != "" && !strings.Contains(host, "://") {
		if local, e := dial(true); e == nil {
			v, _ := rpc(local, "hosts.list", M{})
			local.Close()
			for _, a := range list(v, "hosts") {
				h, _ := a.(M)
				if str(h, "label") == host {
					host = str(h, "address")
				}
			}
		}
	}
	if host != "" && !strings.HasPrefix(host, "https://") && !strings.HasPrefix(host, "unix://") {
		dest, e := sshTarget(host)
		if e != nil {
			return e
		}
		if verb == "cp" {
			opts := []string{"-p"}
			if recursive {
				opts = append(opts, "-r")
			}
			opts = append(opts, "--")
			for i, path := range paths {
				if upload == (i == len(paths)-1) {
					path = dest + ":" + path
				}
				opts = append(opts, path)
			}
			return external("scp", opts...)
		}
		if verb == "forward" || verb == "fwd" {
			opts := []string{"-o", "ExitOnForwardFailure=yes", "-N"}
			if len(forwards) == 0 && strings.Contains(sub, ":") {
				forwards = append(forwards, forwardSpec{false, sub})
			}
			if len(forwards) == 0 {
				return fmt.Errorf("use -L or -R for SSH forwarding")
			}
			for _, item := range forwards {
				k := "-L"
				if item.reverse {
					k = "-R"
				}
				opts = append(opts, k, item.spec)
			}
			return external("ssh", append(opts, "--", dest)...)
		}
		if verb == "bridge" {
			return external("ssh", "-T", "-o", "BatchMode=yes", "--", dest, "saurus bridge")
		}
		var pass []string
		for i := 0; i < len(argv); i++ {
			if argv[i] == "-S" || argv[i] == "--server" {
				i++
				continue
			}
			if strings.HasPrefix(argv[i], "-S=") || strings.HasPrefix(argv[i], "--server=") {
				continue
			}
			pass = append(pass, "'"+strings.ReplaceAll(argv[i], "'", "'\\''")+"'")
		}
		return external("ssh", "-T", "--", dest, "saurus "+strings.Join(pass, " "))
	}
	var c *websocket.Conn
	var e error
	switch {
	case strings.HasPrefix(host, "https://"):
		c, e = dialTLS(host)
	case strings.HasPrefix(host, "unix://"):
		if !strings.HasPrefix(host, "unix:///") {
			return fmt.Errorf("expected unix:///absolute/path")
		}
		os.Setenv("SAURUS_SOCKET", strings.TrimPrefix(host, "unix://"))
		c, e = dial(false)
	default:
		c, e = dial(options["--autostart"] != "false" && !(verb == "server" && (sub == "status" || sub == "stop")))
	}
	if e != nil {
		return e
	}
	defer c.Close()
	if verb == "cp" {
		return copyFiles(c, host, first(options["-s"], options["--session"]), paths, upload, recursive)
	}
	if verb == "bridge" {
		return bridge(c)
	}
	p := M{}
	sid := first(options["-s"], options["--session"])
	if verb == "forward" || verb == "fwd" {
		if strings.Contains(sub, ":") {
			forwards = append(forwards, forwardSpec{false, sub})
		}
		if sub == "new" || len(forwards) > 0 {
			return forwardCLI(c, host, sid, forwards)
		}
		return showForward(c, sid, sub, arg(2), options["--json"] != "")
	}
	wid := first(options["-w"], options["--window"])
	bid := first(options["-b"], options["--block"])
	if sid == "" && wid == "" && bid == "" {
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
	if v := first(options["-C"], options["--client"]); v != "" {
		p["client_id"] = v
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
			opts["exit"] = M{"on_completion": options["--keep-open"] != "true"}
			opts["interactive"] = options["--interactive"] == "true"
		}
		return M{"block": M{"flavor": terminal + ".shell", "label": options["--label"], "options": opts}}
	}
	switch verb {
	case "server":
		method = "server." + sub
		if sub == "pairing" {
			method = "server.pairing." + arg(2)
			p = M{"name": arg(3), "device_id": arg(3)}
		}
		if sub == "tailscale" {
			method = "server.tailscale." + arg(2)
			p = M{"hostname": first(options["--hostname"], arg(3)), "control_url": options["--control-url"], "allow_tailnet_members": options["--allow-tailnet-members"] == "true"}
			if tags := options["--advertise-tags"]; tags != "" {
				p["advertise_tags"] = strings.Split(tags, ",")
			}
			if arg(2) == "status" || arg(2) == "" {
				method = "server.status"
				outKey = "tailscale"
			}
		}
		if sub == "start" || sub == "" {
			method = "server.status"
		}
	case "whoami":
		method = "server.whoami"
	case "ls", "list":
		method = "session.list"
		outKey = "sessions"
	case "new":
		method = "session.create"
		p["label"] = sub
		p["initial_windows"] = []M{{"layout": layout(), "window_label": wid}}
	case "kill":
		method = "session.destroy"
		if sub != "" {
			p = M{"session_id": sub}
		}
	case "block", "session", "window":
		if sub == "new" && verb == "window" {
			method = "session.new_window"
			p["focus"] = options["--focus"] != "false"
			p["window_label"] = arg(2)
			p["layout"] = layout()
			break
		}
		if sub == "rename" {
			method = map[string]string{"session": "session.set_label", "block": "session.set_block_label", "window": "session.set_window_label"}[verb]
			p["label"] = arg(2)
			break
		}
		if arg(2) != "" {
			p[verb+"_id"] = arg(2)
			if verb != "block" {
				delete(p, "block_id")
			}
		}
		switch sub {
		case "close", "kill":
			method = map[string]string{"session": "session.destroy", "block": "block.close", "window": "session.close_window"}[verb]
		case "inspect":
			method = "session.view"
			outKey = "view"
			if verb == "block" {
				method = "session.describe_block"
				outKey = ""
			}
		case "ls", "list", "":
			method = map[string]string{"session": "session.list", "block": "session.list_blocks", "window": "session.view"}[verb]
			outKey = verb + "s"
		}
	case "wait":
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
				p["ratio"] = 1 - ratio
			}
		}
	case "send", "send-key":
		method = "block.method"
		p["method"] = "write"
		parts := args[1:]
		if len(cmd) > 0 {
			parts = cmd
		}
		text := strings.Join(parts, " ")
		if verb == "send-key" {
			text = ""
			for _, v := range parts {
				text += keyBytes(v)
			}
		} else if text == "-" || len(parts) == 0 {
			data, _ := io.ReadAll(os.Stdin)
			text = string(data)
		}
		if options["--submit"] != "" {
			text = strings.TrimSuffix(strings.TrimSuffix(text, "\n"), "\r") + "\r"
		} else if options["--enter"] != "" {
			text += "\r"
		}
		p["args"] = M{"data": text}
	case "capture":
		method = "block.method"
		p["method"] = "format"
		a := M{"trim": options["--trim"] != "", "active": options["--active"] != ""}
		if format := options["--format"]; format != "" {
			a["format"] = format
		}
		if options["--vt"] != "" {
			a["format"] = "vt"
		}
		p["args"] = a
	case "attach":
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
	case "client":
		method = "client.list"
		outKey = "clients"
	case "hosts":
		method = "hosts.list"
		outKey = "hosts"
		if sub == "add" {
			method = "hosts.put"
			p = M{"label": arg(2), "address": arg(3)}
		} else if sub == "remove" {
			method = "hosts.remove"
			p = M{"label": arg(2)}
		}
	case "config":
		method = "server.config_reload"
	case "actions", "keymap":
		method = "client.keymap"
		outKey = "actions"
		if verb == "keymap" {
			outKey = "bindings"
		}
	case "do":
		p["all"] = options["--all"] == "true"
		method = "client.action"
		p["action"] = sub
		params := M{}
		if code := options["-e"]; code != "" {
			method = "lua.run"
			p["script"] = code
		} else if strings.HasSuffix(sub, ".lua") || sub == "-" {
			var buf []byte
			if sub == "-" {
				buf, e = io.ReadAll(os.Stdin)
			} else {
				buf, e = os.ReadFile(sub)
			}
			if e != nil {
				return e
			}
			method = "lua.run"
			p["script"] = string(buf)
		}
		for i := 2; i < len(args); i++ {
			k, v, _ := strings.Cut(args[i], "=")
			var x any
			if json.Unmarshal([]byte(v), &x) != nil {
				x = v
			}
			params[k] = x
		}
		p["args"] = params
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
	result, e := rpc(c, method, p)
	if outKey == "tailscale" && e == nil {
		result = obj(result, "tailscale")
	}
	if e != nil && method == "client.action" && strings.Contains(e.Error(), "unknown action") {
		result, e = rpc(c, "client.perform", p)
	}
	if e != nil {
		return e
	}
	if (verb == "run" || verb == "split" || verb == "new") && options["--wait"] == "true" {
		fmt.Println(string(encoded(result)))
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
	if verb == "do" && num(result, "exit_code", 0) > 0 {
		os.Exit(int(num(result, "exit_code", 1)))
	}
	if options["--json"] != "" {
		fmt.Println(string(encoded(result)))
		return nil
	}
	if verb == "capture" {
		fmt.Println(str(result, "content"))
		return nil
	}
	if verb == "do" {
		if result["result"] != nil {
			fmt.Println(string(encoded(result["result"])))
		}
		return nil
	}
	if items := list(result, outKey); items != nil {
		for _, v := range items {
			o, _ := v.(M)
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
