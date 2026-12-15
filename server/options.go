package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type serverOptions struct {
	noRestore, noFS, exitEmpty                   bool
	maxSessions, maxWindows, maxBlocks, maxPanes int
}

func defaultOptions() serverOptions {
	return serverOptions{maxSessions: 64, maxWindows: 64, maxBlocks: 1024, maxPanes: 64}
}

func parseServerOptions(args map[string]string) (serverOptions, error) {
	o := defaultOptions()
	paths := map[string]string{}
	for k, v := range args {
		switch k {
		case "--listen", "--state-dir", "--config":
			if k == "--listen" {
				if !strings.HasPrefix(v, "unix:///") {
					return o, fmt.Errorf("--listen expects unix:///absolute/path")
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
		case "--restore", "--no-fs", "--exit-empty":
			value, e := strconv.ParseBool(v)
			if e != nil {
				return o, fmt.Errorf("%s expects a boolean", k)
			}
			switch k {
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
func layoutSize(layout M, depth int) (int, error) {
	if depth > 16 {
		return 0, fmt.Errorf("layout is too deep")
	}
	if _, ok := layout["split"]; !ok {
		return 1, nil
	}
	split := obj(layout, "split")
	n, err := layoutSize(obj(split, "before"), depth+1)
	if err != nil {
		return 0, err
	}
	m, err := layoutSize(obj(split, "after"), depth+1)
	return n + m, err
}

func (d *Server) allowLayout(used int, layout M) error {
	count, err := layoutSize(layout, 0)
	if err != nil {
		return err
	}
	if err = capacity("panes", d.opts.maxPanes, used, count); err != nil {
		return err
	}
	return capacity("blocks", d.opts.maxBlocks, len(d.blocks), count)
}

func (d *Server) help() M {
	if !d.opts.noFS {
		return apiHelp
	}
	var types []M
	for _, item := range apiHelp["block_types"].([]M) {
		if str(item, "creator") != files {
			types = append(types, item)
		}
	}
	return M{"methods": apiHelp["methods"], "block_types": types}
}
