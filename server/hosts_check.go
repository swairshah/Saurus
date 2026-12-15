package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"text/tabwriter"
	"time"
)

const endpointWait = 8 * time.Second

func preferencePath(h M) string {
	sum := sha256.Sum256(encoded([]any{h["id"], hostAddresses(h)}))
	return filepath.Join(stateDir(), fmt.Sprintf("endpoint-%x", sum[:16]))
}
func preferredEndpoints(h M) []string {
	all := hostAddresses(h)
	if len(all) > 1 {
		if prior, e := inspectSettings(preferencePath(h)); e == nil && len(prior.before) > 0 {
			if i := slices.Index(all, string(prior.before)); i > 0 {
				copy(all[1:i+1], all[:i])
				all[0] = string(prior.before)
			}
		}
	}
	return all
}

// Only saved entries selected by label are eligible. Ask the server for
// status, without starting a daemon, creating sessions, or sending input.
func checkSavedHost(record M, timeout time.Duration) M {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	reply := M{"label": record["label"], "id": record["id"], "status": "unreachable_from_here"}
	attempts := []M{}
	addresses := preferredEndpoints(record)
	for i, endpoint := range addresses {
		if ctx.Err() != nil {
			break
		}
		attempt := M{"endpoint": endpoint}
		attempts = append(attempts, attempt)
		deadline, _ := ctx.Deadline()
		candidate, stop := context.WithTimeout(ctx, time.Until(deadline)/time.Duration(len(addresses)-i))
		link, err := directoryConnect(candidate, homeChoice{Endpoint: endpoint}, false)
		if err != nil {
			stop()
			attempt["error"] = err.Error()
			reply["detail"] = err.Error()
			if strings.HasPrefix(endpoint, "unix://") && err.Error() != "no socket at this path" {
				reply["status"] = "down"
				reply["detail"] = "server did not answer"
			}
			continue
		}
		link.close()
		stop()
		delete(reply, "detail")
		reply["endpoint"] = endpoint
		reply["status"] = "reachable"
		if expected := str(record, "host_id"); expected != "" && expected != str(link.status, "host_id") {
			reply["detail"] = "address leads to a different machine"
		} else if len(addresses) > 1 {
			if err = writeUnit(preferencePath(record), []byte(endpoint)); err != nil {
				reply["detail"] = "could not save the preferred address"
			}
		}
		break
	}
	reply["attempts"] = attempts
	return reply
}

func checkSavedHosts(d *homeDirectory, labels []string, timeout time.Duration, asJSON bool) error {
	for _, label := range labels {
		if d.find(label) == nil {
			return fmt.Errorf("no host has that label: %q", label)
		}
	}
	rows := []M{}
	for _, row := range d.rows {
		h := row.Record
		if len(labels) == 0 || slices.ContainsFunc(labels, func(s string) bool {
			return strings.EqualFold(str(h, "label"), s) || str(h, "id") == s
		}) {
			rows = append(rows, h)
		}
	}
	results := make([]M, len(rows))
	var group sync.WaitGroup
	slots := make(chan struct{}, 8)
	for i, row := range rows {
		slots <- struct{}{}
		group.Add(1)
		go func() {
			defer group.Done()
			defer func() { <-slots }()
			results[i] = checkSavedHost(row, timeout)
		}()
	}
	group.Wait()
	if asJSON {
		return json.NewEncoder(os.Stdout).Encode(M{"hosts": results})
	}
	if len(results) == 0 {
		fmt.Println("No hosts. Add one with saurus hosts add LABEL ENDPOINT")
		return nil
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 2, 2, ' ', 0)
	fmt.Fprintln(w, "LABEL\tSTATUS\tENDPOINT\tDETAIL")
	for i, h := range results {
		status := str(h, "status")
		if status == "unreachable_from_here" {
			status = "not reachable from here"
		}
		fmt.Fprintf(w, "%s\t%s\t%s\t%s\n", str(h, "label"), status, first(str(h, "endpoint"), strings.Join(hostAddresses(rows[i]), ", ")), str(h, "detail"))
	}
	return w.Flush()
}
