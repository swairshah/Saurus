package main

import (
	"fmt"
	"html/template"
	"io"
	"maps"
	"net/http"
	"slices"
	"strings"
)

// All published information comes from the same service-specific catalog
// used by help.all. Never include session state, config contents or credentials.
var helpPaths = M{"control_path": "/api/control", "data_path": "/api/data", "help_path": "/api/help",
	"llms_txt_path": "/llms.txt", "llms_html_path": "/llms.html"}

func (d *Server) serveHelp(w http.ResponseWriter, r *http.Request) {
	catalog := maps.Clone(d.help())
	catalog["http"] = helpPaths
	w.Header().Set("X-Content-Type-Options", "nosniff")
	switch r.URL.Path {
	case "/api/help":
		w.Header().Set("Content-Type", "application/json")
		w.Write(encoded(catalog))
	case "/llms.txt":
		w.Header().Set("Content-Type", "text/markdown; charset=utf-8")
		writeGuide(w, catalog)
	case "/llms.html":
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'")
		var guide strings.Builder
		writeGuide(&guide, catalog)
		guidePage.Execute(w, guide.String())
	}
}

var guidePage = template.Must(template.New("guide").Parse(`<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Saurus API</title>
<style>:root{color-scheme:light dark}body{max-width:86ch;margin:3em auto;padding:0 1.5em;font:16px system-ui}
a{color:inherit;margin-right:1.5em}pre{font:14px/1.65 ui-monospace,monospace;white-space:pre-wrap;overflow-wrap:anywhere}</style>
</head><body><nav><a href="/api/help">JSON</a><a href="/llms.txt">Markdown</a></nav><pre>{{.}}</pre></body></html>`))

func writeGuide(w io.Writer, catalog M) {
	io.WriteString(w, `# Saurus API

Connect to /api/control over WebSocket with the rex.control.v1 subprotocol.
Send a hello and wait for a welcome before making requests.

    {"type":"hello","api_revision":41,"api_min_revision":0,"client":{"kind":"cli","name":"example"}}
    {"type":"request","id":"1","method":"server.version","payload":{}}
    {"type":"request","id":"2","method":"session.list","payload":{}}

Match responses by id. Read payload on success or error on failure.
Events may arrive between responses. Call session.attach with a session_id
to receive its view and subscribe to changes. Data streams use /api/data.
Use the session_id and block_id of the desired terminal for block methods.
For example, send this request with the two IDs replaced.

    {"type":"request","id":"3","method":"block.method","payload":{"session_id":"SESSION","block_id":"BLOCK","method":"format","args":{"format":"text","trim":true}}}

## Input fields

The list below marks required fields with *. For block methods, these
are the fields inside args. GET /api/help returns the catalog as JSON.
Use a trusted connection. A server connection can run programs as its user.

`)
	rows := func(methods []M, field string) {
		for _, method := range methods {
			fmt.Fprintf(w, "### %s\n\n", str(obj(method, "invoke"), "method"))
			schema := obj(method, field)
			required, _ := schema["required"].([]string)
			fields := obj(schema, "properties")
			if len(fields) == 0 {
				fmt.Fprintln(w, "No input fields.")
			}
			for _, name := range slices.Sorted(maps.Keys(fields)) {
				t := obj(fields, name)["type"]
				kind := "any"
				switch v := t.(type) {
				case string:
					kind = v
				case []string:
					kind = strings.Join(v, " or ")
				}
				if slices.Contains(required, name) {
					name += "*"
				}
				fmt.Fprintf(w, "- %s (%s)\n", name, kind)
			}
			fmt.Fprintln(w)
		}
	}
	rows(catalog["methods"].([]M), "input_schema")
	for _, group := range catalog["block_types"].([]M) {
		fmt.Fprintf(w, "## %s\n\n", str(group, "creator"))
		rows(group["methods"].([]M), "args_schema")
	}
}
