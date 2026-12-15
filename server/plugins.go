package main

import (
	"fmt"
	"log/slog"
	"maps"
	"os"
	"reflect"
	"slices"
	"strings"
	"time"
)

// Server.mu protects the registry and block associations. pluginMu serializes
// reconfiguration with disk snapshots. Process startup, shutdown, method calls
// and filesystem I/O do not hold the server lock.
type hostedPlugin struct {
	spec     pluginSpec
	file     os.FileInfo
	conn     *pluginConnection
	creators []M
	failures int
	retry    time.Time
	started  time.Time
}

func (p *hostedPlugin) status() M {
	row := p.spec.summary()
	row["state"] = "running"
	if !p.conn.alive() {
		row["state"] = "crashed"
	}
	creators := []string{}
	for _, c := range p.creators {
		creators = append(creators, str(c, "name"))
	}
	row["creators"] = creators
	return row
}

func (d *Server) pluginUpdate() {
	rows := d.pluginStatus()
	for _, row := range rows {
		delete(row, "program")
		delete(row, "source")
	}
	d.event("plugins_changed", M{"plugins": rows})
}
func (d *Server) pluginStatus() []M {
	rows := []M{}
	for _, key := range slices.Sorted(maps.Keys(d.plugins)) {
		rows = append(rows, d.plugins[key].status())
	}
	return rows
}
func (d *Server) pluginFlavor(flavor string) (*hostedPlugin, M) {
	for _, p := range d.plugins {
		for _, c := range p.creators {
			for _, f := range c["flavors"].([]M) {
				if str(f, "flavor") == flavor {
					return p, c
				}
			}
		}
	}
	return nil, nil
}
func (d *Server) pluginCatalog() []M {
	var result []M
	for _, p := range d.plugins {
		for _, row := range p.creators {
			c := maps.Clone(row)
			c["host_id"] = d.HostID
			if !p.conn.alive() {
				c["unavailable_reason"] = "plugin_crashed"
			}
			result = append(result, c)
		}
	}
	slices.SortFunc(result, func(a, b M) int { return strings.Compare(str(a, "name"), str(b, "name")) })
	return result
}
func sortedMethods(api M) []string { return slices.Sorted(maps.Keys(obj(api, "methods"))) }
func pluginHelp(c M) M {
	name := str(c, "name")
	flavors := []string{}
	for _, f := range c["flavors"].([]M) {
		flavors = append(flavors, str(f, "flavor"))
	}
	api := obj(obj(c, "api"), "methods")
	methods := []M{}
	for _, key := range slices.Sorted(maps.Keys(api)) {
		spec := obj(api, key)
		qualified := name + "." + key
		m := fields(spec, "description output_schema")
		m["name"], m["invoke"] = key, M{"method": qualified}
		if spec["input_schema"] != nil {
			m["args_schema"] = spec["input_schema"]
		}
		if str(m, "description") == "" {
			m["description"] = fmt.Sprintf("Call %s on a %s block.", key, name)
		}
		m["validation_notes"] = []string{"Call " + qualified + " with session_id, block_id and method arguments under args."}
		methods = append(methods, m)
	}
	return M{"creator": name, "flavors": flavors, "methods": methods}
}

func (d *Server) monitorPlugins(done <-chan struct{}) {
	ticker := time.NewTicker(750 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-done:
			return
		case <-ticker.C:
			d.Lock()
			pending := d.opts.pluginReload
			for _, p := range d.plugins {
				if !p.conn.alive() && !time.Now().Before(p.retry) {
					pending = true
				}
			}
			d.Unlock()
			if pending {
				_ = d.syncPlugins("", true)
			}
		}
	}
}

func fileChanged(a, b os.FileInfo) bool {
	if a == nil || b == nil {
		return a != b
	}
	return !os.SameFile(a, b) || a.Size() != b.Size() || !a.ModTime().Equal(b.ModTime())
}

