package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestHelpEndpoints(t *testing.T) {
	f := setup(t)
	for _, noFiles := range []bool{false, true} {
		f.d.opts.noFS = noFiles
		mux := f.d.mux()
		for path, kind := range map[string]string{"/api/help": "application/json", "/llms.txt": "text/markdown", "/llms.html": "text/html"} {
			rec := httptest.NewRecorder()
			mux.ServeHTTP(rec, httptest.NewRequest("GET", path, nil))
			out := rec.Body.String()
			if rec.Code != 200 || !strings.HasPrefix(rec.Header().Get("Content-Type"), kind) || !strings.Contains(out, terminal+".format") || strings.Contains(out, files+".download_begin") == noFiles {
				t.Fatalf("wrong %s response, noFS=%t", path, noFiles)
			}
			if path == "/api/help" {
				var response M
				if err := json.Unmarshal(rec.Body.Bytes(), &response); err != nil {
					t.Fatal(err)
				}
				if str(obj(response, "http"), "data_path") != "/api/data" {
					t.Fatal("missing data path")
				}
				entry := findRow(response, "methods", "name", "session.new_split")
				if len(list(obj(entry, "input_schema"), "required")) != 4 {
					t.Fatal("missing split arguments")
				}
				input := func(method string) M {
					return obj(obj(findRow(response, "methods", "name", method), "input_schema"), "properties")
				}
				key := obj(input("client.key"), "key")
				codes := list(obj(obj(key, "properties"), "key"), "enum")
				if len(codes) != 176 || len(list(key, "required")) != 7 {
					t.Fatal("incomplete keyboard event schema")
				}
				if len(list(obj(input("session.new_layer"), "bounds"), "anyOf")) != 2 {
					t.Fatal("missing array or rectangle bounds")
				}
				if len(list(obj(input("session.new_split"), "direction"), "enum")) != 2 {
					t.Fatal("missing split directions")
				}
			}
			rec = httptest.NewRecorder()
			mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, path, nil))
			if rec.Code != http.StatusMethodNotAllowed {
				t.Fatal("accepted POST on", path)
			}
		}
	}
}

func TestHistoryIsolation(t *testing.T) {
	f := setup(t)
	first := f.create()
	second := str(f.call("session.new_split", M{"anchor_id": first, "focus": true, "layout": leaf("/bin/cat")}), "block_id")
	for _, id := range []string{first, second, second} {
		f.call("session.focus_block", M{"block_id": id})
	}
	foreign := fixture{t, f.d, &Peer{ID: "remote", remote: &transportPeer{principal: "ts:other"}}}
	if flag(foreign.call("focus_history.reverse", M{}), "reversed", true) {
		t.Fatal("different principal inherited local focus")
	}
	local := fixture{t, f.d, &Peer{ID: "other-local"}}
	found := local.call("focus_history.reverse", M{})
	if str(found, "block_id") != first || num(found, "cursor", 0) != 2 {
		t.Fatal(found)
	}
	if flag(f.call("focus_history.reverse", M{"cursor": found["cursor"]}), "reversed", true) {
		t.Fatal("revisited stale entry")
	}
	if str(f.call("focus_history.reverse", M{}), "block_id") != second {
		t.Fatal("lost most recent pane")
	}
}
