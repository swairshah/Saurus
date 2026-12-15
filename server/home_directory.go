package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"maps"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// The cached list is the last acknowledged server snapshot. Overlay edits for
// display, retaining each record's pre-edit value for a reconnect conflict check.
type heldEdit struct {
	ID     string `json:"id"`
	Before M      `json:"before,omitempty"`
	After  M      `json:"after,omitempty"`
}
type homeCache struct {
	ID       string     `json:"host_id"`
	Updated  string     `json:"copy_time"`
	Snapshot []M        `json:"hosts"`
	Pending  []heldEdit `json:"pending"`
}

func (c *homeCache) load(path string) error {
	edit, err := inspectSettings(path)
	if err != nil || edit.before == nil {
		return err
	}
	if json.Unmarshal(edit.before, c) != nil || c.ID == "" {
		return fmt.Errorf("unreadable home cache %s", path)
	}
	for _, change := range c.Pending {
		if !validHostID(change.ID) || change.After != nil && str(change.After, "id") != change.ID || change.Before != nil && str(change.Before, "id") != change.ID {
			return fmt.Errorf("invalid queued host edit in %s", path)
		}
	}
	return nil
}

func (c *homeCache) save(path string) error {
	data := encoded(c)
	if len(data) > 4<<20 {
		return fmt.Errorf("host cache exceeds 4 MiB")
	}
	return writeUnit(path, data)
}

func recordFor(rows []M, id string) M {
	for _, h := range rows {
		if str(h, "id") == id {
			return h
		}
	}
	return nil
}

func adjusted(rows []M, id string, after M) []M {
	for i, h := range rows {
		if str(h, "id") != id {
			continue
		}
		if after == nil {
			return slices.Delete(rows, i, i+1)
		}
		rows[i] = after
		return rows
	}
	if after != nil {
		return append(rows, after)
	}
	return rows
}

func sameHost(a, b M) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	a = maps.Clone(a)
	b = maps.Clone(b)
	delete(a, "updated_at")
	delete(b, "updated_at")
	return bytes.Equal(encoded(a), encoded(b))
}

func (c *homeCache) hold(id string, after M) {
	before := recordFor(c.Snapshot, id)
	for i, change := range c.Pending {
		if change.ID != id {
			continue
		}
		if sameHost(after, before) {
			c.Pending = slices.Delete(c.Pending, i, i+1)
		} else {
			c.Pending[i] = heldEdit{id, before, after}
		}
		return
	}
	if !sameHost(before, after) {
		c.Pending = append(c.Pending, heldEdit{id, before, after})
	}
}

type directoryRow struct {
	Record M      `json:"host"`
	From   string `json:"from"`
	Held   bool   `json:"held"`
}
type homeDirectory struct {
	home          homeChoice
	cache         homeCache
	path          string
	remote, local *directoryLink
	rows          []directoryRow
	warnings      []M
	release       func()
	cancel        context.CancelFunc
}

func (d *homeDirectory) close() {
	d.remote.close()
	d.local.close()
	if d.release != nil {
		d.release()
	}
	d.cancel()
}
func (d *homeDirectory) warn(name, msg string) {
	d.warnings = append(d.warnings, M{"server": name, "message": msg})
}
func (d *homeDirectory) displayed() M {
	h := M{"label": d.home.Label, "endpoint": d.home.Endpoint, "this_machine": d.home.Local, "reached": d.remote != nil}
	if d.remote == nil && d.cache.Updated != "" {
		h["copy_time"] = d.cache.Updated
	}
	return M{"home": h, "hosts": d.rows, "warnings": d.warnings}
}
func (d *homeDirectory) find(label string) *directoryRow {
	for i, r := range d.rows {
		if strings.EqualFold(str(r.Record, "label"), label) || str(r.Record, "id") == label {
			return &d.rows[i]
		}
	}
	return nil
}
func (d *homeDirectory) readList(link *directoryLink, name string) ([]M, error) {
	reply, err := link.call("hosts.list", M{})
	if err != nil {
		return nil, err
	}
	if _, ok := reply["hosts"].([]any); !ok {
		return nil, fmt.Errorf("%s did not return a host list", name)
	}
	for _, w := range asMaps(reply, "diagnostics") {
		d.warn(name, strings.TrimSpace(str(w, "source")+" "+str(w, "message")))
	}
	return asMaps(reply, "hosts"), nil
}

func replyHost(reply M) M { h, _ := reply["host"].(M); return h }

func saveHost(link *directoryLink, id string, host M) (M, error) {
	if host == nil {
		return link.call("hosts.remove", M{"id": id})
	}
	return link.call("hosts.put", M{"host": host})
}

