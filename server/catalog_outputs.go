package main

import "strings"

// Advertise detailed results for the methods covered by check_responses.py.
// Methods without a checked shape retain an open result object.
var checkedResults = map[string]string{
	"block.close":                        "+block_id +revision:unsigned",
	"client.inspect":                     "+client:client actions:?[]action",
	"client.set_label":                   "",
	"client.keymap":                      "+bindings:?[]binding +diagnostics:?[]diagnostic actions:?[]action modes:?[]keyMode +config:keyConfig",
	"target.resolve":                     "+results:?[]targetResult",
	"target.complete":                    "+completions:?[]completion",
	"focus_history.reverse":              "+reversed:boolean cursor:unsigned session_id window_id block_id",
	"session.focus_window":               "+revision:unsigned",
	"session.set_window_label":           "+revision:unsigned",
	"session.focus_next_window":          "+revision:unsigned",
	"session.focus_previous_window":      "+revision:unsigned",
	"session.focus_block":                "+revision:unsigned",
	"session.own_block":                  "+blocks:?[]ownership",
	"session.set_block_label":            "+revision:unsigned",
	"session.set_label":                  "+revision:unsigned",
	"session.disown_block":               "+blocks:?[]ownership",
	"session.close_window":               "+revision:unsigned",
	"session.new_block":                  "+block_id:?string +revision:unsigned",
	"session.detach":                     "",
	onboarding + ".state":                "+generation:unsigned step",
	onboarding + ".set_step":             "+generation:unsigned step",
	terminal + ".input":                  "+bytes_written:integer",
	terminal + ".write":                  "+bytes_written:integer",
	terminal + ".resize":                 "",
	terminal + ".clear":                  "",
	terminal + ".reset":                  "",
	"server.version":                     "+rex_version +platform commit built_at:?string +dirty:boolean api_revision:uint32 api_min_revision:uint32",
	"server.status":                      statusFields,
	"server.whoami":                      "+principal:principal account",
	"client.list":                        "+clients:?[]client",
	"hosts.list":                         "+hosts:?[]host +hash diagnostics:?[]diagnostic",
	"block_creator.list":                 "+creators:?[]creator",
	"session.list":                       "+sessions:?[]session",
	"session.attach_all":                 "+sessions:?[]session",
	"session.view":                       viewFields,
	"session.attach":                     "+client_id +view:view",
	"session.bootstrap":                  "+client_id +server_status:status +attach_all:sessionList +selected_session:?attachment attached_sessions:?[]attachment data_tickets:?[]dataTicket",
	"session.list_blocks":                "+blocks:?[]block",
	"session.list_clients":               "+clients:?[]participant",
	"session.describe_block":             "+block:block api:api",
	terminal + ".size":                   "+columns:uint32 +rows:uint32 +cell_width_px:uint32 +cell_height_px:uint32 +owner:?string +desired:[]sizeRequest",
	terminal + ".format":                 "+content id:unsigned total:integer eof:boolean",
	terminal + ".title":                  "+title owner:?processID",
	terminal + ".pwd":                    "pwd owner:?processID",
	terminal + ".process":                "+last_exit:?exit child:?process foreground:?process ancestors:?[]process home",
	terminal + ".modes":                  "+screen +modes:?[]mode",
	terminal + ".ports":                  "+status +ports:[]port +processes:[]process truncated:boolean id:unsigned",
	terminal + ".program_status":         "+records:[]programStatus",
	terminal + ".program_resume_records": "+records:[]resumeRecord",
	terminal + ".input_mode":             "+echo:boolean +canonical:boolean +signals:boolean",
	terminal + ".list_dir":               "+path +home +status +entries:?[]dirEntry +truncated:boolean",
}

const statusFields = "+pid:integer +instance_id host_id +started_at +exit_empty:boolean +session_count:integer tailscale:tailStatus pairing:pairStatus api_revision:uint32 api_min_revision:uint32 +config:configVersion listeners:?[]listener device_policy:policy"
const viewFields = "+revision:unsigned +session_id:?string label active_window_id:?string windows:?[]window"

