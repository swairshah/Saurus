package main

import (
	"fmt"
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

func TestConfigReportAfterFailedLoad(t *testing.T) {
	file := filepath.Join(t.TempDir(), "my config.lua")
	const code = `rex.action{name="demo",title="Demo",run=function() end}
rex.bind("ctrl+d","demo")
rex.set("resume.defaults",false)
error("failed: too\n many rows")`
	if err := os.WriteFile(file, []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(file)
	if err == nil || report["settings_incomplete"] != true || report["bindings"] != 1 ||
		len(report["settings"].([]M)) != 1 || len(report["actions"].([]M)) != 0 {
		t.Fatal(report, err)
	}
	want := []M{{"severity": "error", "source": "my config.lua:4", "message": "failed: too many rows"}}
	if !reflect.DeepEqual(report["diagnostics"], want) {
		t.Fatal(report["diagnostics"])
	}
}

func TestConfigSourcesIdentifyLinkedLuaModules(t *testing.T) {
	dir := t.TempDir()
	entry := filepath.Join(dir, "init.lua")
	const name = "rexd/plugins/owner/example.lua"
	module := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(module), 0700); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(t.TempDir(), "config.lua")
	const body = `rex.action{name="bad-name",title="Bad",run=function() end}
rex.action{name="nested",title="Nested",run=function() end}
rex.set("resume.defaults",false)`
	if err := os.WriteFile(target, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, module); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(entry, []byte(`require("rexd.plugins.owner.example")`), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(entry)
	if err == nil {
		t.Fatal("expected an invalid action name")
	}
	for section, line := range map[string]string{"diagnostics": ":1", "actions": ":2", "settings": ":3"} {
		rows := report[section].([]M)
		if len(rows) != 1 || rows[0]["source"] != name+line {
			t.Errorf("%s: %v", section, rows)
		}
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

func TestInvalidActionReplacementKeepsOriginalHandlerAndSchema(t *testing.T) {
	f := setup(t)
	const code = `local schema={type="object",properties={x={type="string"}}}
rex.action{name="good",title="Good",category="",description="",keywords="",repeats=false,args=schema,run=function()return 42 end}
schema.properties.x.type="number"
rex.action{name="good",title="Bad",repeats=1,run=function()return 0 end}
rex.action{name="good",title="Bad",args={type="object",x=function()end},run=function()return 0 end}
rex.set(2,"hi")
rex.set("","")
rex.action{name="later",title="Still here",something=true,run=function()end}`
	if err := os.WriteFile(configPath(), []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(configPath())
	ds := report["diagnostics"].([]M)
	if err == nil || len(ds) != 5 || report["settings_incomplete"] != false {
		t.Fatal(err, ds)
	}
	for i, severity := range []string{"error", "error", "error", "warning", "warning"} {
		if ds[i]["severity"] != severity || ds[i]["source"] != fmt.Sprintf("init.lua:%d", i+4) {
			t.Error(i, ds[i])
		}
	}
	rows := report["actions"].([]M)
	if len(rows) != 2 || rows[1]["name"] != "later" ||
		string(encoded(rows[0])) != `{"args":{"properties":{"x":{"type":"string"}},"type":"object"},"category":"Actions","kind":"lua","name":"good","source":"init.lua:2","title":"Good"}` {
		t.Fatal(rows)
	}
	f.call("server.config_reload", M{})
	if result := f.call("client.action", M{"action": "good"}); result["result"] != float64(42) {
		t.Fatal(result)
	}
}

func TestShortcutDeclarationsRecoverAtNextLine(t *testing.T) {
	f := setup(t)
	const code = `rex.mode("root")
rex.mode("bad name")
rex.mode("ignored",{exclusive="wrong"})
rex.bind(12,"ignorable")
rex.bind("cmd+k",false)
rex.bind("x","skip","wrong")
rex.bind("bad mode/z","skip")
rex.bind("cmd+p>badkey","skip")
rex.unbind({mode="root"})
rex.unbind({mode="other",key="x"})
rex.unbind("cmd+j",42)
rex.bindings{key="other/x"}
rex.bindings{action=4}
rex.bindings{unknown=true}
rex.action{name="after",title="Still usable",run=function() return 42 end}
rex.bind("cmd+p>j","after")`
	if err := os.WriteFile(configPath(), []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(configPath())
	if err == nil || report["settings_incomplete"] != false || report["bindings"] != 1 || report["modes"] != 0 {
		t.Fatal(err, report)
	}
	ds := report["diagnostics"].([]M)
	if len(ds) != 14 || ds[7]["message"] != `key sequence "cmd+p>badkey": key 2: unknown key "badkey"` {
		t.Fatal(ds)
	}
	for i, d := range ds {
		if d["severity"] != "error" || d["source"] != fmt.Sprintf("init.lua:%d", i+1) {
			t.Error(i, d)
		}
	}
	reload := f.call("server.config_reload", M{})
	if !reflect.DeepEqual(ds, asMaps(reload, "diagnostics")) {
		t.Fatal("check and reload disagree", reload)
	}
	bindings := asMaps(f.call("client.keymap", M{}), "bindings")
	if len(bindings) != 1 || bindings[0]["action"] != "after" || string(encoded(bindings[0]["keys"])) != `["cmd+p","j"]` {
		t.Fatal(bindings)
	}
	if result := f.call("client.action", M{"action": "after"}); result["result"] != float64(42) {
		t.Fatal(result)
	}
}

func TestBindingHandlesSnapshotNestedArguments(t *testing.T) {
	f := setup(t)
	const code = `local args={which={item=1,paths={"original"}}}
rex.bind("cmd+j","test",args)
args.which.item=2
rex.bind("cmd+j","test",args)
args.which.paths[1]="changed"
local a=rex.bindings{key="command+j"}
local b=rex.bindings()
assert(#a==2 and a[1]~=b[1] and a[1].args.which~=b[1].args.which)
assert(a[1].args.which.item==1 and a[2].args.which.item==2)
assert(a[2].args.which.paths[1]=="original" and a[2].source:match("^/.*/init.lua:4$"))
a[1].action="edited"
a[1].key="cmd+s"
a[1].args.which.paths[1]="wrong"
assert(b[1].args.which.paths[1]=="original" and #rex.bindings{action="test"}==2)
assert(rex.unbind(a[1])==1 and rex.unbind(b[1])==0)
rex.bind("temp/a","test")
rex.mode("fixed",{exclusive=true})
local modes=rex.modes()
modes[2].exclusive=false
assert(rex.modes()[2].exclusive)
assert(rex.unbind("temp/a")==1 and #rex.modes()==1)
rex.bind("ctrl+/","test")`
	if err := os.WriteFile(configPath(), []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(configPath())
	ds := report["diagnostics"].([]M)
	if err == nil || len(ds) != 1 || ds[0]["message"] != "rex.unbind: this binding from rex.bindings was already removed" ||
		report["bindings"] != 2 || report["removals"] != 1 || report["modes"] != 2 || report["settings_incomplete"] != false {
		t.Fatal(err, report)
	}
	f.call("server.config_reload", M{})
	result := f.call("client.keymap", M{})
	rows := asMaps(result, "bindings")
	if len(rows) != 2 || string(encoded(rows[1]["args"])) != `{"which":{"item":2,"paths":["original"]}}` {
		t.Fatal(result)
	}
}
