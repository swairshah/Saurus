package main

import (
	"strings"
	"testing"
	"time"
)

func TestSendText(t *testing.T) {
	for _, tc := range []struct {
		args        []string
		stdin, want string
		submit      bool
	}{
		{[]string{"-"}, "ignored", "-", false},
		{nil, "one\r\n", "one\r\n", false},
		{nil, "one\r\n", "one", true},
		{nil, "one\r", "one\r", true},
		{nil, "one\n\n", "one\n", true},
		{nil, "\n", "", true},
	} {
		opts := map[string]string{}
		if tc.submit {
			opts["--submit"] = "true"
		}
		got, err := sendText(tc.args, opts, strings.NewReader(tc.stdin))
		if err != nil || got != tc.want {
			t.Fatalf("send %+v: got %q, %v", tc, got, err)
		}
	}
	for _, args := range [][]string{nil, {""}, {"one", "two"}} {
		if _, err := sendText(args, map[string]string{"--submit": "true"}, strings.NewReader("")); err == nil {
			t.Errorf("unexpected submission for %q", args)
		}
	}
}

func TestSubmitFallback(t *testing.T) {
	for _, tc := range []struct {
		name, inputError, pasteError string
	}{
		{"atomic", "", ""},
		{"older terminal", "method_not_found", ""},
		{"no retry for missing pane", "not_found", ""},
		{"no retry for timeout", "timeout", ""},
		{"no enter after rejected paste", "method_not_found", "denied"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			control, peer := testSocketPair(t, "rex.control.v1")
			client := publicConnection(control, "")
			done := make(chan error, 1)
			go func() {
				_, err := client.submit("session", "target", "one\ntwo")
				done <- err
			}()

			expect := func(method, code string) M {
				t.Helper()
				var msg M
				if err := peer.ReadJSON(&msg); err != nil {
					t.Fatal(err)
				}
				p := obj(msg, "payload")
				if str(msg, "method") != method || str(p, "session_id") != "session" || str(p, "block_id") != "target" {
					t.Fatal("unexpected request or target", msg)
				}
				reply := M{"type": "response", "id": msg["id"], "payload": M{}}
				if code != "" {
					reply["error"] = M{"code": code}
				}
				if err := peer.WriteJSON(reply); err != nil {
					t.Fatal(err)
				}
				return p
			}
			input := expect("block.method", tc.inputError)
			parts := asMaps(obj(input, "args"), "parts")
			if str(input, "method") != "input" || len(parts) != 2 ||
				str(parts[0], "paste") != "one\ntwo" || str(parts[1], "key") != "enter" {
				t.Fatal(input)
			}
			wantError := tc.inputError
			if tc.inputError == "method_not_found" {
				wantError = tc.pasteError
				paste := obj(expect("block.event", tc.pasteError), "event")
				if str(paste, "type") != "paste" || str(obj(paste, "payload"), "text") != "one\ntwo" {
					t.Fatal(paste)
				}
				if tc.pasteError == "" {
					for _, action := range []string{"press", "release"} {
						event := obj(expect("block.event", ""), "event")
						key := obj(event, "payload")
						if str(event, "type") != "key" || str(key, "key") != "enter" || str(key, "action") != action {
							t.Fatal(event)
						}
					}
				}
			}
			select {
			case err := <-done:
				failure, ok := err.(*requestError)
				if wantError == "" && err != nil || wantError != "" && (!ok || failure.code != wantError) {
					t.Fatalf("want error code %q, got %v", wantError, err)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("unexpected additional request or missing reply")
			}
		})
	}
}
