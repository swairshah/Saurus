package main

import (
	"encoding/json"
	"os"
	"testing"
	"time"
)

func TestPromptChoices(t *testing.T) {
	for _, o := range []M{
		{"items": []any{"dupe", "dupe"}}, {"items": []any{M{"id": "a", "selected": true}}},
		{"items": []any{}, "allow_other": true, "multiple": true},
		{"items": make([]any, 2001)}, {"items": []any{"a"}, "timeout": -1.0},
	} {
		o["title"] = "test"
		if _, e := parseQuestion("pick", o); e == nil {
			t.Fatal("accepted invalid picker")
		}
	}
	q, err := parseQuestion("pick", M{"title": "pick", "multiple": true, "items": []any{"a", "b"}, "timeout": 4000.0})
	if err != nil || q.timeout != time.Hour {
		t.Fatal(err, q)
	}
	for _, invalid := range []M{{"ids": []any{"z"}}, {"ids": []any{"a", "a"}}, {"text": "a"}, {"ids": []any{}, "cancelled": true}} {
		if _, e := q.decode(invalid); e == nil {
			t.Fatal(invalid)
		}
	}
	for _, ids := range [][]any{{}, {"b", "a"}} {
		res, e := q.decode(M{"ids": ids})
		if e != nil {
			t.Fatal(e)
		}
		if len(ids) > 0 && string(encoded(res.value)) != `["a","b"]` {
			t.Fatal(res)
		}
	}
}

func TestConcurrentPromptContexts(t *testing.T) {
	f := setup(t)
	if err := os.WriteFile(configPath(), []byte(`
 local counter=0
 rex.action{name="other",title="Increment",run=function() counter=counter+1;return counter end}
 rex.action{name="owner",title="Owner",run=function(ctx) return ctx.client_id end}
 rex.action{name="ask",title="Ask",run=function(ctx,args)
   rex.client.queue("first",{name=args.name})
   local x=rex.ui.input{title=args.name}
   assert(rex.client_id==nil and rex.args==nil)
   assert(rex.invoke("owner")==ctx.client_id and args.name==ctx.client_id)
   rex.client.queue("last",{name=x})
   return {name=args.name,answer=x,seq=counter}
 end}
 `), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	add := func(name string) *Peer {
		p := &Peer{ID: name, out: make(chan []byte, 32), done: make(chan struct{}), Info: M{"kind": "app"}, revision: 41}
		f.d.Lock()
		f.d.peers[p.ID] = p
		f.d.Unlock()
		return p
	}
	type result struct {
		data any
		err  error
	}
	start := func(p *Peer) (chan result, string) {
		out := make(chan result, 1)
		go func() {
			v, e := f.d.call(p, "client.action", M{"action": "ask", "args": M{"name": p.ID}})
			out <- result{v, e}
		}()
		select {
		case buf := <-p.out:
			var msg M
			if err := json.Unmarshal(buf, &msg); err != nil {
				t.Fatal(err)
			}
			body := obj(obj(msg, "payload"), "payload")
			if str(obj(body, "prompt"), "title") != p.ID {
				t.Fatal(msg)
			}
			return out, str(body, "call_id")
		case <-time.After(2 * time.Second):
			t.Fatal("no prompt")
		}
		return nil, ""
	}
	a := add("first-window")
	first, id := start(a)
	b := add("second-window")
	second, id2 := start(b)
	if id != id2 {
		t.Fatal("expected same ID on independent clients")
	}
	f.call("client.action", M{"action": "other"})
	for _, r := range []struct {
		peer *Peer
		res  chan result
	}{{a, first}, {b, second}} {
		name := r.peer.ID
		if _, e := f.d.call(r.peer, "client.reply", M{"call_id": id, "result": M{"text": name + "!"}}); e != nil {
			t.Fatal(e)
		}
		select {
		case v := <-r.res:
			if v.err != nil {
				t.Fatal(v.err)
			}
			data := v.data.(M)
			got := obj(data, "result")
			queue := list(data, "client_actions")
			if str(got, "name") != name || str(got, "answer") != name+"!" || num(got, "seq", 0) != 1 || len(queue) != 2 ||
				str(obj(queue[0].(M), "args"), "name") != name || str(obj(queue[1].(M), "args"), "name") != name+"!" {
				t.Fatal(data)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("action did not resume")
		}
	}
}
