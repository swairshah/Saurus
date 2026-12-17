package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"maps"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
)

// Host records survive --restore=false. A stored definition or a tombstone
// takes precedence over Lua. No client operation rewrites a Lua file.
type hostOverlay struct {
	Records map[string]M    `json:"records"`
	Hidden  map[string]bool `json:"hidden"`
}
type hostBook struct {
	overlay                 hostOverlay
	err                     error
	rows, desktop, warnings []M
	hash                    string
}

func hostID(label string) string {
	return "host:" + uuid.NewSHA1(uuid.NameSpaceURL, []byte("saurus:host:"+strings.ToLower(label))).String()
}

func validHostID(key string) bool {
	return strings.HasPrefix(key, "host:") && len(key) == 41 && uuid.Validate(key[5:]) == nil
}

func hostAddresses(row M) []string {
	var values []string
	for _, entry := range list(row, "endpoints") {
		s, _ := entry.(string)
		values = append(values, s)
	}
	return values
}

// Explain failures from the same endpoint parser used to connect. Avoid
// echoing credentials or a query string from a malformed URL into the UI.
func hostEndpointProblem(s string, err error) string {
	switch {
	case s == "":
		return "server endpoint is empty"
	case strings.TrimSpace(s) != s:
		return "server endpoint has leading or trailing space"
	}
	if u, e := url.Parse(s); e == nil && strings.Contains(s, "://") {
		switch u.Scheme {
		case "ssh", "http", "https":
			if u.Hostname() == "" {
				kind := "server"
				if u.Scheme == "ssh" {
					kind = "ssh"
				}
				return fmt.Sprintf("%s endpoint %q must include a host", kind, u.Scheme+"://")
			}
		case "unix":
			if u.User == nil && u.RawQuery == "" && u.Fragment == "" {
				if u.Host != "" {
					return fmt.Sprintf("Unix server endpoint %q must not include a host", s)
				}
				return fmt.Sprintf("Unix server endpoint %q must contain an absolute path", s)
			}
		default:
			return fmt.Sprintf("unsupported server endpoint scheme %q", u.Scheme)
		}
	}
	if err != nil {
		return err.Error()
	}
	return "invalid host endpoint"
}

func validatedHost(data M) (M, error) {
	h := maps.Clone(data)
	if h == nil {
		return nil, badRequest("expected host")
	}
	label := str(h, "label")
	switch {
	case label == "":
		return nil, badRequest("host record label: is empty")
	case strings.IndexFunc(label, unicode.IsControl) >= 0:
		return nil, badRequest("host record label: contains control characters")
	case strings.TrimSpace(label) != label:
		return nil, badRequest(fmt.Sprintf("host record label: %q has leading or trailing space", label))
	case utf8.RuneCountInString(label) > 64:
		return nil, badRequest("host record label: is longer than 64 characters")
	}
	if key, ok := h["id"]; ok {
		if _, ok := key.(string); !ok || !validHostID(str(h, "id")) {
			return nil, badRequest("expected host:UUID as the record id")
		}
	}
	for _, field := range []string{"icon", "host_id", "added_from"} {
		if v, ok := h[field]; ok {
			if _, ok := v.(string); !ok {
				return nil, badRequest("expected a string for " + field)
			}
		}
	}
	addresses := hostAddresses(h)
	if len(addresses) == 0 {
		return nil, badRequest("host record endpoints: is empty, but a host needs at least one endpoint")
	}
	normalized := make([]any, len(addresses))
	for i, s := range addresses {
		normalized[i] = normalizeHostEndpoint(s)
		if _, err := hostTarget(s); err != nil || s == "" || strings.TrimSpace(s) != s {
			return nil, badRequest(fmt.Sprintf("host record endpoints[%d]: %s", i, hostEndpointProblem(s, err)))
		}
	}
	h["endpoints"] = normalized
	return h, nil
}

func (b *hostBook) warn(h M, message string) {
	b.warnings = append(b.warnings, M{"source": h["source"], "severity": "warning", "message": message})
}

