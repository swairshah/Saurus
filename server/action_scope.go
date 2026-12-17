package main

import (
	"fmt"
	"strings"
)

// An all-session subscription also permits control calls for each session.
// Data streams still require an individual attachment (see data.connect).
func (p *Peer) requireSession(sid string) error {
	if p.revision != 0 && !p.gui && p.scope == "" && !p.attached[sid] {
		return &requestError{"conflict", "stream is not attached to session " + sid, 409}
	}
	return nil
}

func blockOperation(method string) bool {
	switch method {
	case "block.method", "block.event", "block.close", "session.describe_block":
		return true
	}
	// Built-in and plug-in creators have dotted names.
	return strings.Count(method, ".") >= 2 && !strings.HasPrefix(method, "server.") && !strings.HasPrefix(method, "saurus.")
}

// A block_id in a nested argument (such as a layout) never targets the
// outer call. Only look at the arguments declared on the method itself.
type controlTarget struct{ session, block bool }

var controlMethods = func() map[string]controlTarget {
	methods := make(map[string]controlTarget)
	for line := range strings.SplitSeq(interfaceSpec, "\n") {
		if strings.HasPrefix(line, "session.") || strings.HasPrefix(line, "client.") {
			name, _, _ := strings.Cut(line, " ")
			methods[name] = controlTarget{
				session: strings.HasPrefix(name, "session.") && strings.Contains(line, " +session_id"),
				block:   strings.Contains(line, " +block_id:"),
			}
		}
	}
	return methods
}()

// Lua calls and attached control streams take canonical IDs. Missing targets
// must never select the server's active session or its focused terminal.
func validateControlTarget(method string, p M) error {
	target := controlMethods[method]
	session := target.session
	if !session && !blockOperation(method) {
		return nil
	}
	if !session && p["session_id"] == nil {
		return &requestError{"session_not_found", "session session:00000000-0000-0000-0000-000000000000 not found", 404}
	}
	sid, err := requestSessionID(method, p)
	if err != nil {
		return err
	}
	p["session_id"] = sid
	if p["block_id"] == nil {
		switch {
		case target.block:
			return badRequest(`validating input: validating root: required: missing properties: ["block_id"]`)
		case method == "session.set_block_label":
			return badRequest("input: validating: block_id is required")
		case !session && method != "block.close":
			return badRequest("block_id is required")
		}
		return nil
	}
	bid, err := canonicalTargetID(method, "block", str(p, "block_id"))
	if err != nil {
		return err
	}
	p["block_id"] = bid
	return nil
}

// Resolve the target once, while holding the server lock. User code is free to
// move focus without changing where an unconsumed key goes.
func (d *Server) actionScope(peer *Peer, p M, required bool) (*Block, error) {
	sid, bid := str(p, "session_id"), str(p, "block_id")
	if sid == "" {
		if peer.revision == 0 || peer.gui {
			if b := d.blocks[bid]; b != nil {
				sid = b.Session
			}
		}
		if sid == "" {
			if required || bid != "" {
				return nil, badRequest("session_id is required")
			}
			return nil, nil
		}
	}
	s := d.session(sid)
	if s == nil || s.ID != sid {
		return nil, &requestError{"session_not_found", "no such session", 404}
	}
	if err := peer.requireSession(sid); err != nil {
		return nil, err
	}
	p["session_id"] = sid
	if bid == "" {
		if w := s.window(s.Active); w != nil {
			bid = w.Focus
		}
		if bid == "" {
			return nil, nil
		}
		p["block_id"] = bid
	}
	b := d.blocks[bid]
	if b == nil || b.Session != sid {
		return nil, &requestError{"not_found", "block does not belong to this session", 404}
	}
	return b, nil
}

func (d *Server) validateAction(peer *Peer, r *Runtime, p M) (any, bool, error) {
	name := str(p, "action")
	if name == "" {
		return nil, true, badRequest("client action request: action is required")
	}
	if _, ok := p["args"].(M); p["args"] != nil && !ok {
		return nil, true, badRequest("args must be an object")
	}
	named := obj(r.meta, "actions")[name] != nil || strings.HasPrefix(name, "__key_")
	if !named {
		for _, action := range blockActions {
			if str(action, "name") != name {
				continue
			}
			if str(p, "server") != "" {
				return nil, true, badRequest("send block actions to the owning server")
			}
			if action["args"] == nil && p["args"] != nil {
				return nil, true, badRequest("block actions take no arguments")
			}
			b, e := d.actionScope(peer, p, true)
			if e != nil {
				return nil, true, e
			}
			if b == nil || !strings.HasPrefix(name, b.Creator+".") {
				return nil, true, &requestError{"conflict", "action requires a matching focused block", 409}
			}
			args := fields(p, "args session_id block_id")
			args["method"] = strings.TrimPrefix(name, b.Creator+".")
			args["creator_name"] = b.Creator
			v, err := d.request(peer, "block.method", args)
			if err != nil {
				return nil, true, err
			}
			return M{"result": v, "client_actions": []M{}}, true, nil
		}
		msg := fmt.Sprintf("the configuration file defines no action %q", name)
		if i := strings.LastIndexByte(name, '.'); i >= 0 {
			creator, method := name[:i], name[i+1:]
			msg = fmt.Sprintf("the server cannot perform %q because no block type is named %q (client actions are performed by the client)", name, creator)
			for _, item := range d.creators() {
				if str(item, "name") == creator {
					msg = fmt.Sprintf("block type %q has no action or method named %q", creator, method)
					break
				}
			}
		}
		return nil, true, &requestError{"not_found", msg, 404}
	}
	if str(p, "server") == "" {
		if _, err := d.actionScope(peer, p, false); err != nil {
			return nil, true, err
		}
	}
	return nil, false, nil
}
