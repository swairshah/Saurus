package main

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"strings"
	"text/tabwriter"

	"github.com/google/uuid"
)

func namedHost(recs M, label string) M {
	for _, row := range asMaps(recs, "hosts") {
		if strings.EqualFold(str(row, "label"), label) || str(row, "id") == label {
			return row
		}
	}
	return nil
}

func hostCLI(args []string, options map[string]string, addresses []string) error {
	op := "list"
	if len(args) > 1 {
		op = args[1]
	}
	if op == "ls" {
		op = "list"
	}
	jsonOut := options["--json"] == "true"
	help := fmt.Errorf("use hosts list, check [LABEL...], add LABEL ENDPOINT..., edit LABEL [--label NEW] [--icon NAME] [--endpoint ADDRESS] or remove LABEL")
	if op == "add" && len(args) < 4 || (op == "edit" || op == "remove") && len(args) != 3 || op == "list" && len(args) > 2 {
		return help
	}
	d, e := openDirectory(options)
	if e != nil {
		return e
	}
	if op == "list" || op == "check" {
		d.close()
	} else {
		defer d.close()
	}
	if jsonOut && op == "list" {
		return json.NewEncoder(os.Stdout).Encode(d.displayed())
	}
	for _, w := range d.warnings {
		fmt.Fprintf(os.Stderr, "warning: %s: %s\n", str(w, "server"), str(w, "message"))
	}
	if op == "check" {
		timeout, err := hostTimeout(options)
		if err != nil {
			return err
		}
		return checkSavedHosts(d, args[2:], timeout, jsonOut)
	}
	if op == "list" {
		if d.remote == nil {
			fmt.Fprintf(os.Stderr, "%s is offline. Showing the saved host list.\n", d.home.name())
		}
		if len(d.rows) == 0 {
			fmt.Println("No hosts. Add one with saurus hosts add LABEL ENDPOINT")
			return nil
		}
		w := tabwriter.NewWriter(os.Stdout, 0, 2, 2, ' ', 0)
		fmt.Fprintln(w, "LABEL\tENDPOINTS\tFROM\tSOURCE")
		for _, row := range d.rows {
			h := row.Record
			from := d.home.name()
			if row.From == "this_machine" {
				from = "this machine"
			}
			if row.Held {
				from += " (held)"
			}
			fmt.Fprintf(w, "%s\t%s\t%s\t%s\n", str(h, "label"), strings.Join(hostAddresses(h), ", "), from, first(str(h, "source"), "stored"))
		}
		return w.Flush()
	}
	if op != "add" && op != "edit" && op != "remove" {
		return help
	}
	row := d.find(args[2])
	from := "home"
	var h M
	if op == "add" {
		if row != nil {
			return fmt.Errorf("host %q already exists", args[2])
		}
		if len(addresses) != 0 {
			return help
		}
		addresses = args[3:]
		id, err := uuid.NewV7()
		if err != nil {
			return err
		}
		name, _ := os.Hostname()
		h = M{"id": "host:" + id.String(), "label": args[2], "added_from": name}
	} else {
		if row == nil {
			return fmt.Errorf("no host has that label: %q", args[2])
		}
		from = row.From
		if options["--expected-home"] != "" && (from != "home" || str(row.Record, "id") != args[2]) {
			return fmt.Errorf("the saved host changed, refresh the host list before editing")
		}
		h = maps.Clone(row.Record)
	}
	id := str(h, "id")
	label := str(h, "label")
	if op == "remove" {
		h = nil
	} else {
		if name, set := options["--label"]; set && op == "edit" {
			h["label"] = name
		}
		if icon, set := options["--icon"]; set {
			if icon == "" {
				delete(h, "icon")
			} else {
				h["icon"] = icon
			}
		} else if op == "edit" && len(addresses) == 0 && options["--label"] == "" {
			return help
		}
		if len(addresses) > 0 {
			endpoints := make([]any, len(addresses))
			for i, s := range addresses {
				endpoints[i] = normalizeHostEndpoint(s)
			}
			h["endpoints"] = endpoints
		}
		delete(h, "source")
		delete(h, "updated_at")
		label = str(h, "label")
		if dupe := d.find(label); dupe != nil && dupe != row {
			return fmt.Errorf("host %q already exists", label)
		}
		if _, e = validatedHost(h); e != nil {
			return e
		}
	}
	result, e := d.change(from, id, h)
	if e != nil {
		return e
	}
	if jsonOut {
		return json.NewEncoder(os.Stdout).Encode(result)
	}
	if flag(result, "held", false) {
		fmt.Printf("%s is offline. Holding the change to %q until the next successful sync.\n", d.home.name(), label)
	} else {
		fmt.Printf("%s %s.\n", map[string]string{"edit": "Changed", "add": "Added", "remove": "Removed"}[op], label)
	}
	return nil
}

// Check the API before handing off a command. Never retry the command after
// sending it, since the request may have succeeded even if its reply was lost.
func chooseHost(h M) (string, error) {
	addresses := preferredEndpoints(h)
	if len(addresses) == 0 && str(h, "address") != "" {
		addresses = []string{str(h, "address")}
	}
	var failed []string
	for i, addr := range addresses {
		resolved, e := hostTarget(addr)
		if e != nil {
			failed = append(failed, e.Error())
			continue
		}
		if i == len(addresses)-1 {
			return resolved, nil
		}
		ctx, cancel := context.WithTimeout(context.Background(), endpointWait)
		link, err := directoryConnect(ctx, homeChoice{Endpoint: addr}, false)
		if err == nil {
			link.close()
			cancel()
			return resolved, nil
		}
		cancel()
		failed = append(failed, err.Error())
	}
	return "", fmt.Errorf("no usable endpoints for %s: %s", str(h, "label"), strings.Join(failed, ", "))
}