func (d *Server) syncPlugins(force string, monitor bool) error {
	d.pluginMu.Lock()
	defer d.pluginMu.Unlock()
	d.Lock()
	if d.stopping {
		d.Unlock()
		return fmt.Errorf("server stopping")
	}
	if d.plugins == nil {
		d.plugins = map[string]*hostedPlugin{}
	}
	old := maps.Clone(d.plugins)
	dirs, configured := d.opts.blockDirs, d.config.plugins
	d.Unlock()
	desired := discoverPlugins(dirs, configured)
	if monitor && !d.opts.pluginReload {
		desired = map[string]pluginSpec{}
		for k, p := range old {
			desired[k] = p.spec
		}
	}
	if _, ok := desired[force]; force != "" && !ok {
		return &requestError{"not_found", "unknown plugin", 404}
	}
	for name, p := range old {
		if _, ok := desired[name]; !ok {
			d.disconnectPlugin(name, p, true)
		}
	}
	for _, name := range slices.Sorted(maps.Keys(desired)) {
		spec, p := desired[name], old[name]
		file, _ := os.Stat(spec.program)
		if p != nil && name != force && reflect.DeepEqual(spec, p.spec) && !(d.opts.pluginReload && fileChanged(file, p.file)) {
			if p.conn.alive() || monitor && time.Now().Before(p.retry) {
				continue
			}
		}
		conn, creators, err := launchPlugin(spec)
		d.Lock()
		for k, q := range d.plugins {
			if k == name {
				continue
			}
			for _, prev := range q.creators {
				for _, next := range creators {
					if str(prev, "name") == str(next, "name") {
						err = fmt.Errorf("duplicate creator %q", prev["name"])
					}
				}
			}
		}
		d.Unlock()
		next := &hostedPlugin{spec: spec, file: file, conn: conn, creators: creators, started: time.Now()}
		if err != nil {
			conn.stop()
			slog.Warn("block plugin unavailable", "name", name, "error", err)
			if p != nil && p.conn.alive() {
				// A broken replacement must not interrupt a working plugin.
				if name == force {
					return err
				}
				continue
			}
			next.conn = nil
			next.creators = nil
			if p != nil {
				next.creators = p.creators
				if time.Since(p.started) < time.Minute {
					next.failures = min(p.failures+1, 6)
				}
			}
			next.retry = time.Now().Add(time.Second << next.failures)
		}
		if p != nil {
			d.disconnectPlugin(name, p, false)
		}
		d.Lock()
		d.plugins[name] = next
		if conn != nil && err == nil {
			go d.watchPlugin(conn)
		}
		for _, b := range d.blocks {
			if b.plugin == nil || b.plugin.conn != nil {
				continue
			}
			host, creator := d.pluginFlavor(b.Flavor)
			if host != next || str(creator, "name") != b.Creator {
				continue
			}
			b.plugin.api = obj(creator, "api")
			if err != nil || d.openPluginBlock(b, next.conn, true) != nil {
				b.State, b.Message = "error", "Plugin unavailable"
			}
		}
		d.pluginUpdate()
		d.Unlock()
		if name == force && err != nil {
			return err
		}
	}
	return nil
}

func (d *Server) disconnectPlugin(name string, p *hostedPlugin, removed bool) {
	// Stop new submissions before the last snapshot so a method cannot succeed
	// on the old process after its state has been copied to the replacement.
	if p.conn.alive() {
		d.Lock()
		p.conn.draining = true
		d.Unlock()
		d.snapshotPlugins(p.conn)
	}
	d.Lock()
	if removed {
		delete(d.plugins, name)
	}
	for _, b := range d.blocks {
		if b.plugin != nil && p.conn != nil && b.plugin.conn == p.conn {
			b.plugin.conn = nil
			b.State, b.Message = "error", "Plugin unavailable"
			_ = p.conn.enqueue("block.close", M{"block_id": b.ID}, nil)
		}
	}
	if removed {
		d.pluginUpdate()
	}
	d.Unlock()
	p.conn.shutdown()
}
func (c *pluginConnection) shutdown() {
	if c == nil {
		return
	}
	if c.alive() {
		// Wait for preceding block.close requests to reach the process.
		done := make(chan routeResult, 1)
		if c.enqueue("", nil, done) == nil {
			select {
			case <-done:
			case <-c.done:
			case <-time.After(300 * time.Millisecond):
			}
		}
	}
	c.stop()
	select {
	case <-c.exited:
	case <-time.After(time.Second):
	}
}
func (d *Server) stopPlugins() {
	d.pluginMu.Lock()
	defer d.pluginMu.Unlock()
	d.Lock()
	plugins := d.plugins
	d.plugins = nil
	for _, b := range d.blocks {
		b.closePlugin()
	}
	d.Unlock()
	for _, p := range plugins {
		p.conn.shutdown()
	}
}

func (d *Server) watchPlugin(c *pluginConnection) {
	for {
		select {
		case <-c.done:
			d.Lock()
			for _, p := range d.plugins {
				if p.conn == c && !d.stopping {
					for _, b := range d.blocks {
						if b.plugin != nil && b.plugin.conn == c {
							b.State, b.Message = "error", "Plugin disconnected"
						}
					}
					d.pluginUpdate()
				}
			}
			d.Unlock()
			return
		case ev := <-c.events:
			d.Lock()
			d.receivePluginEvent(c, ev)
			d.Unlock()
		}
	}
}
