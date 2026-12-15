package main

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestCheckConfigWithoutLiveServer(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("SAURUS_CONFIG", filepath.Join(t.TempDir(), "unchanged.lua"))
	file := filepath.Join(dir, "test.lua")
	missing, e := configReport(file)
	if e != nil || missing["exists"] != false {
		t.Fatal(missing, e)
	}
	if e = os.WriteFile(filepath.Join(dir, "common.lua"), []byte(`rex.set("resume.defaults",false)`), 0600); e != nil {
		t.Fatal(e)
	}
	body := `require("common")
rex.action{name="check",title="Check",run=function()end}
rex.mode("dev")
rex.bind("dev/z","check")
rex.unbind("alt+q")
rex.set("unknown",42)`
	if e = os.WriteFile(file, []byte(body), 0600); e != nil {
		t.Fatal(e)
	}
	report, e := configReport(file)
	if e != nil || report["exists"] != true || report["bindings"] != 1 || report["modes"] != 1 || report["removals"] != 1 || len(report["resume_rules"].([]M)) != 0 {
		t.Fatal(report, e)
	}
	for name, source := range map[string]string{"actions": "test.lua:2", "settings": "common.lua:1", "diagnostics": "test.lua:6"} {
		rows := report[name].([]M)
		if len(rows) != 1 || rows[0]["source"] != source {
			t.Fatalf("%s: %v", name, rows)
		}
	}
	if e = os.WriteFile(file, []byte("invalid("), 0600); e != nil {
		t.Fatal(e)
	}
	bad, e := configReport(file)
	if e == nil || bad["settings_incomplete"] != true || bad["diagnostics"].([]M)[0]["severity"] != "error" {
		t.Fatal(bad, e)
	}
}

func TestMoveBeforeSkipsMovedItem(t *testing.T) {
	ids := []string{"a", "b", "c", "d"}
	for _, test := range [][5]string{{"a", "", "c", "", "d"}, {"d", "b", "", "", "b"}, {"b", "", "", "2", "c"}, {"d", "", "", "10", ""}, {"d", "", "a", "", "b"}} {
		result, e := moveBefore(ids, test[0], test[1], test[2], test[3])
		if e != nil || result != test[4] {
			t.Fatal(test, result, e)
		}
	}
	if _, e := moveBefore(ids, "c", "c", "", ""); e == nil {
		t.Fatal("accepted self anchor")
	}
	if _, e := moveBefore(ids, "c", "", "", "0"); e == nil {
		t.Fatal("accepted zero position")
	}
	if !reflect.DeepEqual(ids, []string{"a", "b", "c", "d"}) {
		t.Fatal("mutated source list")
	}
}

// Keep the rest of the profile usable when a single declaration fails.
func TestInvalidLuaDeclarations(t *testing.T) {
	file := filepath.Join(t.TempDir(), "init.lua")
	const code = `rex.action{name="test.reload",title="Test",run=function() end}
rex.action{name="bad-name",title="Bad",run=function() end}
rex.action{name="valid",title="First",run=function() end}
rex.action{name="valid",title="Second",run=function() end}
rex.set("resume.trust.app",{"reader"})
rex.set("resume.trust.app.dir","/example")
rex.action{name="no_run",title="Missing"}`
	if err := os.WriteFile(file, []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(file)
	if err == nil || report["settings_incomplete"] != false {
		t.Fatal(err, report["settings_incomplete"])
	}
	actions := report["actions"].([]M)
	if len(actions) != 1 || actions[0]["name"] != "valid" || actions[0]["source"] != "init.lua:4" || actions[0]["title"] != "Second" {
		t.Fatal(actions)
	}
	ds := report["diagnostics"].([]M)
	if len(ds) != 6 || ds[0]["message"] != `rex.action: action name "test.reload": a dotted name belongs to a client or a block type` || ds[2]["severity"] != "warning" || ds[3]["source"] != "init.lua:5" {
		t.Fatal(ds)
	}
}

func TestActionArgumentSchemas(t *testing.T) {
	file := filepath.Join(t.TempDir(), "init.lua")
	const code = `rex.action{name="valid",title="Valid",args={word="string",count="integer?",enabled="boolean?",data="any"},run=function() end}
rex.action{name="explicit",title="Full",args={type="object",properties={n={type="number",minimum=1}}},run=function() end}
rex.action{name="valid",title="Oops",args={x="number??"},run=function() end}
rex.action{name="bad",title="Bad",args={"string"},run=function() end}
rex.action{name="empty",title="Empty",args={},run=function() end}`
	if err := os.WriteFile(file, []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(file)
	diagnostics := report["diagnostics"].([]M)
	if err == nil || len(diagnostics) != 2 || diagnostics[0]["source"] != "init.lua:3" ||
		diagnostics[0]["message"] != `rex.action: field "args": unknown shorthand type "number??" for "x"` ||
		diagnostics[1]["message"] != `rex.action: field "args": shorthand names must be strings, got number` {
		t.Fatal(err, diagnostics)
	}
	actions := report["actions"].([]M)
	if len(actions) != 3 || actions[0]["title"] != "Valid" {
		t.Fatal(actions)
	}
	for i, want := range []string{
		`{"additionalProperties":false,"properties":{"count":{"type":"integer"},"data":{},"enabled":{"type":"boolean"},"word":{"type":"string"}},"required":["data","word"],"type":"object"}`,
		`{"properties":{"n":{"minimum":1,"type":"number"}},"type":"object"}`,
		`{"additionalProperties":false,"properties":{},"type":"object"}`,
	} {
		if got := string(encoded(actions[i]["args"])); got != want {
			t.Errorf("action %d: %s", i, got)
		}
	}
}
