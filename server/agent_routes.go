package main

import (
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"

	"golang.org/x/sys/unix"
)

// All mutations run under the server lock. Each shell keeps one path for
// its lifetime. A window transfer changes just the terminal link. Starting
// or stopping a forward changes just the session link, including for shells
// that were already open.
type agentDirectory struct {
	dir, fallback string
}

func (a *agentDirectory) cleanup() {
	if a.dir != "" {
		os.RemoveAll(a.dir)
		a.dir = ""
	}
}

func (a *agentDirectory) path(kind, key string) string {
	// Hash IDs so neither restored state nor a client can supply a pathname.
	hash := sha256.Sum256([]byte(key))
	return filepath.Join(a.dir, fmt.Sprintf("%s-%x", kind, hash[:8]))
}

func (a *agentDirectory) prepare(roots ...string) error {
	// Restricted Linux accounts may lack write access to /tmp. A long
	// runtime or state path can also exceed sockaddr_un.sun_path.
	var last error
	for _, root := range roots {
		if !filepath.IsAbs(root) {
			continue
		}
		dir, err := os.MkdirTemp(root, "saurus-agent-")
		if err != nil {
			last = err
			continue
		}
		a.dir = dir
		if len(a.path("f", "")) >= len(unix.RawSockaddrUnix{}.Path) {
			a.cleanup()
			last = fmt.Errorf("SSH agent socket path too long under %s", root)
			continue
		}
		if path := os.Getenv("SSH_AUTH_SOCK"); filepath.IsAbs(path) {
			a.fallback = path
		}
		return nil
	}
	return fmt.Errorf("no usable SSH agent directory: %w", last)
}

func (a *agentDirectory) session(sid string) (string, error) {
	if a.dir == "" {
		if err := a.prepare("/tmp", os.Getenv("XDG_RUNTIME_DIR"), os.TempDir(), stateDir()); err != nil {
			return "", err
		}
	}
	link := a.path("s", sid)
	if a.fallback != "" {
		// Never overwrite a live forward when another pane starts.
		if err := os.Symlink(a.fallback, link); err != nil && !os.IsExist(err) {
			return "", err
		}
	}
	return link, nil
}

func replaceAgentLink(path, target string) error {
	next := path + ".new"
	if err := os.Symlink(target, next); err != nil {
		return err
	}
	if err := os.Rename(next, path); err != nil {
		os.Remove(next)
		return err
	}
	return nil
}

func (a *agentDirectory) terminal(b *Block, sid string) error {
	target, err := a.session(sid)
	if err != nil {
		return err
	}
	path := a.path("t", b.ID)
	if err := replaceAgentLink(path, target); err != nil {
		return err
	}
	b.agentPath = path
	return nil
}

func (b *Block) removeAgentLink() {
	if b.agentPath != "" {
		os.Remove(b.agentPath)
		b.agentPath = ""
	}
}

// With no server agent the session link is intentionally absent. An away
// forward keeps its socket and rejects new connections until reclaimed.
type agentRoute struct {
	link, fallback string
}

func (r *agentRoute) restore(listener string) {
	if target, err := os.Readlink(r.link); err != nil || target != listener {
		return
	}
	if r.fallback == "" || replaceAgentLink(r.link, r.fallback) != nil {
		os.Remove(r.link)
	}
}
