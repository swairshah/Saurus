package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"
	"unicode"
	"unicode/utf8"
)

const clientHelp = `saurus client ls [-s SESSION] [--all] [--short=false] [-q | --json]
saurus client inspect [CLIENT] [--json]

List app and agent connections, optionally limited to a session. The alias
list also works. Use --all to include command line clients, --short=false
for full IDs in the table, or -q/--quiet for one full ID per line. JSON
always includes every matching client.

Inspect by label, full ID or unique ID suffix to see sessions and available
actions. Without a selector, use -C, SAURUS_CLIENT or the single app client.`

func validateClientCommand(args, cmd []string, opts map[string]string) error {
	quiet := opts["-q"] == "true" || opts["--quiet"] == "true"
	switch args[0] {
	case "list", "ls":
		if len(args) != 1 || len(cmd) != 0 {
			return fmt.Errorf("client ls takes no positional arguments")
		}
		if quiet && opts["--json"] == "true" {
			return fmt.Errorf("choose either --quiet or --json")
		}
	case "inspect":
		if len(args) > 2 || len(cmd) > 0 || quiet || opts["--all"] != "" || opts["--short"] != "" || opts["-s"] != "" || opts["--session"] != "" {
			return fmt.Errorf("use client inspect [CLIENT] [--json]")
		}
	default:
		return fmt.Errorf("unknown client command %q", args[0])
	}
	return nil
}

func (r *publicClient) clientCommand(args []string, opts map[string]string, self string) error {
	method := "client.list"
	params := M{}
	if args[0] == "inspect" {
		query := first(opts["-C"], opts["--client"], os.Getenv("SAURUS_CLIENT"))
		if len(args) == 2 {
			query = args[1]
		}
		match, err := r.target(query, "client", "", "")
		if err != nil {
			return err
		}
		method = "client.inspect"
		params["client_id"] = match["client_id"]
	} else if session := first(opts["-s"], opts["--session"]); session != "" {
		match, err := r.target(session, "session", "", "")
		if err != nil {
			return err
		}
		params["session_id"] = match["session_id"]
	}
	reply, err := r.call(method, params)
	if err != nil {
		return err
	}
	if opts["--json"] == "true" {
		encoder := json.NewEncoder(os.Stdout)
		encoder.SetIndent("", "  ")
		return encoder.Encode(reply)
	}
	if method == "client.inspect" {
		printClient(reply)
		return nil
	}
	quiet := opts["-q"] == "true" || opts["--quiet"] == "true"
	w := tabwriter.NewWriter(os.Stdout, 0, 2, 2, ' ', 0)
	if !quiet {
		fmt.Fprintln(w, "LABEL\tCLIENT\tKIND\tPRINCIPAL\tAGE\tID")
	}
	now := time.Now()
	for _, row := range asMaps(reply, "clients") {
		info, id := obj(row, "info"), str(row, "client_id")
		if str(info, "kind") == "cli" && opts["--all"] != "true" {
			continue
		}
		if quiet {
			fmt.Fprintln(w, id)
			continue
		}
		fmt.Fprintf(w, "%s\t%s\t%s\t%s\t%s\t%s\n", clientText(str(info, "label")), clientDescription(info),
			first(clientText(str(info, "kind")), "-"), clientPrincipal(row, self == id),
			clientAge(row, now), displayID(id, opts["--short"] != "false"))
	}
	return w.Flush()
}

// Keep human-readable output on one line even for a self-reported client
// name containing control characters. The JSON view retains the wire value.
func clientText(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return ' '
		}
		return r
	}, s)
}

func clientDescription(info M) string {
	return strings.TrimSpace(clientText(str(info, "name") + " " + str(info, "version")))
}

func clientPrincipal(row M, self bool) string {
	p := obj(row, "principal")
	description := clientText(str(p, "display") + " over " + str(p, "transport"))
	if self {
		description += " (you)"
	}
	if str(row, "connection_state") == "lost" {
		description += " (connection lost)"
	}
	return description
}

func clientAge(row M, now time.Time) string {
	joined, err := time.Parse(time.RFC3339Nano, str(row, "connected_at"))
	if err != nil {
		return "-"
	}
	age := max(now.Sub(joined), 0)
	unit, suffix := time.Second, "s"
	switch {
	case age >= 24*time.Hour:
		unit, suffix = 24*time.Hour, "d"
	case age >= time.Hour:
		unit, suffix = time.Hour, "h"
	case age >= time.Minute:
		unit, suffix = time.Minute, "m"
	}
	return strconv.Itoa(int(age/unit)) + suffix + " ago"
}

func printClient(reply M) {
	row := obj(reply, "client")
	info := obj(row, "info")
	var sessions []string
	for _, sid := range list(row, "session_ids") {
		if s, ok := sid.(string); ok {
			sessions = append(sessions, "…"+displayID(s, true))
		}
	}
	line := func(key, value string) {
		fmt.Printf("%-12s%s\n", key+":", first(clientText(value), "-"))
	}
	line("label", str(info, "label"))
	line("client", clientDescription(info))
	line("kind", str(info, "kind"))
	line("platform", str(info, "platform"))
	line("principal", clientPrincipal(row, false))
	line("connected", clientAge(row, time.Now()))
	line("state", str(row, "connection_state"))
	line("sessions", strings.Join(sessions, ", "))
	line("id", str(row, "client_id"))
	if actions := asMaps(reply, "actions"); len(actions) > 0 {
		fmt.Println()
		printActions(actions)
	}
}

func (e *targetError) message() string {
	query := "default"
	if e.query != "" {
		query = strconv.Quote(e.query)
	}
	status := strings.ReplaceAll(e.status, "_", " ")
	if e.status == "ambiguous" {
		status = "is ambiguous"
	}
	msg := e.kind + " target " + query + " " + status
	if e.reason != "" {
		msg += ": " + clientText(e.reason)
	}
	width := 0
	for _, item := range e.candidates {
		width = max(width, utf8.RuneCountInString(clientText(str(item, "label"))))
	}
	for _, item := range e.candidates {
		id := first(str(item, "block_id"), str(item, "window_id"), str(item, "session_id"), str(item, "client_id"))
		msg += fmt.Sprintf("\n  %-*s  …%s", width, clientText(str(item, "label")), displayID(id, true))
		if where := clientText(str(item, "where")); where != "" {
			msg += "  " + where
		}
	}
	return msg
}
