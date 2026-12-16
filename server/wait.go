package main

import (
	"fmt"
	"github.com/gorilla/websocket"
	"strings"
	"time"
)

type exitStatus int

func (s exitStatus) Error() string { return fmt.Sprintf("exit status %d", int(s)) }

type exitRecord struct {
	key     string
	code    int
	expires time.Time
}

func (d *Server) recordExit(b *Block) {
	now := time.Now()
	for len(d.exits) > 0 && (len(d.exits) >= 512 || now.After(d.exits[0].expires)) {
		d.exits = d.exits[1:]
	}
	d.exits = append(d.exits, exitRecord{b.ID, b.ExitCode, now.Add(time.Minute)})
}
func (d *Server) waitTarget(peer *Peer, a M) (M, error) {
	key := str(a, "target")
	if key == "" {
		return nil, fmt.Errorf("missing wait target")
	}
	d.Lock()
	defer d.Unlock()
	var timeout <-chan time.Time
	if n := num(a, "seconds", 0); n > 0 {
		timer := time.NewTimer(time.Duration(clamp(n, 0, 1e9) * 1e9))
		defer timer.Stop()
		timeout = timer.C
	}
	scope := obj(a, "scope")
	kinds := []string{"session", "window", "block"}
	if str(scope, "session") != "" {
		kinds = kinds[1:]
	}
	if str(scope, "window") != "" {
		kinds = []string{"block"}
	}
	set := d.selectTargets(kinds, obj(a, "context"), scope)
	hits := set.resolve(key).hits
	if len(hits) > 1 {
		return nil, fmt.Errorf("ambiguous target %s", key)
	}
	if len(hits) == 0 {
		if flag(a, "created", false) {
			for _, v := range d.exits {
				if v.key == key && time.Now().Before(v.expires) {
					return M{"exit_code": v.code}, nil
				}
			}
		}
		return M{"missing": true}, nil
	}
	hit := hits[0]
	child := hit.Kind == "block" && d.blocks[hit.Block].Creator == terminal
	for {
		switch hit.Kind {
		case "block":
			b := d.blocks[hit.Block]
			if child && b != nil && b.Exited {
				return M{"exit_code": b.ExitCode}, nil
			}
			if d.session(hit.Block) == nil {
				if child {
					for _, v := range d.exits {
						if v.key == hit.Block {
							return M{"exit_code": v.code}, nil
						}
					}
					return M{"exit_code": 1, "reason": "closed"}, nil
				}
				return M{"block_id": hit.Block}, nil
			}
		case "session":
			if d.session(hit.Session) == nil {
				return M{"session_id": hit.Session}, nil
			}
		case "window":
			if d.session(hit.Window) == nil {
				return M{"window_id": hit.Window}, nil
			}
		default:
			return nil, fmt.Errorf("unknown resource")
		}
		if d.wake == nil {
			d.wake = make(chan struct{})
		}
		notify := d.wake
		d.Unlock()
		status := ""
		select {
		case <-notify:
		case <-timeout:
			status = "timeout"
		case <-d.stop:
			status = "server stopped"
		case <-peer.done:
			status = "client disconnected"
		}
		d.Lock()
		if status != "" {
			return nil, fmt.Errorf("%s", status)
		}
	}
}
func waitCLI(c *websocket.Conn, key string, opts map[string]string, created bool) error {
	scope := M{"session": first(opts["-s"], opts["--session"]), "window": first(opts["-w"], opts["--window"])}
	a := M{"target": key, "scope": scope, "created": created}
	if v := opts["--for"]; v != "" {
		d, e := time.ParseDuration(v)
		if e != nil || d <= 0 {
			return fmt.Errorf("expected a positive duration, for example 10s")
		}
		a["seconds"] = d.Seconds()
	}
	result, e := rpc(c, "saurus.wait", a)
	if e != nil {
		return e
	}
	if flag(result, "missing", false) {
		return exitStatus(3)
	}
	if !created && opts["--json"] != "" {
		fmt.Println(string(encoded(result)))
	}
	return childStatus(result)
}
func childStatus(result M) error {
	if n := int(num(result, "exit_code", 0)); n != 0 {
		if n < 0 {
			n = 1
		}
		return exitStatus(n % 256)
	}
	return nil
}

func cliTarget(c *websocket.Conn, q, kind, sid, wid string) (M, error) {
	p := M{"kinds": strings.Split(kind, ","), "queries": []string{q}, "scope": M{"session": sid, "window": wid}}
	if kind == "session" || sid == "" && wid == "" {
		delete(p, "scope")
	}
	v, e := rpc(c, "target.resolve", p)
	if e != nil {
		return nil, e
	}
	rows := list(v, "results")
	if len(rows) != 1 {
		return nil, fmt.Errorf("could not resolve target")
	}
	r, _ := rows[0].(M)
	if str(r, "status") != "resolved" {
		return nil, fmt.Errorf("%s: %s", q, str(r, "status"))
	}
	return obj(r, "target"), nil
}
