package main

import (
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
