package main

import (
	"fmt"
	"sort"
	"strings"
	"time"
)

// Each line declares one method. + marks a required field, ? permits
// explicit JSON null. Unannotated parameters are strings. These are
// top-level input hints, not validation rules for nested objects.
const interfaceSpec = `
block.close +session_id block_id window_id keep_last:boolean undoable_for_secs:integer
block.event +session_id +block_id +event:object
block.method +session_id +block_id +method args:any
block_creator.list
client.action +action args:any origin session_id block_id servers:?array server
client.inspect +client_id
client.key +session_id +key:object block_id prefix:?array
client.keymap actions:?array server_actions defaults:?array overrides:?array
client.list session_id kinds:?array
client.perform +client_id +action args:any origin session_id block_id timeout_ms:integer
client.reply +call_id result:any error:?object
client.set_label +label
client.set_script +scripts:?array
client.undo_close
data.connect +session_id +block_id +data_ref_id subprotocol
focus_history.reverse session_id not_session_id window_id not_window_id cursor:integer
help.all
hosts.list
hosts.put +host:object
hosts.remove +id
server.apple.grant_file_access +files:?array
server.apple.privacy_status
server.config_reload
server.pairing.close
server.pairing.confirm +device_id
server.pairing.open name
server.pairing.reject +device_id
server.pairing.remove +device_id
server.status
server.stop if_idle:boolean
server.tailscale.disable
server.tailscale.enable hostname +allow_tailnet_members:boolean auth_key advertise_tags:?array control_url outbound:boolean
server.tailscale.login
server.tailscale.logout
server.tailscale.rename +hostname
server.version
server.whoami
session.attach +session_id
session.attach_all +event_scope
session.bootstrap +event_scope preferred_session_id attach_session_ids:?array data_tickets:?array
session.close_layer +session_id +layer_id:?string
session.close_window +session_id window_id:?string undoable_for_secs:integer
session.create label initial_windows:?array idempotency_key
session.describe_block +session_id +block_id:?string
session.destroy +session_id undoable_for_secs:integer
session.detach +session_id
session.detach_block +session_id +block_id:?string
session.disown_block +session_id block_ids:?array
session.float_block +session_id +block_id:?string +bounds:any
session.focus_block +session_id +block_id:?string
session.focus_direction +session_id +direction wrap:boolean
session.focus_next_pane +session_id wrap:boolean
session.focus_next_window +session_id wrap:boolean
session.focus_previous_pane +session_id wrap:boolean
session.focus_previous_window +session_id wrap:boolean
session.focus_window +session_id +window_id:?string
session.help +session_id
session.list
session.list_blocks +session_id
session.list_clients +session_id
session.lower_layer +session_id +layer_id:?string relative_layer_id:?string
session.move +session_id before_session_id:?string
session.move_block +session_id +block_id:?string +anchor_block_id:?string direction:?string side:?string ratio:number
session.move_window +session_id +window_id:?string before_window_id:?string
session.new_block +session_id +flavor options:any label idempotency_key
session.new_layer +session_id window_id:?string +bounds:any +layout:?object focus:boolean idempotency_key
session.new_split +session_id anchor_id:?string window_id:?string +direction +side ratio:number +layout:?object focus:boolean idempotency_key
session.new_window +session_id window_label layout:?object focus:?boolean idempotency_key
session.own_block +session_id block_ids:?array mode
session.raise_layer +session_id +layer_id:?string relative_layer_id:?string
session.resize_layer +session_id +layer_id:?string +bounds:any
session.resize_pane +session_id +direction +before_block_id:?string +after_block_id:?string +ratio:number
session.set_block_label +session_id block_id:?string label
session.set_label +session_id label
session.set_layer_state +session_id +layer_id:?string +state focus:boolean
session.set_window_label +session_id +window_id:?string label
session.swap_blocks +session_id +block_id:?string +other_block_id:?string
session.transfer_window +session_id +window_id +to_session_id before_window_id:?string focus:?boolean
session.view +session_id
session.zoom_block +session_id block_id:?string window_id:?string zoom:?boolean
target.complete +kinds:?array +prefix context:?object scope:?object
target.resolve +kinds:?array +queries:?array context:?object scope:?object
`
const terminalSpec = `
blob_read id:integer offset:integer max_bytes:integer
clear
clipboard_read id:integer offset:integer max_bytes:integer
download_begin +ref +path if_none_match
format format area:?object trim:boolean unwrap:boolean extra_charsets:boolean extra_cursor:boolean extra_hyperlink:boolean extra_keyboard:boolean extra_kitty_keyboard:boolean extra_modes:boolean extra_palette:boolean extra_protection:boolean extra_pwd:boolean extra_scrolling_region:boolean extra_style:boolean extra_tabstops:boolean max_bytes:integer
input +parts:?array
input_mode
list_dir path prefix limit:integer files:boolean
modes
ports
process
program_resume_records
program_status
pwd
reset
resize +columns:integer +rows:integer cell_width_px:?integer cell_height_px:?integer
set_theme foreground background cursor palette:?array scheme
size
title
upload_begin +ref +name +size:integer batch index:integer count:integer
write +data
`
const fsSpec = `
download_begin +ref +paths:?array recursive:boolean
upload_begin +ref path +roots:integer +entries:integer +size:integer
`