func labelConflict(old M) string {
	msg := fmt.Sprintf("the label %q is already used by the host at %s", old["label"], hostAddresses(old)[0])
	if source := str(old, "source"); source != "" {
		return msg + " declared at " + source
	}
	return msg + ", which was stored through the API"
}

// A saved edit or removal can hide a declaration, but it cannot fix an
// invalid endpoint or two declarations for the same record in the file.
func (b *hostBook) declarations(r *Runtime) []M {
	b.warnings = slices.Clone(r.hostWarnings)
	ids := map[string]M{}
	var records, conflicts []M
	for _, config := range asMaps(r.meta, "declared_hosts") {
		h, err := validatedHost(config)
		if err != nil {
			b.warn(config, fmt.Sprintf("host %q is ignored: %s", config["label"], err))
			continue
		}
		if h["id"] == nil {
			h["id"] = hostID(str(h, "label"))
		}
		key := str(h, "id")
		if old := ids[key]; old != nil {
			if strings.EqualFold(str(old, "label"), str(h, "label")) {
				b.warn(h, labelConflict(old))
			} else {
				conflicts = append(conflicts, h)
			}
			continue
		}
		ids[key] = h
		records = append(records, h)
	}
	for _, h := range conflicts {
		key := str(h, "id")
		b.warn(h, fmt.Sprintf("%q is already set at %s, so this entry at %s is ignored", key, ids[key]["source"], h["source"]))
	}
	return records
}

func (d *Server) rebuildHosts() {
	b := &d.book
	b.rows = []M{}
	b.desktop = []M{}
	labels := map[string]M{}
	for _, h := range b.overlay.Records {
		labels[strings.ToLower(str(h, "label"))] = h
		b.rows = append(b.rows, h)
	}
	for _, h := range b.declarations(d.config) {
		key := str(h, "id")
		if b.overlay.Hidden[key] || b.overlay.Records[key] != nil {
			continue
		}
		label := strings.ToLower(str(h, "label"))
		if old := labels[label]; old != nil {
			b.warn(h, labelConflict(old))
			continue
		}
		labels[label] = h
		b.rows = append(b.rows, h)
	}
	slices.SortFunc(b.rows, func(a, c M) int {
		return strings.Compare(strings.ToLower(str(a, "label")), strings.ToLower(str(c, "label")))
	})
	for _, v := range b.rows {
		b.desktop = append(b.desktop, desktopHost(v))
	}
	b.hash = fmt.Sprintf("%x", sha256.Sum256(encoded(b.rows)))
}

// Both the native overlay and a public hosts.list reply use validated records.
func desktopHost(record M) M {
	addresses := hostAddresses(record)
	return M{"host_id": record["id"], "label": record["label"], "address": addresses[0], "endpoints": addresses, "record": record}
}

const maxHostFile = 1 << 20

func hostFile() string { return filepath.Join(stateDir(), "hosts.json") }

func (d *Server) loadHosts() {
	b := &d.book
	next := hostOverlay{map[string]M{}, map[string]bool{}}
	data, e := os.ReadFile(hostFile())
	if os.IsNotExist(e) {
		// Import legacy single-address entries lazily. The original state
		// remains intact until the first successful host edit.
		for _, old := range d.Hosts {
			key, label := str(old, "host_id"), str(old, "label")
			if !validHostID(key) {
				key = hostID(label)
			}
			row, err := validatedHost(M{"id": key, "label": label, "endpoints": []any{str(old, "address")}})
			if err == nil {
				next.Records[key] = row
			}
		}
		e = nil
	} else if e == nil {
		if len(data) > maxHostFile {
			e = fmt.Errorf("file exceeds 1 MiB")
		} else {
			e = json.Unmarshal(data, &next)
		}
		if e == nil && (next.Hidden == nil || next.Records == nil) {
			e = fmt.Errorf("invalid host store")
		}
		labels := map[string]bool{}
		for k, v := range next.Records {
			if e != nil {
				break
			}
			if _, e = validatedHost(v); e != nil {
				break
			}
			label := strings.ToLower(str(v, "label"))
			if k != str(v, "id") || !validHostID(k) || labels[label] || next.Hidden[k] {
				e = fmt.Errorf("duplicate or invalid record")
				break
			}
			labels[label] = true
		}
	}
	b.err = e
	if e == nil {
		b.overlay = next
	}
	d.rebuildHosts()
}

