package main

import (
	"slices"
	"strings"
	"testing"
)

func TestLogicalKeyIdentity(t *testing.T) {
	for _, tc := range []struct {
		physical string
		plain    float64
		want     string
	}{
		{"key_y", 120, "x"},
		{"digit_3", 0, "3"},
		{"slash", 0, "/"},
		{"space", 32, "space"},
		{"escape", 0, "esc"},
		{"key_e", 233, "é"},
		{"key_c", 3, "c"},
		{"arrow_down", 0, "down"},
		{"page_down", 0, "pagedown"},
	} {
		if got := logicalKey(M{"key": tc.physical, "unshifted_codepoint": tc.plain}); got != tc.want {
			t.Errorf("%q (%v): got %q, want %q", tc.physical, tc.plain, got, tc.want)
		}
	}
	if canonicalKey("super+shift+escape") != "shift+cmd+esc" {
		t.Error("escape alias")
	}
}

func TestShortcutSyntax(t *testing.T) {
	for source, want := range map[string][]string{
		"control+Shift+cmd+[keyY]": {"ctrl+shift+cmd+[KeyY]"},
		"WIN + opt + p":            {"alt+cmd+p"},
		"Control+X > Shift+5":      {"ctrl+x", "shift+5"},
		"opt+shift+page_down":      {"alt+shift+pagedown"},
		"Ctrl++":                   {"ctrl++"},
		"Ctrl+>>g":                 {"ctrl+>", "g"},
		">>+>plus":                 {">", "+", "+"},
		"a>>":                      {"a", ">"},
		"[NumpadPageUp]":           {"[NumpadPageUp]"},
		"Escape":                   {"esc"},
		"arrow_left":               {"left"},
		"f01":                      {"f1"},
		"A+Ctrl+Control":           {"ctrl+a"},
		"ctrl+/":                   {"ctrl+/"},
	} {
		got, err := parseSequence(source)
		if err != nil || !slices.Equal(got, want) {
			t.Errorf("%q: got %q, %v, want %q", source, got, err, want)
		}
	}
	for _, src := range []string{"ctrl+", "ctrl+alt", "ctrl+foo", "a>>b", "[KeyFoo]", "f26", "[Esc]", "x>", "cmd+x+y", "ctrl++a"} {
		if keys, err := parseSequence(src); err == nil {
			t.Errorf("%q invalid shortcut accepted as %q", src, keys)
		}
	}
}

func TestCallbackPayloadAndUnboundKey(t *testing.T) {
	ev, err := keyEvent(M{"key": "key_y", "action": "repeat", "mods": "shift+ctrl+caps_lock", "unshifted_codepoint": 120.0}, M{"session_id": "s", "block_id": "b"}, nil)
	if err != nil || ev["prefix"] != nil || str(ev, "physical_keybinding") != "ctrl+shift+[KeyY]" || str(ev, "keybinding") != "ctrl+shift+x" || str(obj(ev, "payload"), "action") != "repeat" {
		t.Fatal(ev, err)
	}
	ev, err = keyEvent(M{"key": "key_z"}, M{}, []any{"Ctrl+[KeyA]", "super+escape"})
	if err != nil || len(list(ev, "prefix")) != 2 || list(ev, "prefix")[1] != "cmd+esc" {
		t.Fatal(ev, err)
	}
	if _, err = keyEvent(M{"key": "key_z"}, M{}, []any{"ctrl+f>z"}); err == nil {
		t.Fatal("accepted multiple strokes in a prefix element")
	}
}

func TestClientScriptEnvironment(t *testing.T) {
	f := setup(t)
	key := f.create()
	source := `
	  assert(saurus==rex and rex.exec==nil and rex.ui==nil and rex.plugin==nil)
	  assert(io==nil and os==nil and debug==nil and package==nil and require==nil)
	  assert(loadfile==nil and loadstring==nil and dofile==nil and print==nil)
	  assert(_source==nil and _rpc==nil and _exec==nil)
	  rex.bind("b",function(ctx)
	    assert(ctx.block_id and not rex.block_id and not rex.args)
	    return true
	  end)
	`
	f.call("client.set_script", M{"scripts": []M{{"name": "good.lua", "source": source}}})
	_, err := f.d.setScript(f.p, M{"scripts": []any{
		M{"name": "partial.lua", "source": `rex.bind("c",function() return true end)`},
		M{"name": "broken.lua", "source": `error("failed")`},
	}})
	re, ok := err.(*requestError)
	if !ok || re.code != "bad_request" || !strings.Contains(re.message, "broken.lua:1: failed") {
		t.Fatalf("unexpected script error: %v", err)
	}
	got := f.call("client.key", M{"block_id": key, "key": M{"key": "key_b", "action": "press"}})
	if !flag(got, "handled", false) {
		t.Fatal("failed replacement lost the original binding", got)
	}
	f.call("client.set_script", M{})
}

func TestLiveBindingChanges(t *testing.T) {
	f := setup(t)
	key := f.create()
	source := `
	  local seen = ""
	  local function temporary(_,ev)
	    assert(ev.action=="repeat")
	    seen=seen.."new"
	    return true
	  end
	  rex.bind("b",function() seen=seen.."old " return true end)
	  rex.bind("b",function()
	    assert(rex.unbind("b")==2)
	    rex.bind("b",temporary)
	    return false
	  end)
	  rex.action{name="verify",title="Verify",run=function()
	    assert(not pcall(rex.bind,"b","client.tab.new"))
	    assert(not pcall(rex.modes))
	    assert(rex.unbind("b",temporary)==1)
	    return seen
	  end}
	`
	f.call("client.set_script", M{"scripts": []M{{"source": source}}})
	for _, action := range []string{"press", "repeat"} {
		got := f.call("client.key", M{"block_id": key, "key": M{"key": "key_b", "action": action, "text": "b"}})
		if !flag(got, "handled", false) {
			t.Fatal(got)
		}
	}
	if got := f.call("client.action", M{"action": "verify"}); got["result"] != "old new" {
		t.Fatal(got)
	}
	got := f.call("client.key", M{"block_id": key, "key": M{"key": "key_b", "action": "press", "text": "b"}})
	if flag(got, "handled", false) {
		t.Fatal("removed handler consumed the key", got)
	}
}

