package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestTerminalPreviewTransfer(t *testing.T) {
	d := &Server{}
	b := &Block{Cwd: t.TempDir()}
	p := &Peer{}
	name := "Heidi's letter [2].md"
	if err := os.WriteFile(filepath.Join(b.Cwd, name), []byte("example"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, method := range []string{"upload_begin", "download_begin"} {
		args := M{"name": name, "path": name, "size": 7.0}
		for _, bad := range []string{"", "no-id", "download:123", "upload:zzz", id("wrong")} {
			args["ref"] = bad
			if _, err := d.prepare(p, b, method, args); err == nil {
				t.Fatalf("%s accepted invalid ref %q", method, bad)
			}
		}
		args["ref"] = id(method[:len(method)-len("_begin")])
		start := time.Now()
		reply, err := d.prepare(p, b, method, args)
		if err != nil {
			t.Fatal(err)
		}
		if str(reply, "ticket") == "" || reply["expires_in_ms"] != int64(60000) || reply["subprotocol"] != nil {
			t.Fatal(reply)
		}
		if method == "download_begin" {
			if reply["size"] != int64(7) || str(reply, "name") != name || reply["modified_at"] == nil || reply["version"] != nil {
				t.Fatal(reply)
			}
		} else if len(reply) != 2 {
			t.Fatal(reply)
		}
		for key, entry := range d.tickets {
			if entry.expires.Before(start.Add(time.Minute)) {
				t.Fatal("ticket expired too soon")
			}
			delete(d.tickets, key)
		}
	}
}

func TestPreviewBody(t *testing.T) {
	for _, data := range [][]byte{nil, bytes.Repeat([]byte{0, 0xff, 12}, 100000)} {
		for _, length := range []int{0, len(data), len(data) + 1} {
			var out bytes.Buffer
			err := copyPreview(&out, bytes.NewReader(data), int64(length))
			if length != len(data) {
				if err == nil {
					t.Fatalf("expected failure for %d bytes of %d", len(data), length)
				}
			} else if err != nil || !bytes.Equal(out.Bytes(), data) {
				t.Fatalf("incorrect content: %v", err)
			}
		}
	}
}

func TestArchiveUploadTicket(t *testing.T) {
	d := &Server{}
	b := &Block{Cwd: t.TempDir(), Creator: files}
	for _, name := range []string{"", "incoming"} {
		args := M{"roots": 1.0, "entries": 1.0, "size": 7.0, "ref": id("upload")}
		if name != "" {
			args["path"] = name
		}
		result, err := d.prepare(&Peer{}, b, "upload_begin", args)
		if err != nil {
			t.Fatal(err)
		}
		if len(result) != 3 || result["path"] != filepath.Join(b.Cwd, name) || result["expires_in_ms"] != int64(60000) || str(result, "ticket") == "" {
			t.Fatalf("incorrect archive ticket for %q", name)
		}
	}
}
