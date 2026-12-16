package main

import (
	"fmt"
	"os"
	"reflect"
	"strings"
	"testing"
)

func TestLuaHostValidationAndReload(t *testing.T) {
	f := setup(t)
	const source = `local addresses={"ssh://office.invalid","unix:///tmp/example.sock"}
rex.host{label="Office",endpoints=addresses,id="host:6F5E4057C2F04ECAB92DE857FD440001",icon=""}
addresses[1]="ssh://changed.invalid"
rex.host{label="Wrong",endpoint="x",endpoints={"y"}}
rex.host{label="Wrong",endpoint="x",icon=function() end}
rex.host{label="Wrong",endpoint="x",id="other"}
rex.host{label="Wrong",endpoints={[2]="x"}}
rex.host{label="Wrong",endpoints={"x",false}}
rex.host{label="Wrong",endpoint="x",typo=1}
rex.host{label="Duplicate",endpoint="x",id="host:6f5e4057-c2f0-4eca-b92d-e857fd440001"}
rex.host{label="office",endpoint="ssh://other.invalid"}
rex.host{label="Invalid",endpoints={"x","ftp://example.invalid"}}
rex.host{label="Later",endpoint="ssh://second.invalid"}
rex.action{name="after",title="Still available",run=function()return 7 end}`
	if err := os.WriteFile(configPath(), []byte(source), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(configPath())
	if err != nil || report["settings_incomplete"] != false {
		t.Fatal(err, report)
	}
	ds := report["diagnostics"].([]M)
	if len(ds) != 6 {
		t.Fatal(ds)
	}
	for i, d := range ds {
		if d["source"] != fmt.Sprintf("init.lua:%d", i+4) || d["severity"] != "warning" {
			t.Fatal(i, d)
		}
	}
	for i := 0; i < 2; i++ {
		if reload := f.call("server.config_reload", M{}); !reflect.DeepEqual(ds, asMaps(reload, "diagnostics")) {
			t.Fatal(reload)
		}
		list := f.call("hosts.list", M{})
		office := namedHost(list, "Office")
		if len(asMaps(list, "hosts")) != 2 || namedHost(list, "Later") == nil ||
			office["id"] != "host:6f5e4057-c2f0-4eca-b92d-e857fd440001" || office["icon"] != nil ||
			!reflect.DeepEqual(hostAddresses(office), []string{"ssh://office.invalid", "unix:///tmp/example.sock"}) {
			t.Fatal(list)
		}
		issues := asMaps(list, "diagnostics")
		if len(issues) != 9 || !reflect.DeepEqual(issues[:6], ds) ||
			!strings.Contains(str(issues[6], "message"), "endpoints[1]") ||
			!strings.Contains(str(issues[7], "message"), "already set at init.lua:2") ||
			!strings.Contains(str(issues[8], "message"), "ssh://office.invalid declared at init.lua:2") {
			t.Fatal(issues)
		}
		if result := f.call("client.action", M{"action": "after"}); result["result"] != float64(7) {
			t.Fatal(result)
		}
	}
	if err := os.WriteFile(configPath(), []byte(`rex.host{label="Office",endpoint="ssh://example.invalid"}`), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	if list := f.call("hosts.list", M{}); list["diagnostics"] != nil || len(asMaps(list, "hosts")) != 1 {
		t.Fatal(list)
	}
}

func TestDeclaredHostOverlay(t *testing.T) {
	f := setup(t)
	source := `rex.host{label="Studio",endpoint="ssh://first", icon="desktopcomputer"}
rex.host{label="Work",endpoints={"unix:///tmp/test.sock","ssh://second"}}
rex.host{label="work",endpoint="ssh://duplicate"}
rex.host{label="Missing"}
`
	if err := os.WriteFile(configPath(), []byte(source), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	before := f.call("hosts.list", M{})
	row := namedHost(before, "studio")
	if len(asMaps(before, "hosts")) != 2 || len(asMaps(before, "diagnostics")) != 2 || str(row, "source") != "init.lua:1" {
		t.Fatal(before)
	}
	key := str(row, "id")
	row["label"] = "Lab"
	row["custom"] = M{"keep": "value"}
	change := f.call("hosts.put", M{"host": row})
	if str(obj(change, "host"), "source") != "" || str(change, "hash") == str(before, "hash") {
		t.Fatal(change)
	}
	again := f.call("hosts.put", M{"host": row})
	if str(change, "hash") != str(again, "hash") {
		t.Fatal("repeat changed hash")
	}
	reload := func() {
		f.d.Lock()
		f.d.book = hostBook{}
		f.d.loadHosts()
		f.d.Unlock()
		f.call("server.config_reload", M{})
	}
	reload()
	saved := f.call("hosts.list", M{})
	if namedHost(saved, "Studio") != nil || str(obj(namedHost(saved, "lab"), "custom"), "keep") != "value" || str(saved, "hash") != str(change, "hash") {
		t.Fatal(saved)
	}
	if !flag(f.call("hosts.remove", M{"id": key}), "removed", false) {
		t.Fatal("not removed")
	}
	reload()
	gone := f.call("hosts.list", M{})
	if len(asMaps(gone, "hosts")) != 1 || namedHost(gone, "Studio") != nil || flag(f.call("hosts.remove", M{"id": key}), "removed", true) {
		t.Fatal(gone)
	}
	f.call("hosts.put", M{"host": row})
	reload()
	if namedHost(f.call("hosts.list", M{}), "Lab") == nil {
		t.Fatal("put did not restore hidden host")
	}
	if data, e := os.ReadFile(configPath()); e != nil || string(data) != source {
		t.Fatal("modified Lua")
	}
}

func TestHostStorageFailure(t *testing.T) {
	f := setup(t)
	r := M{"label": "One", "endpoints": []any{"ssh://test"}}
	first := f.call("hosts.put", M{"host": r})
	r["label"] = "oNE"
	if _, e := f.d.call(f.p, "hosts.put", M{"host": r}); e == nil || e.(*requestError).status != 409 {
		t.Fatal("duplicate allowed")
	}
	r["label"] = "Large"
	r["extra"] = strings.Repeat("a", maxHostFile)
	if _, e := f.d.call(f.p, "hosts.put", M{"host": r}); e == nil || e.(*requestError).status != 413 {
		t.Fatal("oversize allowed")
	}
	if str(f.call("hosts.list", M{}), "hash") != str(first, "hash") {
		t.Fatal("failed edits changed hash")
	}
	if e := os.WriteFile(hostFile(), []byte("{"), 0600); e != nil {
		t.Fatal(e)
	}
	f.d.Lock()
	f.d.loadHosts()
	f.d.Unlock()
	for _, method := range []string{"hosts.list", "hosts.remove", "hosts.put"} {
		if _, e := f.d.call(f.p, method, M{}); e == nil || e.(*requestError).status != 409 {
			t.Fatal("no conflict", method, e)
		}
	}
	if data, e := os.ReadFile(hostFile()); e != nil || string(data) != "{" {
		t.Fatal("overwrote broken state")
	}
}

func TestRexEndpointSelection(t *testing.T) {
	for input, want := range map[string]string{
		"studio.home.ts.net":         "https://studio.home.ts.net",
		"studio.home.ts.net:8443/":   "https://studio.home.ts.net:8443",
		"ssh://studio.home.ts.net":   "ssh://studio.home.ts.net",
		"user@studio.home.ts.net":    "user@studio.home.ts.net",
		"studio.home.ts.net.example": "studio.home.ts.net.example",
		"build":                      "build",
	} {
		if got := normalizeHostEndpoint(input); got != want {
			t.Errorf("normalized %q to %q, want %q", input, got, want)
		}
	}
	record, err := validatedHost(M{"label": "Desktop", "endpoints": []any{"studio.home.ts.net", "ssh://fallback"}})
	if err != nil || hostAddresses(record)[0] != "https://studio.home.ts.net" {
		t.Fatalf("invalid record %v, error %v", record, err)
	}
	dir := t.TempDir()
	if path := socketURLPath("unix://" + dir + "/Application%20Support/rex.sock"); path != dir+"/Application Support/rex.sock" {
		t.Fatal(path)
	}
	literal := dir + "/literal%20name"
	if err := os.WriteFile(literal, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if socketURLPath("unix://"+literal) != literal {
		t.Fatal("decoded existing path")
	}
}

func TestAbsoluteSocketHost(t *testing.T) {
	path := t.TempDir() + "/Test Bench/%20.sock"
	for _, address := range []string{path, "unix://" + path} {
		h, err := validatedHost(M{"label": "Bench", "endpoints": []any{address}})
		if err != nil || hostAddresses(h)[0] != address {
			t.Fatalf("address changed in host record: %v %v", h, err)
		}
		if got, err := chooseHost(h); err != nil || got != address {
			t.Fatalf("host target %q: %v", got, err)
		}
		if home, err := specifiedHome(address, ""); err != nil || home.Endpoint != address || home.Label != "%20.sock" {
			t.Fatalf("home %v: %v", home, err)
		}
	}
	if socketURLPath(path) != path {
		t.Fatal("bare path was URL decoded")
	}
	for _, bad := range []string{"relative/path", "unix://relative", "/tmp/a\nb", "/tmp/a\x00b", "unix:///tmp/a\tb"} {
		if _, err := hostTarget(bad); err == nil {
			t.Errorf("allowed %q", bad)
		}
	}
}