func TestSyntheticKeyEvents(t *testing.T) {
	for _, tc := range []struct {
		key, name, mods, text, consumed string
		base                            rune
	}{
		{"shift+[Digit1]", "digit_1", "shift", "!", "shift", '1'},
		{"opt+shift+a", "key_a", "shift+alt", "", "", 'a'},
		{"[KeyQ]+ctrl", "key_q", "ctrl", "", "", 'q'},
		{"cmd+alt+shift+ctrl+[Slash]", "slash", "shift+ctrl+alt+super", "", "", '/'},
		{"[Space]", "space", "", " ", "", ' '},
		{"[NumpadPageUp]", "numpad_page_up", "", "", "", 0},
		{"numpad_4", "numpad_4", "", "", "", 0},
		{"shift+plus", "unidentified", "shift", "+", "shift", '+'},
		{"ctrl++", "unidentified", "ctrl", "", "", '+'},
		{">", "unidentified", "", ">", "", '>'},
		{"[", "bracket_left", "", "[", "", '['},
		{"esc", "escape", "", "", "", 0},
		{"arrow_up", "arrow_up", "", "", "", 0},
	} {
		k, err := parseInputKey(tc.key)
		if err != nil {
			t.Fatalf("%s: %v", tc.key, err)
		}
		for _, action := range []string{"press", "repeat", "release"} {
			got := k.event(action)
			text, consumed := tc.text, tc.consumed
			if action == "release" {
				text, consumed = "", ""
			}
			if str(got, "key") != tc.name || str(got, "mods") != tc.mods || str(got, "action") != action ||
				str(got, "text") != text || str(got, "consumed_mods") != consumed ||
				num(got, "unshifted_codepoint", -1) != float64(tc.base) || flag(got, "composing", true) {
				t.Errorf("%s %s: %#v", tc.key, action, got)
			}
		}
	}
}

func TestSendKeyActions(t *testing.T) {
	actions := []string{"press", "repeat", "release"}
	for _, command := range [][]string{{"send-key"}, {"block", "send-key"}} {
		if !slices.Contains(suggestions(command), "--action") || !slices.Equal(suggestions(append(command, "--action")), actions) {
			t.Errorf("missing completion for %v", command)
		}
	}
	if slices.Contains(suggestions([]string{"do", "--action"}), "release") {
		t.Fatal("leaked key actions into do")
	}
	for _, action := range actions {
		batch, err := parseSendKeys([]string{"alt+[KeyY]", "q"}, map[string]string{"--action": action})
		if err != nil || len(batch.keys) != 2 || !slices.Equal(batch.actions, []string{action}) {
			t.Errorf("%s: %+v, %v", action, batch, err)
		}
	}
	batch, err := parseSendKeys([]string{"shift+1"}, nil)
	if err != nil || !slices.Equal(batch.actions, []string{"press", "release"}) {
		t.Errorf("default: %+v, %v", batch, err)
	}
	for _, tc := range []struct {
		args []string
		opts map[string]string
	}{
		{nil, nil},
		{[]string{"a", "ctrl+[Unknown]"}, nil},
		{[]string{"a"}, map[string]string{"--action": ""}},
		{[]string{"a"}, map[string]string{"--action": "PRESS"}},
		{[]string{"a"}, map[string]string{"-a": "press"}},
	} {
		if batch, err := parseSendKeys(tc.args, tc.opts); err == nil || len(batch.keys) != 0 {
			t.Fatalf("partial batch accepted for %v", tc)
		}
	}
}

func TestKeyActionDispatch(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.call("client.set_script", M{"scripts": []M{{"source": `
		local actions = {}
		rex.bind("x", function(_, e)
			assert(e.payload.action == e.action)
			table.insert(actions, e.action)
			return true
		end)
		rex.action{name="seen", title="Seen", run=function() return table.concat(actions,",") end}
	`}}})
	for _, tc := range []struct {
		action  any
		handled bool
	}{{0, true}, {1, false}, {2, true}, {"0", true}, {"1", false}, {"2", true}, {"3", false}, {"down", false}, {"release", false}} {
		got := f.call("client.key", M{"block_id": bid, "key": M{"key": "key_x", "text": "x", "action": tc.action}})
		if got["handled"] != tc.handled {
			t.Errorf("action %#v: %v", tc.action, got)
		}
	}
	f.call("client.key", M{"block_id": bid, "key": M{"text": "x", "unshifted_codepoint": 120}})
	if got := f.call("client.action", M{"action": "seen"})["result"]; got != "press,repeat,press,repeat,press" {
		t.Fatalf("unexpected Lua callbacks %v", got)
	}
	for _, bad := range []any{false, nil, 0.5, "0.5", []any{}, M{}} {
		if _, err := f.d.call(f.p, "client.key", M{"block_id": bid, "key": M{"key": "key_x", "action": bad}}); err == nil {
			t.Errorf("accepted action %#v", bad)
		}
	}
}