var responseObjects = map[string]string{
	"keyMode":      "+name +exclusive:boolean blocked:?[]?[]string",
	"keyConfig":    "+path +exists:boolean +generation:unsigned +instance_id +hash",
	"target":       "+kind session_id window_id layer_id block_id client_id +label ordinal:integer where",
	"completion":   "+value +form +target:target",
	"targetResult": "+query +status target:?target reason candidates:?[]target",
	"ownership":    "+block_id:?string owner:?string",
	"principal":    "+kind +transport +display remote_addr uid:?integer gid:?integer pid:?integer sid user_id login_name node tags:?[]string path:?[]string",
	"clientInfo":   "kind platform name version label",
	"client":       "+client_id info:clientInfo +principal:principal +connected_at connection_state connection_lost_at:?string session_ids:?[]string",
	"participant":  "+client_id:?string +principal:principal info:clientInfo +connected_at connection_state connection_lost_at:?string",
	"diagnostic":   "+severity source +message action key mode",
	"api":          "events:events methods:methods",
	"method":       "description input_schema:any output_schema:any actions:?[]blockAction",
	"blockAction":  "+name +title description category keywords args:any repeats:boolean",
	"creator":      "+name +title +description host_id +flavors:?[]flavor +api:api features:?[]string",
	"flavor":       "+name +flavor +title +description options_schema:any",

	"status":        statusFields,
	"configVersion": "+generation:unsigned +hash",
	"listener":      "+endpoint addresses:?[]string +transport admission primary:boolean",
	"tailStatus":    "error +state dns_name auth_url account:account tailnet_name +allow_tailnet_members:boolean tags:?[]string https:https control_url outbound:boolean",
	"account":       "+login_name",
	"https":         "+state url",
	"pairStatus":    "+state error open_until request:pairRequest devices:?[]device",
	"pairRequest":   "+device_id name +code +requested_at",
	"device":        "+id name paired_at connected:boolean",
	"policy":        "+managed:boolean managed_by minimum_version untrusted:boolean +remote_access:permission +tailscale:permission +anonymous:permission +pairing:permission +websocket_origins:origins stores:?[]store warnings:?[]string disabled:?[]restriction restart_required:?[]restriction",
	"permission":    "+allowed:boolean cause key store reason",
	"origins":       "+any:boolean patterns:?[]string cause store reason",
	"store":         "+kind location +state scope error",
	"restriction":   "+setting +name source cause key store reason",

	"session":      "+session_id +label",
	"sessionList":  "+sessions:?[]session",
	"attachment":   "+session:session +view:view",
	"dataTicket":   "+session_id +block_id +data_ref_id subprotocol +ticket +expires_in_ms:uint32",
	"view":         viewFields,
	"window":       "+window_id:?string label focused_block_id:?string zoomed_block_id:?string tiled_zoomed_block_id:?string +layers:?[]layer",
	"layer":        "+layer_id:?string +kind +bounds:rectangle state +layout:?layoutNode +blocks:?[]visibleBlock",
	"visibleBlock": "+block_id:?string label creator_name flavor host_id owner:?string",
	"block":        "+block_id:?string +label creator_name flavor host_id +placement window_id:?string layer_id:?string owner:?string",

	"processID":     "+pid:integer +name",
	"process":       "+pid:integer +user_id:integer user +name path invoked_path argv0 script cwd",
	"exit":          "+exit_code:integer error",
	"mode":          "+name +number:uint16 ansi:boolean +set:boolean default:boolean",
	"port":          "+port:uint16 +address +protocol +first_seen_at:timestamp pid:integer",
	"programStatus": "id +state kind progress:?uint8 app effective_app title msg +updated_at:timestamp owner:?processID",
	"resumeRecord":  "+owner:processID +program cwd +reported_at:timestamp source chosen:boolean trusted:boolean rule untrusted_reason +command:[]string reported_command:[]string env:[]string program_path",
	"sizeRequest":   "+client_id:?string +columns:uint32 +rows:uint32 +updated_at:timestamp",
	"dirEntry":      "+name symlink:boolean file:boolean",
}

func resultSchema(method string) M {
	if spec, ok := checkedResults[method]; ok {
		return catalogObject(strings.Fields(spec))
	}
	return M{"type": "object"}
}
