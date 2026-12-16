package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"text/tabwriter"

	"github.com/gorilla/websocket"
)

const forwardHelp = `Manage session port forwards and Unix sockets.

  saurus forward new [-s SESSION] -L [LOOPBACK:]PORT:HOST:PORT
  saurus forward new [-s SESSION] -R [LOOPBACK:]PORT:HOST:PORT
  saurus forward open [--url-only] [-s SESSION] URL|HOST:PORT|PORT|BLOCK
  saurus forward share [-s SESSION] URL|HOST:PORT|PORT
  saurus forward ssh-agent [-s SESSION] [--agent PATH]
  saurus forward ls [-s SESSION | -A] [--json | -q] [--short=false]
  saurus forward close [-s SESSION] (ID... | --orphaned | --all)

-L listens on this machine. -R listens on the server. Repeat either flag
to manage several forwards together. Port 0 chooses an available listener.
Listeners default to loopback. Use '*' for all interfaces. For Unix
sockets use absolute paths or ~/ paths on the server. Relative paths like ./app.sock work on
the client. The helper reconnects to the original blocks if the native
control connection drops. Existing connections are reset.

After a crash, repeat a fixed mapping on the same machine to recover its
idle forward. Native helpers publish the short hostname as their label.
Port 0 requests a new listener each time the command starts.

The list marks a disconnected client as away while its record is retained.
--orphaned closes only forwards with no remaining client record. --all on
close acts only in the selected session. -A on ls includes every session.`

func forwardRow(sid string, block, info M, clients map[string]M) M {
	r := M{"session_id": sid, "block_id": block["block_id"], "connections": info["connections"]}
	if str(info, "flavor") == "listen" {
		r["direction"] = "remote"
		if s := str(info, "address"); s != "" {
			r["listen"] = s
		}
		if s := str(info, "client_target"); s != "" {
			r["connect"] = s
		}
	} else {
		r["direction"] = "local"
		if s := str(info, "client_address"); s != "" {
			r["listen"] = s
		}
		if s := str(info, "target"); s != "" {
			r["connect"] = s
		}
	}
	owner := first(str(block, "owner"), str(info, "last_owner"))
	client := clients[owner]
	switch {
	case str(block, "owner") != "":
		r["state"] = "active"
	case client != nil:
		r["state"] = "away"
	default:
		r["state"] = "orphaned"
		return r
	}
	r["client"] = owner
	if label := str(obj(client, "info"), "label"); label != "" {
		r["client_label"] = label
	}
	return r
}

func sessionForwards(c *websocket.Conn, sid string, clients map[string]M) ([]M, error) {
	if _, err := rpc(c, "session.attach", M{"session_id": sid}); err != nil {
		return nil, err
	}
	return forwardRows(sid, clients, func(method string, args M) (M, error) {
		return rpc(c, method, args)
	})
}

func forwardRows(sid string, clients map[string]M, call func(string, M) (M, error)) ([]M, error) {
	a := M{"session_id": sid}
	view, err := call("session.list_blocks", a)
	if err != nil {
		return nil, err
	}
listing:
	for refreshed := false; ; refreshed = true {
		var rows []M
		for _, b := range asMaps(view, "blocks") {
			if str(b, "creator_name") != tunnel {
				continue
			}
			key := str(b, "block_id")
			info, err := call(tunnel+".info", M{"session_id": sid, "block_id": key})
			if err != nil {
				// A replacement may close a listener between list and info.
				// Retry once only if a fresh view confirms the ID disappeared.
				if !refreshed {
					fresh, e := call("session.list_blocks", a)
					if e == nil && findRow(fresh, "blocks", "block_id", key) == nil {
						view = fresh
						continue listing
					}
				}
				return nil, err
			}
			rows = append(rows, forwardRow(sid, b, info, clients))
		}
		return rows, nil
	}
}

func forwardID(id string, short bool) string {
	if short && len(id) > 6 {
		return id[len(id)-6:]
	}
	return id
}

