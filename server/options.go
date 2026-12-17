package main

import (
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type serverOptions struct {
	blockDirs                                    []string
	pluginReload                                 bool
	tail                                         tailOptions
	origins                                      []string
	logFormat                                    string
	logLevel                                     slog.Level
	logSize                                      int64
	noRestore, noFS, exitEmpty                   bool
	maxSessions, maxWindows, maxBlocks, maxPanes int
}

func defaultOptions() serverOptions {
	return serverOptions{logFormat: "text", logSize: 50 << 20, maxSessions: 64, maxWindows: 64, maxBlocks: 1024, maxPanes: 64}
}

func parseServerOptions(args map[string]string) (serverOptions, error) {
	o := defaultOptions()
	paths := map[string]string{}
	for k, v := range args {
		switch k {
		case "--block-dir":
			for _, path := range strings.Split(v, "\x00") {
				if path == "" {
					return o, fmt.Errorf("missing plugin directory")
				}
				abs, e := filepath.Abs(expand(path))
				if e != nil {
					return o, e
				}
				o.blockDirs = append(o.blockDirs, abs)
			}
		case originFlag:
			validated, err := normalizePatterns(strings.Split(v, ","))
			if err != nil {
				return o, err
			}
			o.origins = validated
		case "--tailscale", "--tailscale-hostname", "--tailscale-auth-key-file", "--tailscale-advertise-tag", "--tailscale-control-url", "--tailscale-allow-tailnet-members", "--tailscale-outbound":
			if err := o.tail.option(k, v); err != nil {
				return o, err
			}
		case "--log-format":
			if v != "text" && v != "json" {
				return o, fmt.Errorf("expected text or json for --log-format")
			}
			o.logFormat = v
		case "--log-level":
			level, ok := map[string]slog.Level{"debug": slog.LevelDebug, "info": slog.LevelInfo, "warn": slog.LevelWarn, "error": slog.LevelError}[v]
			if !ok {
				return o, fmt.Errorf("expected debug, info, warn or error for --log-level")
			}
			o.logLevel = level
		case "--log-max-size":
			n, e := parseLogSize(v)
			if e != nil {
				return o, e
			}
			o.logSize = n
		case "--listen", "--state-dir", "--config":
			if k == "--listen" {
				if !socketEndpoint(v) {
					return o, fmt.Errorf("--listen expects an absolute path or unix:///absolute/path")
				}
				v = strings.TrimPrefix(v, "unix://")
			}
			if v == "" {
				return o, fmt.Errorf("missing path for %s", k)
			}
			path, e := filepath.Abs(expand(v))
			if e != nil {
				return o, e
			}
			paths[map[string]string{"--listen": "SAURUS_SOCKET", "--state-dir": "SAURUS_HOME", "--config": "SAURUS_CONFIG"}[k]] = path
		case "--block-plugin-reload", "--restore", "--no-fs", "--exit-empty":
			value, e := strconv.ParseBool(v)
			if e != nil {
				return o, fmt.Errorf("%s expects a boolean", k)
			}
			switch k {
			case "--block-plugin-reload":
				o.pluginReload = value
			case "--restore":
				o.noRestore = !value
			case "--no-fs":
				o.noFS = value
			case "--exit-empty":
				o.exitEmpty = value
			}
		case "--max-sessions", "--max-windows", "--max-blocks", "--max-panes":
			n, err := strconv.Atoi(v)
			if err != nil || n < 0 {
				return o, fmt.Errorf("%s expects a nonnegative integer", k)
			}
			*map[string]*int{"--max-sessions": &o.maxSessions, "--max-windows": &o.maxWindows, "--max-blocks": &o.maxBlocks, "--max-panes": &o.maxPanes}[k] = n
		default:
			return o, fmt.Errorf("unsupported server run flag %s", k)
		}
	}
	if err := o.tail.validate(); err != nil {
		return o, err
	}
	for k, v := range paths {
		if err := os.Setenv(k, v); err != nil {
			return o, err
		}
	}
	return o, nil
}

func capacity(name string, limit, used, added int) error {
	if limit > 0 && (added > limit || used > limit-added) {
		return fmt.Errorf("maximum number of %s reached (%d)", name, limit)
	}
	return nil
}

// Check the whole proposed tree before starting any child processes.
func (d *Server) layoutSize(layout M, depth int) (int, error) {
	if depth > 16 {
		return 0, fmt.Errorf("layout is too deep")
	}
	if layout["split"] == nil {
		spec := obj(layout, "block")
		if _, err := normalizedLabel(spec, "label"); err != nil {
			return 0, err
		}
		return 1, d.checkPaneOptions(spec)
	}
	split := obj(layout, "split")
	if err := validateSplitRatio(split); err != nil {
		return 0, err
	}
	n, err := d.layoutSize(obj(split, "before"), depth+1)
	if err != nil {
		return 0, err
	}
	m, err := d.layoutSize(obj(split, "after"), depth+1)
	return n + m, err
}

func (d *Server) allowLayout(used int, layout M) error {
	count, err := d.layoutSize(layout, 0)
	if err != nil {
		return err
	}
	if err = capacity("panes", d.opts.maxPanes, used, count); err != nil {
		return err
	}
	return capacity("blocks", d.opts.maxBlocks, len(d.blocks), count)
}

func (d *Server) help() M {
	if !d.opts.noFS && len(d.plugins) == 0 {
		return apiHelp
	}
	var types []M
	for _, item := range apiHelp["block_types"].([]M) {
		if !d.opts.noFS || str(item, "creator") != files {
			types = append(types, item)
		}
	}
	for _, c := range d.pluginCatalog() {
		types = append(types, pluginHelp(c))
	}
	return M{"methods": apiHelp["methods"], "block_types": types}
}
