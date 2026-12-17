package main

// call is one request with the targets it names already resolved.
// Server.request fills it in stages: a handler in a later table can rely
// on the fields its table lists, and must not read the ones after them.
type call struct {
	d      *Server
	peer   *Peer
	method string
	p      M
	// ok is the response under construction. done adds the revision.
	ok M

	// Set once the session, window and block have been resolved.
	sid, wid, key string
	s             *Session
	w             *Window
	detached      *Block
	cwd           string
	// ev is the payload of the event done publishes.
	ev             M
	previousActive string
	undo           *undoHold
	keep           bool

	// b is the block named by key. Set for blockMethods and windowMethods.
	b *Block
	// l is the layer holding b. Set for windowMethods only.
	l *Layer
}

type handler func(*call) (any, error)

// The four tables are tried in this order. Server.request resolves a
// little more of the target before each one, so a method belongs in the
// first table whose fields are enough for it.
var (
	// serverMethods need no session: c.d, c.peer, c.method, c.p and c.ok.
	serverMethods map[string]handler
	// sessionMethods also have the resolved session and window.
	sessionMethods map[string]handler
	// blockMethods also have c.b.
	blockMethods map[string]handler
	// windowMethods also have c.l, and c.w is never nil.
	windowMethods map[string]handler
)

// The tables are filled in init because handlers call back into
// Server.request, which reads the tables.
func init() {
	serverMethods = map[string]handler{
		"saurus.close_empty_session":     (*call).saurusCloseEmptySession,
		"saurus.plugins":                 (*call).saurusPlugins,
		"saurus.origins":                 (*call).saurusOrigins,
		"server.pairing.open":            (*call).serverPairingOpen,
		"server.pairing.close":           (*call).serverPairingOpen,
		"server.pairing.confirm":         (*call).serverPairingOpen,
		"server.pairing.reject":          (*call).serverPairingOpen,
		"server.pairing.remove":          (*call).serverPairingOpen,
		"help.all":                       (*call).helpAll,
		"saurus.control":                 (*call).saurusControl,
		"saurus.subscribe":               (*call).saurusSubscribe,
		"saurus.watch":                   (*call).saurusWatch,
		"saurus.selection":               (*call).saurusSelection,
		"saurus.state":                   (*call).saurusState,
		"server.apple.privacy_status":    (*call).serverApplePrivacyStatus,
		"server.apple.grant_file_access": (*call).serverAppleGrantFileAccess,
		"server.version":                 (*call).serverVersion,
		"server.whoami":                  (*call).serverWhoami,
		"server.status":                  (*call).serverStatus,
		"saurus.status":                  (*call).serverStatus,
		"server.stop":                    (*call).serverStop,
		"session.bootstrap":              (*call).sessionBootstrap,
		"session.list":                   (*call).sessionList,
		"session.attach_all":             (*call).sessionList,
		"target.complete":                (*call).targetComplete,
		"target.resolve":                 (*call).targetComplete,
		"hosts.list":                     (*call).hostsList,
		"hosts.put":                      (*call).hostsList,
		"hosts.remove":                   (*call).hostsList,
		"client.keymap":                  (*call).clientKeymap,
		"saurus.keymap":                  (*call).saurusKeymap,
		"client.actions":                 (*call).clientActions,
		"client.list":                    (*call).clientList,
		"session.list_clients":           (*call).clientList,
		"client.inspect":                 (*call).clientInspect,
		"client.set_label":               (*call).clientSetLabel,
		"client.reply":                   (*call).clientReply,
		"client.undo_close":              (*call).clientUndoClose,
		"focus_history.reverse":          (*call).focusHistoryReverse,
		"block_creator.list":             (*call).blockCreatorList,
		"session.create":                 (*call).sessionCreate,
	}
	sessionMethods = map[string]handler{
		"session.attach":       (*call).sessionAttach,
		"session.detach":       (*call).sessionDetach,
		"session.help":         (*call).sessionHelp,
		"session.view":         (*call).sessionView,
		"session.new_block":    (*call).sessionNewBlock,
		"session.own_block":    (*call).sessionOwnBlock,
		"session.disown_block": (*call).sessionOwnBlock,
		"session.list_blocks":  (*call).sessionListBlocks,
		"session.new_window":   (*call).sessionNewWindow,
		"session.move":         (*call).sessionMove,
		"session.set_label":    (*call).sessionSetLabel,
		"session.destroy":      (*call).sessionDestroy,
	}
	blockMethods = map[string]handler{
		"session.describe_block":  (*call).sessionDescribeBlock,
		"session.set_block_label": (*call).sessionSetBlockLabel,
	}
	windowMethods = map[string]handler{
		"saurus.move_to_tab":            (*call).saurusMoveToTab,
		"session.detach_block":          (*call).sessionDetachBlock,
		"session.set_window_label":      (*call).sessionSetWindowLabel,
		"session.close_window":          (*call).sessionCloseWindow,
		"block.close":                   (*call).blockClose,
		"session.focus_next_window":     (*call).sessionFocusNextWindow,
		"session.focus_previous_window": (*call).sessionFocusNextWindow,
		"session.focus_window":          (*call).sessionFocusWindow,
		"session.focus_block":           (*call).sessionFocusWindow,
		"session.focus_next_pane":       (*call).sessionFocusNextPane,
		"session.focus_previous_pane":   (*call).sessionFocusNextPane,
		"session.focus_direction":       (*call).sessionFocusNextPane,
		"session.move_window":           (*call).sessionMoveWindow,
		"session.transfer_window":       (*call).sessionMoveWindow,
		"session.new_split":             (*call).sessionNewSplit,
		"session.new_layer":             (*call).sessionNewSplit,
		"session.zoom_block":            (*call).sessionZoomBlock,
		"session.resize_pane":           (*call).sessionResizePane,
		"session.swap_blocks":           (*call).sessionSwapBlocks,
		"session.move_block":            (*call).sessionSwapBlocks,
		"session.float_block":           (*call).sessionFloatBlock,
		"session.resize_layer":          (*call).sessionResizeLayer,
		"session.set_layer_state":       (*call).sessionResizeLayer,
		"session.raise_layer":           (*call).sessionResizeLayer,
		"session.lower_layer":           (*call).sessionResizeLayer,
		"session.close_layer":           (*call).sessionResizeLayer,
	}
}

// done finishes a request that changed the layout: it tidies empty
// containers, publishes the named event with c.ev, and returns c.ok with
// the session revision.
func (c *call) done(name string) (any, error) {
	d, ok, s := c.d, c.ok, c.s
	d.tidy()
	if name == "block_created" || name == "window_created" {
		ids, placed := ok["block_ids"].([]string)
		if !placed {
			ids = []string{str(ok, "block_id")}
		}
		d.createdBlocks(s, c.peer, ids, !placed)
		if !placed {
			ok["revision"] = s.Revision
			return ok, nil
		}
	}
	if name != "session_view_changed" && name != "block_created" && name != "active_window_changed" {
		d.publish(name, c.ev, true)
	}
	d.layoutChanged(s, c.previousActive)
	ok["revision"] = s.Revision
	return ok, nil
}