// A disconnected client may receive no reply to a successful put. Replaying
// an identical record with its original UUID must not add a duplicate.
func (d *homeDirectory) synchronize() error {
	c := &d.cache
	snapshot, e := d.readList(d.remote, d.home.name())
	if e != nil {
		return e
	}
	c.Snapshot = snapshot
	c.Updated = time.Now().UTC().Format(time.RFC3339Nano)
	if d.home.Local {
		return nil
	}
	var held []heldEdit
	for _, change := range c.Pending {
		now := recordFor(c.Snapshot, change.ID)
		if sameHost(change.After, now) {
			continue
		}
		if !sameHost(change.Before, now) {
			d.warn(d.home.name(), "A host changed on another device. The edit to "+first(str(now, "label"), str(change.Before, "label"), change.ID)+" is still held.")
			held = append(held, change)
			continue
		}
		reply, err := saveHost(d.remote, change.ID, change.After)
		if err != nil {
			d.warn(d.home.name(), "Holding "+change.ID+": "+err.Error())
			held = append(held, change)
			continue
		}
		c.Snapshot = adjusted(c.Snapshot, change.ID, replyHost(reply))
	}
	c.Pending = held
	return c.save(d.path)
}

func (d *homeDirectory) merge(local []M) {
	names := map[string]bool{}
	for _, record := range local {
		names[strings.ToLower(str(record, "label"))] = true
		d.rows = append(d.rows, directoryRow{record, "this_machine", false})
	}
	rows := slices.Clone(d.cache.Snapshot)
	held := map[string]bool{}
	for _, change := range d.cache.Pending {
		// Rex marks new, unsent records as held. Pending edits to existing
		// records still display the last server timestamp.
		visible := maps.Clone(change.After)
		if visible != nil && change.Before["updated_at"] != nil {
			visible["updated_at"] = change.Before["updated_at"]
		}
		rows = adjusted(rows, change.ID, visible)
		held[change.ID] = change.Before == nil
	}
	for _, row := range rows {
		label := str(row, "label")
		if names[strings.ToLower(label)] {
			d.warn(d.home.name(), fmt.Sprintf("the host %q is hidden by a host on this machine with the same label", label))
			continue
		}
		d.rows = append(d.rows, directoryRow{row, "home", held[str(row, "id")]})
	}
	slices.SortStableFunc(d.rows, func(a, b directoryRow) int {
		return strings.Compare(strings.ToLower(str(a.Record, "label")), strings.ToLower(str(b.Record, "label")))
	})
}

func openDirectory(opts map[string]string) (*homeDirectory, error) {
	timeout, e := hostTimeout(opts)
	if e != nil {
		return nil, e
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	d := &homeDirectory{cancel: cancel, rows: []directoryRow{}, warnings: []M{}}
	ok := false
	defer func() {
		if !ok {
			d.close()
		}
	}()
	d.release, e = homeLock(ctx)
	if e != nil {
		return nil, e
	}
	d.home, e = readHome()
	if e != nil {
		return nil, e
	}
	if expected, set := opts["--expected-home"]; set && (d.home.Local || expected != d.home.Endpoint) {
		return nil, fmt.Errorf("the home server changed, refresh the host list before editing")
	}
	auto := opts["--autostart"] != "false"
	var local []M
	if !d.home.Local {
		key := sha256.Sum256([]byte(first(d.home.HostID, d.home.Endpoint)))
		d.path = filepath.Join(stateDir(), fmt.Sprintf("home-%x.json", key[:16]))
		if e = d.cache.load(d.path); e != nil {
			return nil, e
		}
		d.local, e = directoryConnect(ctx, thisMachine(), auto)
		if e == nil {
			local, e = d.readList(d.local, "this machine")
		}
		if e != nil {
			d.warn("this machine", "local hosts unavailable: "+e.Error())
		}
	}
	d.remote, e = directoryConnect(ctx, d.home, auto)
	if e != nil {
		if d.home.Local || d.cache.Updated == "" && d.home.HostID == "" {
			return nil, fmt.Errorf("home %s is unreachable: %w", d.home.name(), e)
		}
		if d.cache.ID == "" {
			d.cache.ID = d.home.HostID
		}
	} else {
		id := str(d.remote.status, "host_id")
		if (d.home.HostID != "" && d.home.HostID != id) || (d.cache.ID != "" && d.cache.ID != id) {
			return nil, fmt.Errorf("home %s has a different host ID, no queued changes sent", d.home.name())
		}
		d.cache.ID = id
		if e = d.synchronize(); e != nil {
			return nil, e
		}
	}
	d.merge(local)
	ok = true
	return d, nil
}

func (d *homeDirectory) change(from, id string, host M) (M, error) {
	if from == "this_machine" {
		if d.local == nil {
			return nil, fmt.Errorf("the local host list is unavailable")
		}
		return saveHost(d.local, id, host)
	}
	if d.home.Local {
		return saveHost(d.remote, id, host)
	}
	if d.remote == nil {
		d.cache.hold(id, host)
		if e := d.cache.save(d.path); e != nil {
			return nil, e
		}
		if host == nil {
			return M{"removed": true, "held": true}, nil
		}
		return M{"host": host, "held": true}, nil
	}
	reply, e := saveHost(d.remote, id, host)
	if e != nil {
		return nil, e
	}
	d.cache.Snapshot = adjusted(d.cache.Snapshot, id, replyHost(reply))
	d.cache.Pending = slices.DeleteFunc(d.cache.Pending, func(c heldEdit) bool { return c.ID == id })
	d.cache.Updated = time.Now().UTC().Format(time.RFC3339Nano)
	return reply, d.cache.save(d.path)
}
