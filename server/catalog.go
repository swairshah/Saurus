package main

import (
	"fmt"
	"sort"
	"strings"
	"time"
)

// The catalog is shared by the CLI and both discovery endpoints. These are
// parameter hints, not complete JSON Schema validation rules.
const interfaceSpec = `
block.close session_id window_id block_id undoable
block.event session_id block_id event
block.method session_id block_id method args
block_creator.list
client.action action args session_id block_id client_id origin
client.inspect client_id
client.key block_id key session_id
client.keymap
client.list session_id
client.perform client_id action args
client.reply request_id value
client.set_label label client_id
client.set_script scripts
client.undo_close
data.connect session_id block_id data_ref_id subprotocol
focus_history.reverse
help.all
hosts.list
hosts.put host
hosts.remove id label
server.config_reload
server.apple.privacy_status
server.apple.grant_file_access files
server.pairing.open name
server.pairing.close
server.pairing.confirm device_id
server.pairing.reject device_id
server.pairing.remove device_id
server.tailscale.enable hostname control_url advertise_tags auth_key allow_tailnet_members
server.tailscale.disable
server.tailscale.login
server.tailscale.logout
server.tailscale.rename hostname
server.status
server.stop if_idle
server.version
server.whoami
session.attach session_id
session.attach_all
session.bootstrap preferred_session_id attach_session_ids data_tickets
session.close_layer layer_id session_id
session.close_window session_id window_id undoable
session.create label initial_windows idempotency_key
session.describe_block session_id block_id
session.destroy session_id undoable
session.detach session_id
session.detach_block session_id block_id
session.disown_block session_id block_ids
session.float_block session_id block_id bounds
session.focus_block session_id block_id
session.focus_direction session_id direction wrap
session.focus_next_pane session_id wrap
session.focus_next_window session_id wrap
session.focus_previous_pane session_id wrap
session.focus_previous_window session_id wrap
session.focus_window session_id window_id
session.help session_id
session.list
session.list_blocks session_id
session.list_clients session_id
session.lower_layer session_id layer_id relative_layer_id
session.move session_id before_session_id
session.move_block session_id block_id anchor_block_id direction ratio side
session.move_window session_id window_id before_window_id
session.new_block session_id flavor label options idempotency_key
session.new_layer session_id window_id layout bounds focus idempotency_key
session.new_split session_id window_id anchor_id direction side ratio layout focus idempotency_key
session.new_window session_id window_label layout focus idempotency_key
session.own_block session_id block_ids mode
session.raise_layer session_id layer_id relative_layer_id
session.resize_layer session_id layer_id bounds
session.resize_pane session_id before_block_id after_block_id direction ratio split_id
session.set_block_label session_id block_id label
session.set_label session_id label
session.set_layer_state session_id layer_id state focus
session.set_window_label session_id window_id label
session.swap_blocks session_id block_id other_block_id
session.transfer_window session_id window_id to_session_id before_window_id focus
session.view session_id
session.zoom_block session_id window_id block_id zoom
target.complete kinds prefix scope
target.resolve kinds queries scope
`
const terminalSpec = `
download_begin ref path if_none_match
upload_begin ref name size batch index count
clipboard_read id max_bytes offset
ports
set_theme foreground background cursor palette scheme
blob_read id max_bytes offset
clear
format format max_bytes trim active
input_mode
list_dir files limit path prefix
modes
process
program_resume_records
program_status
pwd
reset
resize columns rows cell_height_px cell_width_px
size
title
write data
`

