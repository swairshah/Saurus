package main

import (
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/google/jsonschema-go/jsonschema"
)

func TestPerformValidatesPublishedArguments(t *testing.T) {
	f := setup(t)
	caller := &Peer{ID: "client:source", Info: M{"kind": "app"}}
	publish := func(field M) {
		f.call("client.keymap", M{"actions": []any{M{
			"name": "demo", "args": M{
				"type": "object", "properties": M{"x": field}, "required": []string{"x"},
			},
		}}})
	}
	invoke := func(args M) *performance {
		return f.d.beginPerform(caller, M{"action": "demo", "client_id": f.p.ID, "args": args})
	}
	reject := func(args M, reason string) {
		t.Helper()
		q := invoke(args)
		if q.err == nil || q.err.code != "bad_request" || !strings.Contains(q.err.message, reason) || len(f.p.performing) != 0 {
			t.Fatalf("unexpected error %v, queued %d", q.err, len(f.p.performing))
		}
	}
	accept := func(args M) {
		t.Helper()
		q := invoke(args)
		if q.err != nil || q.id == "" {
			t.Fatalf("not delivered: %v", q.err)
		}
		f.call("client.reply", M{"call_id": q.id, "result": nil})
		if _, err := q.wait(); err != nil {
			t.Fatal(err)
		}
	}
	publish(M{"type": "string", "enum": []string{"abc", "def"}})
	reject(nil, `missing required property "x"`)
	reject(M{"x": float64(7)}, `"x" must be string, not integer`)
	reject(M{"x": "other"}, `property "x": enum`)
	accept(M{"x": "abc"})
	publish(M{"type": "integer", "minimum": 1})
	reject(M{"x": 0.5}, `"x" must be integer, not number`)
	reject(M{"x": float64(0)}, "minimum")
	accept(M{"x": float64(1)})
	publish(M{"$ref": "https://example.invalid/schema"})
	reject(M{"x": float64(1)}, "invalid client argument schema")
}

func TestPerformKeymapReplacementDuringValidation(t *testing.T) {
	f := setup(t)
	f.p.offerActions([]M{{"name": "action", "args": M{"type": "object"}}})
	original := f.p.validators["action"]
	resolve := original.resolve
	original.resolve = func() (*jsonschema.Resolved, error) {
		// A new keymap can arrive while the old schema resolves.
		f.call("client.keymap", M{"actions": []any{M{"name": "other"}}})
		return resolve()
	}
	q := f.d.beginPerform(f.p, M{"client_id": f.p.ID, "action": "action"})
	if q.err == nil || q.err.code != "client_unavailable" || len(f.p.performing) != 0 {
		t.Fatal("request reached a stale action")
	}
}

func TestKeymapValidatesServerActionBindings(t *testing.T) {
	f := setup(t)
	const config = `rex.action{name="hello",title="Hello",args={name="string",age="integer"},run=function()return "ok" end}
rex.bind("a","hello")
rex.bind("b","hello",{name="Alice",age=1.5})
rex.bind("c","hello",{name="Alice",age=1,extra=true})
rex.bind("d","hello",{name="Alice",age=1})
rex.bind("e","com.superlogical.terminal.input",{})
rex.bind("f","client.demo",{count=false})`
	if err := os.WriteFile(configPath(), []byte(config), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	if diagnostics := asMaps(f.call("client.keymap", M{}), "diagnostics"); len(diagnostics) != 0 {
		t.Fatal("keymap without a client catalog was validated", diagnostics)
	}
	result := f.call("client.keymap", M{"actions": []M{{"name": "client.demo", "args": M{
		"type": "object", "properties": M{"count": M{"type": "number"}},
	}}}})
	expected := map[string]string{
		"a": `arguments for "hello": missing required properties "age", "name"`,
		"b": `arguments for "hello": "age" must be integer, not number`,
		"c": `arguments for "hello": unknown property "extra"`,
		"e": `arguments for "com.superlogical.terminal.input": missing required property "parts"`,
	}
	for _, row := range asMaps(result, "diagnostics") {
		key := str(row, "key")
		if expected[key] != row["message"] || row["severity"] != "warning" {
			t.Error(row)
		}
		delete(expected, key)
	}
	if len(expected) != 0 || len(asMaps(result, "bindings")) != 6 {
		t.Fatal(expected, result["bindings"])
	}
	if r := f.call("client.action", M{"action": "hello"}); r["result"] != "ok" {
		t.Fatal("a warning must not disable invocation", r)
	}
}

func TestInvalidActionSchemaStillLoads(t *testing.T) {
	f := setup(t)
	const config = `rex.action{name="test",title="Test",args={type="object",properties=42},run=function() return 7 end}
rex.bind("q","test")`
	if err := os.WriteFile(configPath(), []byte(config), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := configReport(configPath())
	if err != nil {
		t.Fatal(err)
	}
	ds := report["diagnostics"].([]M)
	if len(ds) != 1 || ds[0]["action"] != "test" || ds[0]["source"] != "init.lua:1" ||
		ds[0]["severity"] != "warning" || !strings.Contains(str(ds[0], "message"), "schema is invalid") {
		t.Fatal(ds)
	}
	reload := f.call("server.config_reload", M{})
	if !reflect.DeepEqual(ds, asMaps(reload, "diagnostics")) {
		t.Fatal(reload)
	}
	m := f.call("client.keymap", M{"actions": []M{{"name": "other"}}})
	if !reflect.DeepEqual(ds, asMaps(m, "diagnostics")) {
		t.Fatal(m["diagnostics"])
	}
	if f.call("client.action", M{"action": "test"})["result"] != float64(7) {
		t.Fatal("lost action")
	}
}