func (d *Server) storeHosts(next hostOverlay) error {
	data, e := json.Marshal(next)
	if e != nil {
		return e
	}
	if len(data) > maxHostFile {
		return &requestError{"too_large", "host records exceed 1 MiB", 413}
	}
	f, e := os.CreateTemp(stateDir(), ".hosts-*")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	if _, e = f.Write(data); e != nil {
		f.Close()
		return e
	}
	if e = f.Close(); e != nil {
		return e
	}
	if e = os.Rename(f.Name(), hostFile()); e != nil {
		return e
	}
	d.book.overlay = next
	d.rebuildHosts()
	d.event("hosts_changed", M{"hash": d.book.hash})
	return nil
}

func (d *Server) hostRequest(method string, p M) (M, error) {
	b := &d.book
	if b.err != nil {
		return nil, &requestError{"conflict", fmt.Sprintf("cannot load %s: %s", hostFile(), b.err), 409}
	}
	if method == "hosts.list" {
		v := M{"hosts": b.rows, "hash": b.hash}
		if len(b.warnings) > 0 {
			v["diagnostics"] = b.warnings
		}
		return v, nil
	}
	next := hostOverlay{maps.Clone(b.overlay.Records), maps.Clone(b.overlay.Hidden)}
	if next.Records == nil {
		next.Records = map[string]M{}
	}
	if next.Hidden == nil {
		next.Hidden = map[string]bool{}
	}
	key := first(str(p, "id"), str(p, "host_id"))
	if method == "hosts.remove" {
		var found M
		for _, v := range b.rows {
			if key != "" && key == str(v, "id") || key == "" && strings.EqualFold(str(p, "label"), str(v, "label")) {
				found = v
				break
			}
		}
		if found == nil {
			if !validHostID(key) && str(p, "label") == "" {
				return nil, badRequest("expected host:UUID as id")
			}
			return M{"removed": false, "hash": b.hash}, nil
		}
		key = str(found, "id")
		delete(next.Records, key)
		next.Hidden[key] = true
		if err := d.storeHosts(next); err != nil {
			return nil, err
		}
		return M{"removed": true, "hash": b.hash}, nil
	}
	record := obj(p, "host")
	if len(record) == 0 && str(p, "address") != "" {
		record = M{"label": str(p, "label"), "endpoints": []any{str(p, "address")}}
		if key != "" {
			record["id"] = key
		}
	}
	h, err := validatedHost(record)
	if err != nil {
		return nil, err
	}
	delete(h, "source")
	delete(h, "updated_at")
	key = str(h, "id")
	if key == "" {
		uid, e := uuid.NewV7()
		if e != nil {
			return nil, e
		}
		key = "host:" + uid.String()
		h["id"] = key
	}
	for _, v := range b.rows {
		if key != str(v, "id") && strings.EqualFold(str(h, "label"), str(v, "label")) {
			return nil, &requestError{"conflict", fmt.Sprintf("host label %q is already in use", str(v, "label")), 409}
		}
	}
	if old := next.Records[key]; old != nil {
		current := maps.Clone(old)
		delete(current, "updated_at")
		if string(encoded(current)) == string(encoded(h)) {
			return M{"host": old, "hash": b.hash}, nil
		}
	}
	h["updated_at"] = time.Now().UTC().Format(time.RFC3339Nano)
	next.Records[key] = h
	delete(next.Hidden, key)
	if err := d.storeHosts(next); err != nil {
		return nil, err
	}
	return M{"host": h, "hash": b.hash}, nil
}