func signatures(spec string, block bool) []M {
	out := []M{}
	for line := range strings.Lines(spec) {
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		name := fields[0]
		props := M{}
		for _, k := range fields[1:] {
			kind := "string"
			switch k {
			case "args", "event", "key", "options", "layout", "scope", "host":
				kind = "object"
			case "ratio":
				kind = "number"
			case "columns", "rows", "limit", "offset", "max_bytes", "cell_height_px", "cell_width_px":
				kind = "integer"
			case "allow_tailnet_members", "focus", "trim", "active", "zoom", "undoable", "wrap", "if_idle":
				kind = "boolean"
			case "files", "advertise_tags", "queries", "initial_windows", "block_ids", "scripts", "bounds", "kinds", "attach_session_ids", "data_tickets":
				kind = "array"
			}
			props[k] = M{"type": kind}
		}
		key := "input_schema"
		method := name
		if block {
			key = "args_schema"
			method = "block.method"
		}
		out = append(out, M{"name": name, key: M{"type": "object", "properties": props}, "invoke": M{"method": method}, "output_schema": M{"type": "object"}})
	}
	return out
}

var blockHelp = M{"creator": terminal, "flavors": []string{terminal + ".shell"}, "methods": signatures(terminalSpec, true)}
var blockAPI = func() M {
	methods := M{}
	for _, m := range signatures(terminalSpec, true) {
		methods[str(m, "name")] = M{"input_schema": m["args_schema"], "output_schema": m["output_schema"]}
	}
	return M{"methods": methods, "events": M{}}
}()

const fsSpec = "download_begin ref paths recursive\nupload_begin ref path roots entries size"

var fsAPI = M{"methods": M{"upload_begin": M{}, "download_begin": M{}}}
var apiHelp = M{"methods": signatures(interfaceSpec, false), "block_types": []M{blockHelp, {"creator": tunnel, "flavors": []string{tunnel + ".dial", tunnel + ".listen"}, "methods": signatures("info", true)}, {"creator": onboarding, "flavors": []string{onboarding + ".onboarding"}, "methods": signatures("state\nset_step step", true)}, {"creator": files, "flavors": []string{files + ".fs"}, "methods": signatures(fsSpec, true)}}}

func printCatalog(c M, name string, quiet, jsonOut bool) error {
	entries := map[string]M{}
	for _, v := range list(c, "methods") {
		m, _ := v.(M)
		entries[str(m, "name")] = m
	}
	for _, v := range list(c, "block_types") {
		b, _ := v.(M)
		for _, v := range list(b, "methods") {
			m, _ := v.(M)
			entries[str(b, "creator")+"."+str(m, "name")] = m
		}
	}
	names := []string{}
	for k := range entries {
		names = append(names, k)
	}
	sort.Strings(names)
	if name != "" {
		if entries[name] == nil {
			return fmt.Errorf("unknown method %q", name)
		}
		names = []string{name}
	} else if jsonOut {
		fmt.Println(string(encoded(c)))
		return nil
	}
	for _, key := range names {
		m := entries[key]
		if jsonOut {
			fmt.Println(string(encoded(m)))
			continue
		}
		if quiet {
			fmt.Println(key)
			continue
		}
		fields := []string{}
		for _, schema := range []string{"input_schema", "args_schema"} {
			for field := range obj(obj(m, schema), "properties") {
				fields = append(fields, field)
			}
		}
		sort.Strings(fields)
		fmt.Println(strings.TrimSpace(key + " " + strings.Join(fields, " ")))
	}
	return nil
}

// One private local socket represents one principal. Keep only successful
// creation responses so a lost reply can be retried by a new connection.
type receipt struct {
	key     string
	expires time.Time
	reply   []byte
}

func (d *Server) lookup(principal, method string, p M) (string, []byte, error) {
	key := str(p, "idempotency_key")
	if key == "" || !(method == "session.create" || strings.HasPrefix(method, "session.new_")) {
		return "", nil, nil
	}
	if len(key) > 128 {
		return "", nil, fmt.Errorf("idempotency_key exceeds 128 bytes")
	}
	key = principal + "\x00" + method + "\x00" + key
	now := time.Now()
	for len(d.receipts) > 0 && now.After(d.receipts[0].expires) {
		d.receipts = d.receipts[1:]
	}
	for _, r := range d.receipts {
		if r.key == key {
			return key, r.reply, nil
		}
	}
	return key, nil, nil
}
