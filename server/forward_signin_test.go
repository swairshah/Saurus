package main

import (
	"context"
	"io"
	"net"
	"testing"
	"time"
)

func TestSignInForwardTarget(t *testing.T) {
	opts := map[string]string{"--url-only": "true", "--sign-in": "true", "--port": "59318"}
	for _, target := range []string{"localhost:59318", "127.0.0.1:59318", "[::1]:59318"} {
		f, err := parseForwardTarget("open", target, opts)
		bind := "127.0.0.1:59318"
		if target[0] == '[' {
			bind = "[::1]:59318"
		}
		if err != nil || !f.signIn || f.open || f.address != target || f.bind != bind {
			t.Fatal(target, f, err)
		}
	}
	for _, invalid := range []string{"8080", "site", "0.0.0.0:5555", "localhost:0", "localhost:22", "127.0.0.2:59318", "[::]:59318", "http://localhost:59318/callback", "app.example:59318"} {
		if _, err := parseForwardTarget("open", invalid, opts); err == nil {
			t.Fatal(invalid)
		}
	}
	if _, err := parseForwardTarget("share", "localhost:59318", opts); err == nil {
		t.Fatal("allowed a reverse sign-in tunnel")
	}
	opts["--bind"] = "*"
	if _, err := parseForwardTarget("open", "localhost:59318", opts); err == nil {
		t.Fatal("allowed a public listener")
	}
	delete(opts, "--bind")
	opts["--port"] = "0"
	if _, err := parseForwardTarget("open", "localhost:59318", opts); err == nil {
		t.Fatal("allowed a dynamic callback port")
	}
}

func TestSignInWaitsForReply(t *testing.T) {
	client, local := net.Pipe()
	defer client.Close()
	defer local.Close()
	activity := make(chan struct{}, 1)
	wrapped := &signInConn{Conn: local, traffic: activity}
	transfer := func(from io.Writer, to io.Reader) {
		t.Helper()
		done := make(chan error, 1)
		go func() {
			_, err := from.Write([]byte{1})
			done <- err
		}()
		var b [1]byte
		if _, err := io.ReadFull(to, b[:]); err != nil || b[0] != 1 {
			t.Fatal(b, err)
		}
		if err := <-done; err != nil {
			t.Fatal(err)
		}
	}
	transfer(wrapped, client)
	transfer(client, wrapped)
	if len(activity) != 0 {
		t.Fatal("ended with one-way traffic")
	}
	transfer(wrapped, client)
	if len(activity) != 1 {
		t.Fatal("did not notice the response")
	}
	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	go watchSignIn(ctx, stop, activity, time.Minute, time.Millisecond)
	select {
	case <-ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("callback did not expire")
	}
}

func TestSignInAbandoned(t *testing.T) {
	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	go watchSignIn(ctx, stop, nil, time.Millisecond, time.Minute)
	select {
	case <-ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("abandoned listener remained open")
	}
}