// The same rule drives discovery and dispatch. An authorized remote
// terminal client is still not the local server administrator.
func localMethod(method string) bool {
	switch method {
	case "server.plugin_restart", "saurus.plugins", "server.stop", "server.config_reload", "server.apple.privacy_status", "server.apple.grant_file_access", "saurus.origins", "saurus.tailnet.policy":
		return true
	}
	return strings.HasPrefix(method, "server.tailscale.") || strings.HasPrefix(method, "server.pairing.")
}

func signatures(spec, creator string) []M {
	out := []M{}
	for line := range strings.Lines(spec) {
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		props := M{}
		var required []string
		for _, field := range fields[1:] {
			label, kind, typed := strings.Cut(field, ":")
			key, needed := strings.CutPrefix(label, "+")
			if needed {
				required = append(required, key)
			}
			if !typed {
				kind = "string"
			}
			prop := M{}
			if t, nullable := strings.CutPrefix(kind, "?"); nullable {
				prop["type"] = []string{"null", t}
			} else if kind != "any" {
				prop["type"] = kind
			}
			props[key] = prop
		}
		input := M{"type": "object", "properties": props}
		if len(required) > 0 {
			input["required"] = required
		}
		key, method := "input_schema", fields[0]
		if creator != "" {
			key, method = "args_schema", creator+"."+method
		}
		item := M{"name": fields[0], key: input, "invoke": M{"method": method}, "output_schema": M{"type": "object"}}
		if localMethod(method) {
			item["local"] = true
		}
		out = append(out, item)
	}
	return out
}

func creatorAPI(spec, creator string) M {
	methods := M{}
	for _, m := range signatures(spec, creator) {
		methods[str(m, "name")] = M{"input_schema": m["args_schema"], "output_schema": m["output_schema"]}
	}
	return M{"methods": methods, "events": M{}}
}

var blockAPI = creatorAPI(terminalSpec, terminal)
var fsAPI = creatorAPI(fsSpec, files)
var apiHelp = M{"methods": signatures(interfaceSpec, ""), "block_types": []M{
	{"creator": audio, "flavors": []string{audio + ".microphone", audio + ".speaker"}, "methods": signatures("status", audio)},
	{"creator": files, "flavors": []string{files + ".fs"}, "methods": signatures(fsSpec, files)},
	{"creator": onboarding, "flavors": []string{onboarding + ".onboarding"}, "methods": signatures("set_step +step\nstate", onboarding)},
	{"creator": terminal, "flavors": []string{terminal + ".shell"}, "methods": signatures(terminalSpec, terminal)},
	{"creator": tunnel, "flavors": []string{tunnel + ".dial", tunnel + ".listen"}, "methods": signatures("info", tunnel)},
}}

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
