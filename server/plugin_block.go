package main

import (
	"fmt"
	"strings"
)

func (d *Server) newPluginBlock(spec M, sid, owner string) (*Node, error) {
	flavor := str(spec, "flavor")
	host, creator := d.pluginFlavor(flavor)
	if host == nil {
		return nil, fmt.Errorf("unknown block flavor %q", flavor)
	}
	b := &Block{ID: id("block"), Creator: str(creator, "name"), Flavor: flavor, Host: d.HostID, Session: sid, Owner: owner, Label: first(str(spec, "label"), strings.TrimPrefix(flavor, str(creator, "name")+".")), Program: str(creator, "title"), Generation: 1}
	b.plugin = &pluginBlock{api: obj(creator, "api"), saved: pluginState{Options: spec["options"]}}
	if err := d.openPluginBlock(b, host.conn, false); err != nil {
		return nil, err
	}
	d.blocks[b.ID] = b
	return &Node{Block: b.ID}, nil
}

func (d *Server) openPluginBlock(b *Block, c *pluginConnection, restore bool) error {
	if !c.alive() || c.draining {
		return pluginOffline()
	}
	p := b.plugin
	if !restore || p.saved.Files == nil || p.create(c, b, true) != nil {
		if err := p.create(c, b, false); err != nil {
			return err
		}
	}
	p.conn = c
	b.State, b.Message = "", ""
	b.PluginMethods = sortedMethods(p.api)
	p.focused = false
	b.notifyPlugin("session_attached", M{"session_id": b.Session, "block_id": b.ID})
	if b.Owner != "" {
		d.pluginEvent("block_owner_changed", M{"session_id": b.Session, "block_id": b.ID, "owner": b.Owner, "reason": "create"})
		if !restore {
			b.notifyPlugin("owner_changed", M{"block_id": b.ID, "owner": b.Owner, "reason": "create"})
		}
	}
	return nil
}

func (b *Block) closePlugin() {
	if b.plugin == nil || b.plugin.conn == nil {
		return
	}
	_ = b.plugin.conn.enqueue("block.close", M{"block_id": b.ID}, nil)
	b.plugin.conn = nil
}
func (b *Block) notifyPlugin(name string, data M) {
	if b.plugin == nil || b.held {
		return
	}
	_ = b.plugin.conn.enqueue("block.event", M{"block_id": b.ID, "event": M{"type": name, "payload": data}}, nil)
}

func (d *Server) pluginEvent(name string, data M) {
	sid := str(data, "session_id")
	if len(d.plugins) == 0 || sid == "" {
		return
	}
	var payload M
	switch name {
	case "block_owner_changed":
		name = "owner_changed"
		payload = fields(data, "block_id owner previous reason")
		if str(data, "owner") == "" {
			delete(payload, "owner")
		}
		if str(data, "previous") == "" {
			delete(payload, "previous")
		}
		if str(data, "reason") == "" {
			payload["reason"] = "request"
		}
	case "client_connected", "client_disconnected":
		payload = fields(data, "client_id")
	case "block_closed":
		payload = fields(data, "block_id")
	case "session_view_changed":
		payload = M{}
	case "block_event":
		payload = fields(data, "creator_name block_id name payload")
	default:
		prefix, kind, ok := strings.Cut(name, ".")
		if !ok {
			return
		}
		payload = M{"block_id": data["block_id"], "creator_name": "com.superlogical." + prefix, "name": kind, "payload": creatorPayload(name, data)}
		name = "block_event"
	}
	for _, b := range d.blocks {
		if b.plugin == nil || b.Session != sid || b.held {
			continue
		}
		if name == "block_event" && str(data, "block_id") == b.ID {
			continue
		}
		b.notifyPlugin(name, payload)
	}
}

func (d *Server) pluginFocus(s *Session, w *Window, b *Block) {
	if b.plugin == nil {
		return
	}
	focused := s.Active == w.ID && w.Focus == b.ID && !w.layer(b.ID).Minimized
	if b.plugin.focused != focused {
		b.plugin.focused = focused
		action := "out"
		if focused {
			action = "in"
		}
		b.notifyPlugin("focus", M{"action": action})
	}
}

func (d *Server) receivePluginEvent(c *pluginConnection, event M) {
	if d.stopping {
		return
	}
	if str(event, "type") == "session_event" {
		event = obj(obj(event, "payload"), "event")
	}
	if str(event, "type") != "block_event" {
		return
	}
	p := obj(event, "payload")
	b := d.blocks[str(p, "block_id")]
	if b == nil || b.held || b.plugin == nil || b.plugin.conn != c || obj(b.plugin.api, "events")[str(p, "name")] == nil {
		return
	}
	data := fields(p, "name payload")
	data["creator_name"], data["block_id"], data["session_id"] = b.Creator, b.ID, b.Session
	d.event("block_event", data)
}

// Called under the server lock. Only enqueue while the block is still current.
// The method runs on the plugin's own queue without blocking PTY output.
func (d *Server) pluginRequest(b *Block, method string, args M) (any, error) {
	c := b.plugin.conn
	p := M{"block_id": b.ID}
	var operation string
	switch method {
	case "session.describe_block":
		return M{"block": publicBlock(b, true), "api": b.plugin.api}, nil
	case "data.connect":
		return nil, &requestError{"not_found", "block data provider not found: " + b.ID, 404}
	case "client.key", "block.event":
		ev := obj(args, "event")
		if method == "client.key" {
			ev = M{"type": "key", "payload": args["key"]}
		}
		switch str(ev, "type") {
		case "key", "focus", "mouse", "scroll", "resize", "paste", "text", "appearance", "visibility", "theme":
		default:
			return nil, badRequest("unsupported event type")
		}
		p["event"] = ev
		operation = "block.event"
	default:
		name := strings.TrimPrefix(method, b.Creator+".")
		if method == "block.method" {
			name = str(args, "method")
		}
		if obj(b.plugin.api, "methods")[name] == nil || first(str(args, "creator_name"), b.Creator) != b.Creator {
			return nil, &requestError{"method_not_found", fmt.Sprintf("method not found: %q", name), 404}
		}
		operation = "block.method"
		p["method"], p["args"] = name, obj(args, "args")
	}
	if c != nil && c.draining {
		return nil, pluginOffline()
	}
	reply := make(chan routeResult, 1)
	if err := c.enqueue(operation, p, reply); err != nil {
		return nil, err
	}
	d.Unlock()
	res, err := c.wait(reply)
	d.Lock()
	if err != nil {
		return nil, err
	}
	if method == "client.key" {
		return M{"handled": true}, nil
	}
	if !d.stopping {
		select {
		case d.changed <- struct{}{}:
		default:
		}
	}
	return res, nil
}
