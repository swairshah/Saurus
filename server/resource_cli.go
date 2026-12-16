package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strconv"
	"strings"

	"github.com/gorilla/websocket"
)

func clientTarget(c *websocket.Conn, query string, liveOnly bool) (string, error) {
	if strings.HasPrefix(query, "client:") {
		return query, nil
	}
	p := M{}
	if query == "" {
		p["kinds"] = []string{"app"}
	}
	response, e := rpc(c, "client.list", p)
	if e != nil {
		return "", e
	}
	return matchClient(asMaps(response, "clients"), query, liveOnly)
}

func matchClient(clients []M, query string, liveOnly bool) (string, error) {
	var matches []string
	for _, row := range clients {
		// Both servers list resumable clients during the recovery window.
		// They can be inspected, but cannot receive an open request.
		if liveOnly && str(row, "connection_state") == "lost" {
			continue
		}
		info := obj(row, "info")
		id := str(row, "client_id")
		if query == "" || query == first(str(row, "label"), str(info, "label")) || len(query) >= 4 && strings.HasSuffix(id, query) {
			matches = append(matches, id)
		}
	}
	if len(matches) != 1 {
		return "", fmt.Errorf("expected one connected client for %q, found %d", query, len(matches))
	}
	return matches[0], nil
}

func readObjectArg(raw string) (M, error) {
	var data []byte
	var err error
	switch {
	case raw == "":
		return nil, nil
	case raw == "-":
		data, err = io.ReadAll(os.Stdin)
	case strings.HasPrefix(raw, "@"):
		data, err = os.ReadFile(raw[1:])
	default:
		data = []byte(raw)
	}
	if err != nil {
		return nil, err
	}
	var args M
	if err = json.Unmarshal(data, &args); err != nil {
		return nil, err
	}
	if args == nil {
		return nil, fmt.Errorf("expected a JSON object")
	}
	return args, nil
}

func moveBefore(ids []string, key, before, after, index string) (string, error) {
	remaining := slices.DeleteFunc(slices.Clone(ids), func(item string) bool { return item == key })
	if index != "" {
		n, e := strconv.Atoi(index)
		if e != nil || n < 1 {
			return "", fmt.Errorf("expected a positive --index")
		}
		if n > len(remaining) {
			return "", nil
		}
		return remaining[n-1], nil
	}
	anchor := first(before, after)
	if anchor == "" {
		return "", nil
	}
	i := slices.Index(remaining, anchor)
	if i < 0 {
		return "", fmt.Errorf("expected a different target in the destination")
	}
	if after != "" {
		i++
	}
	if i == len(remaining) {
		return "", nil
	}
	return remaining[i], nil
}

// Resolve the ordered destination before asking either server to move anything.
// Both protocols use an optional before-ID. An omitted ID means append.
func reorderCLI(c *websocket.Conn, kind, query, sid string, o map[string]string) error {
	count := 0
	for _, k := range []string{"--before", "--after", "--index"} {
		if v, ok := o[k]; ok {
			if v == "" {
				return fmt.Errorf("%s needs a value", k)
			}
			count++
		}
	}
	dest := o["--to"]
	if count > 1 || count == 0 && dest == "" || dest != "" && kind != "window" || o["--focus"] == "true" && dest == "" {
		return fmt.Errorf("choose --before, --after, --index, or transfer a window with --to")
	}
	target, err := cliTarget(c, query, kind, sid, "")
	if err != nil {
		return err
	}
	sid = str(target, "session_id")
	idField := kind + "_id"
	id := str(target, idField)
	if sid == "" || id == "" {
		return fmt.Errorf("missing %s ID", kind)
	}
	p := M{"session_id": sid}
	method := "session.move"
	scope := ""
	if _, err = rpc(c, "session.attach", M{"session_id": sid}); err != nil {
		return err
	}
	var rows []M
	if kind == "session" {
		data, e := rpc(c, "session.list", M{})
		if e != nil {
			return e
		}
		rows = asMaps(data, "sessions")
	} else {
		method = "session.move_window"
		p["window_id"] = id
		scope = sid
		if dest != "" {
			to, e := cliTarget(c, dest, "session", "", "")
			if e != nil {
				return e
			}
			scope = str(to, "session_id")
			if scope == sid {
				return fmt.Errorf("expected a different destination session")
			}
			method = "session.transfer_window"
			if _, e = rpc(c, "session.attach", M{"session_id": scope}); e != nil {
				return e
			}
			p["to_session_id"], p["focus"] = scope, o["--focus"] == "true"
		}
		data, e := rpc(c, "session.view", M{"session_id": scope})
		if e != nil {
			return e
		}
		rows = asMaps(data, "windows")
	}
	var ids []string
	for _, row := range rows {
		ids = append(ids, str(row, idField))
	}
	var before, after string
	if anchor := first(o["--before"], o["--after"]); anchor != "" {
		t, e := cliTarget(c, anchor, kind, scope, "")
		if e != nil {
			return e
		}
		if o["--before"] != "" {
			before = str(t, idField)
		} else {
			after = str(t, idField)
		}
		if before == "" && after == "" {
			return fmt.Errorf("invalid %s target", kind)
		}
	}
	next, e := moveBefore(ids, id, before, after, o["--index"])
	if e != nil {
		return e
	}
	if next != "" {
		p["before_"+idField] = next
	}
	_, e = rpc(c, method, p)
	return e
}

// Resolve every target up front so a typo in the list can't close an earlier
// resource as a side effect. Use IDs in all subsequent requests.
func closeResources(c *websocket.Conn, kind string, selectors []string, sid, wid string) error {
	if len(selectors) == 0 {
		return fmt.Errorf("specify at least one %s", kind)
	}
	field := kind + "_id"
	method := map[string]string{"session": "session.destroy", "window": "session.close_window", "block": "block.close"}[kind]
	seen := map[string]bool{}
	var calls []M
	for _, query := range selectors {
		if query == "" {
			return fmt.Errorf("empty %s selector", kind)
		}
		t, e := cliTarget(c, query, kind, sid, wid)
		if e != nil {
			return e
		}
		id := str(t, field)
		if id == "" || str(t, "session_id") == "" {
			return fmt.Errorf("missing %s target", kind)
		}
		if !seen[id] {
			seen[id] = true
			call := M{"session_id": t["session_id"]}
			call[field] = id
			calls = append(calls, call)
		}
	}
	attached := map[string]bool{}
	for _, call := range calls {
		session := str(call, "session_id")
		if !attached[session] {
			if _, e := rpc(c, "session.attach", M{"session_id": session}); e != nil {
				return e
			}
			attached[session] = true
		}
	}
	for _, call := range calls {
		if _, e := rpc(c, method, call); e != nil {
			return e
		}
	}
	return nil
}
