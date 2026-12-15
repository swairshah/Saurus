package main

import (
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
)

// This information is private to the server state file. Block options and
// snapshot contents are never part of a desktop or public session snapshot.
type pluginState struct {
	Options any               `json:"options,omitempty"`
	Files   map[string][]byte `json:"files"`
}
type pluginBlock struct {
	saved   pluginState
	conn    *pluginConnection
	api     M
	focused bool
}

func collectSnapshot(dir string) (map[string][]byte, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	left := int64(16 << 20)
	files := map[string][]byte{}
	err = fs.WalkDir(root.FS(), ".", func(path string, e fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if e.IsDir() {
			return nil
		}
		info, err := e.Info()
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() || len(files) >= 512 || info.Size() > left {
			return fmt.Errorf("unsupported snapshot file or size")
		}
		f, err := root.Open(path)
		if err != nil {
			return err
		}
		defer f.Close()
		data, err := io.ReadAll(io.LimitReader(f, left+1))
		if err != nil {
			return err
		}
		left -= int64(len(data))
		if left < 0 {
			return fmt.Errorf("snapshot too large")
		}
		files[path] = data
		return nil
	})
	return files, err
}

func restoreSnapshot(dir string, files map[string][]byte) error {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	for path, content := range files {
		if !fs.ValidPath(path) || path == "." {
			return fmt.Errorf("invalid snapshot path")
		}
		if err = root.MkdirAll(filepath.Dir(path), 0700); err != nil {
			return err
		}
		if err = root.WriteFile(path, content, 0600); err != nil {
			return err
		}
	}
	return nil
}

func (c *pluginConnection) snapshotBlock(key string) (map[string][]byte, error) {
	dir, err := os.MkdirTemp("", "saurus-block-snapshot-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	if _, err = c.call("block.snapshot", M{"block_id": key, "dir": dir}); err != nil {
		return nil, err
	}
	return collectSnapshot(dir)
}

func (d *Server) snapshotPlugins(only *pluginConnection) {
	d.Lock()
	pending := map[*Block]*pluginConnection{}
	for _, b := range d.blocks {
		if b.plugin != nil && b.plugin.conn.alive() && (only == nil || b.plugin.conn == only) && !b.held {
			pending[b] = b.plugin.conn
		}
	}
	d.Unlock()
	for b, c := range pending {
		if !c.alive() {
			continue
		}
		data, err := c.snapshotBlock(b.ID)
		if err != nil {
			slog.Debug("plugin snapshot unavailable", "block", b.ID, "error", err)
			continue
		}
		d.Lock()
		if d.blocks[b.ID] == b && b.plugin.conn == c {
			b.plugin.saved.Files = data
		}
		d.Unlock()
	}
}

func (p *pluginBlock) create(c *pluginConnection, b *Block, restore bool) error {
	params := M{"flavor": b.Flavor, "session_id": b.Session, "block_id": b.ID}
	if p.saved.Options != nil {
		params["options"] = p.saved.Options
	}
	method := "block.create"
	if restore {
		dir, err := os.MkdirTemp("", "saurus-block-restore-")
		if err != nil {
			return err
		}
		defer os.RemoveAll(dir)
		if err = restoreSnapshot(dir, p.saved.Files); err != nil {
			return err
		}
		params["dir"] = dir
		method = "block.restore"
	}
	res, err := c.call(method, params)
	if err != nil {
		return err
	}
	payload, _ := res.(M)
	if str(payload, "block_id") != b.ID {
		return fmt.Errorf("plugin did not acknowledge requested block ID")
	}
	return nil
}