func showForward(c *websocket.Conn, sid, sub string, ids []string, options map[string]string) error {
	closeBlocks := sub == "close"
	if !closeBlocks && sub != "ls" && sub != "list" {
		return fmt.Errorf("expected forward new, open, share, ssh-agent, ls or close")
	}
	all := options["--all"] == "true"
	orphaned := options["--orphaned"] == "true"
	allSessions := options["-A"] == "true" || (!closeBlocks && all)
	quiet := options["-q"] == "true" || options["--quiet"] == "true"
	jsonOut := options["--json"] == "true"
	if closeBlocks {
		if allSessions || all && orphaned || (all || orphaned) == (len(ids) > 0) {
			return fmt.Errorf("specify forward IDs, --orphaned or --all for one session")
		}
	} else if len(ids) > 0 || orphaned || quiet && jsonOut {
		return fmt.Errorf("use forward ls [-A] [--json | -q]")
	}

	var sessions []string
	labels := map[string]string{}
	if allSessions {
		list, err := rpc(c, "session.list", M{})
		if err != nil {
			return err
		}
		for _, v := range asMaps(list, "sessions") {
			key := str(v, "session_id")
			sessions = append(sessions, key)
			labels[key] = str(v, "label")
		}
	} else {
		target, err := cliTarget(c, sid, "session", "", "")
		if err != nil {
			return err
		}
		sid = str(target, "session_id")
		sessions = []string{sid}
	}

	online, err := rpc(c, "client.list", M{})
	if err != nil {
		return err
	}
	clients := map[string]M{}
	for _, v := range asMaps(online, "clients") {
		clients[str(v, "client_id")] = v
	}
	rows := []M{}
	for _, key := range sessions {
		selected, err := sessionForwards(c, key, clients)
		if err != nil {
			return err
		}
		rows = append(rows, selected...)
	}
	if closeBlocks {
		return closeForwards(c, sid, rows, ids, orphaned)
	}
	if jsonOut {
		return json.NewEncoder(os.Stdout).Encode(M{"forwards": rows})
	}
	if quiet {
		for _, v := range rows {
			fmt.Println(v["block_id"])
		}
		return nil
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 2, 2, ' ', 0)
	if len(sessions) > 1 {
		fmt.Fprint(w, "SESSION\t")
	}
	fmt.Fprintln(w, "STATE\tID\tDIRECTION\tCLIENT\tLISTEN\tCONNECT\tCONNS")
	short := options["--short"] != "false"
	warn := false
	for _, v := range rows {
		if len(sessions) > 1 {
			fmt.Fprint(w, labels[str(v, "session_id")], "\t")
		}
		direction := "client -> server"
		if str(v, "direction") == "remote" {
			direction = "server -> client"
		}
		label := first(str(v, "client_label"), forwardID(str(v, "client"), short), "-")
		fmt.Fprintf(w, "%s\t%s\t%s\t%s\t%s\t%s\t%v\n", v["state"], forwardID(str(v, "block_id"), short), direction, label, first(str(v, "listen"), "-"), first(str(v, "connect"), "-"), v["connections"])
		warn = warn || str(v, "state") == "orphaned"
	}
	if warn {
		fmt.Fprintln(os.Stderr, "Orphaned forwards remain. Use saurus forward close --orphaned in the affected session.")
	}
	return w.Flush()
}

func closeForwards(c *websocket.Conn, sid string, rows []M, ids []string, orphaned bool) error {
	// Resolve the entire selection before closing anything. A typo or
	// ambiguous short ID must not partially close a group.
	keys := map[string]bool{}
	for _, key := range ids {
		match := ""
		for _, row := range rows {
			name := str(row, "block_id")
			if name == key || (len(key) >= 4 && strings.HasSuffix(name, key)) {
				if match != "" {
					return fmt.Errorf("ambiguous forward ID %q", key)
				}
				match = name
			}
		}
		if match == "" {
			return fmt.Errorf("unknown forward ID %q", key)
		}
		keys[match] = true
	}
	for _, row := range rows {
		key := str(row, "block_id")
		if len(ids) > 0 && !keys[key] || orphaned && str(row, "state") != "orphaned" {
			continue
		}
		args := M{"session_id": sid, "block_id": key}
		if orphaned {
			// A reconnect may have claimed it since the list was fetched.
			current, err := rpc(c, "session.describe_block", args)
			if err != nil {
				return err
			}
			if str(obj(current, "block"), "owner") != "" {
				continue
			}
		}
		if _, err := rpc(c, "block.close", args); err != nil {
			return err
		}
	}
	return nil
}
