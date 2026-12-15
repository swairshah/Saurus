package main

import (
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"unicode"

	"github.com/gorilla/websocket"
)

func openURL(raw string) (string, error) {
	if raw == "" || strings.IndexFunc(raw, unicode.IsControl) >= 0 || len(raw) > 8192 {
		return "", fmt.Errorf("invalid URL or file name")
	}
	if st, e := os.Stat(raw); e == nil {
		if !st.Mode().IsRegular() {
			return "", fmt.Errorf("expected a regular file")
		}
		path, e := filepath.Abs(raw)
		if e != nil {
			return "", e
		}
		return (&url.URL{Scheme: "file", Path: path}).String(), nil
	}
	uri, err := url.Parse(raw)
	if err != nil || uri.Scheme == "" || uri.User != nil {
		return "", fmt.Errorf("expected a URL or existing file")
	}
	switch strings.ToLower(uri.Scheme) {
	case "javascript", "data", "blob", "about", "x-apple.systempreferences":
		return "", fmt.Errorf("unsupported URL scheme")
	case "file":
		if uri.Host != "" || !filepath.IsAbs(uri.Path) || uri.RawQuery != "" || uri.Fragment != "" {
			return "", fmt.Errorf("expected an absolute local file URL")
		}
		st, e := os.Stat(uri.Path)
		if e != nil || !st.Mode().IsRegular() {
			return "", fmt.Errorf("expected an existing regular file")
		}
	case "https", "http":
		if uri.Hostname() == "" {
			return "", fmt.Errorf("expected a URL with a host")
		}
	}
	return uri.String(), nil
}

func openClient(c *websocket.Conn, explicit, block string) (string, error) {
	if explicit != "" {
		return clientTarget(c, explicit)
	}
	// A terminal's current owner is more specific than an application label.
	if block != "" {
		if target, e := cliTarget(c, block, "block", "", ""); e == nil {
			sid := str(target, "session_id")
			if _, e = rpc(c, "session.attach", M{"session_id": sid}); e == nil {
				if v, e := rpc(c, "block.method", M{"session_id": sid, "block_id": target["block_id"], "method": "size", "args": M{}}); e == nil && str(v, "owner") != "" {
					return str(v, "owner"), nil
				}
			}
		}
	}
	if resolved, err := cliTarget(c, "", "client", "", ""); err == nil && str(resolved, "client_id") != "" {
		return str(resolved, "client_id"), nil
	}
	return clientTarget(c, "")
}

func openItems(c *websocket.Conn, host string, paths []string, options map[string]string) error {
	if len(paths) == 0 {
		return fmt.Errorf("use saurus open URL|FILE ...")
	}
	links := make([]string, len(paths))
	for i, path := range paths {
		link, e := openURL(path)
		if e != nil {
			return e
		}
		if strings.HasPrefix(host, "https://") && strings.HasPrefix(link, "file:") {
			return fmt.Errorf("run saurus open on the machine containing the file")
		}
		links[i] = link
	}
	explicit := first(options["-C"], options["--client"])
	block := first(options["-b"], options["--block"])
	if host == "" {
		explicit = first(explicit, os.Getenv("SAURUS_CLIENT"))
		block = first(block, os.Getenv("SAURUS_BLOCK"))
	}
	client, e := openClient(c, explicit, block)
	if e != nil {
		return e
	}
	if options["-v"] != "" || options["--verbose"] != "" {
		fmt.Fprintln(os.Stderr, "Opening on", client)
	}
	for _, link := range links {
		_, e = rpc(c, "client.perform", M{"client_id": client, "action": "client.url.open", "origin": "cli", "args": M{"url": link}})
		if e != nil {
			return e
		}
	}
	return nil
}
