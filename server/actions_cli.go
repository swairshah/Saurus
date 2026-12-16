package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"unicode/utf8"
)

const actionsHelp = `saurus actions [-C CLIENT] [--json]

List Lua actions and built-in block actions in server order. Use -C to
list a connected client's actions. Optional arguments end in ?. Run an
action with saurus do NAME [KEY=VALUE...].`

func (r *publicClient) actionCatalog(client string) (M, error) {
	if client != "" {
		return r.call("client.inspect", M{"client_id": client})
	}
	return r.call("client.keymap", M{})
}

func (r *publicClient) listActions(query string, asJSON bool) error {
	var client string
	if query != "" {
		target, err := r.target(query, "client", "", "")
		if err != nil {
			return err
		}
		client = str(target, "client_id")
	}
	catalog, err := r.actionCatalog(client)
	if err != nil {
		return err
	}
	actions := asMaps(catalog, "actions")
	if asJSON {
		encoder := json.NewEncoder(os.Stdout)
		encoder.SetIndent("", "  ")
		return encoder.Encode(M{"actions": actions})
	}
	printActions(actions)
	return nil
}

func printActions(actions []M) {
	nameWidth, titleWidth := len("NAME"), len("TITLE")
	for _, a := range actions {
		nameWidth = max(nameWidth, utf8.RuneCountInString(str(a, "name")))
		titleWidth = max(titleWidth, utf8.RuneCountInString(str(a, "title")))
	}
	row := func(name, title, args string) {
		line := fmt.Sprintf("%-*s  %-*s  %s", nameWidth, name, titleWidth, title, args)
		fmt.Println(clientText(strings.TrimRight(line, " ")))
	}
	row("NAME", "TITLE", "ARGS")
	for _, a := range actions {
		schema := obj(a, "args")
		row(str(a, "name"), str(a, "title"), first(argumentNames(schema), str(schema, "type")))
	}
}
