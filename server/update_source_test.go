package main

import (
	"bufio"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestUpdateSource(t *testing.T) {
	dir := t.TempDir()
	for name, value := range map[string]string{"appcast.xml": "feed", "Saurus.zip": "zip", "Saurus-52.zip": "preview", "unrelated.txt": "no"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("unrelated.txt", filepath.Join(dir, "Saurus-link.zip")); err != nil {
		t.Fatal(err)
	}
	in, hold := io.Pipe()
	scan, output := io.Pipe()
	done := make(chan error, 1)
	go func() { done <- updateSource(dir, in, output); output.Close() }()
	defer hold.Close()
	addr, err := bufio.NewReader(scan).ReadString('\n')
	if err != nil || !strings.HasPrefix(addr, "http://127.0.0.1:") {
		t.Fatal(err, addr)
	}
	base := strings.TrimSuffix(addr, "appcast.xml\n")
	client := &http.Client{Timeout: 3 * time.Second}
	for name, want := range map[string]string{"appcast.xml": "feed", "Saurus.zip": "zip", "Saurus-52.zip": "preview", "unrelated.txt": "", "Saurus-link.zip": "", "../appcast.xml": "", "/Saurus.zip": "", "": ""} {
		resp, e := client.Get(base + name)
		if e != nil {
			t.Fatal(e)
		}
		data, e := io.ReadAll(resp.Body)
		resp.Body.Close()
		if e != nil || (want == "" && resp.StatusCode != 404) || (want != "" && (string(data) != want || resp.StatusCode != 200)) {
			t.Error(name, resp.StatusCode, e)
		}
	}
	hold.Close()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("update source did not stop on parent exit")
	}
}
