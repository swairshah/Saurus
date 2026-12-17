package main

import (
	"encoding/json"
	"fmt"
	"strings"
)

// Service blocks have a layout and an owner, but never a PTY. A detached
// transfer and a pane created from Lua use the same provider and data API.
func serviceCreator(flavor string) string {
	switch flavor {
	case files + ".fs":
		return files
	case audio + ".speaker", audio + ".microphone":
		return audio
	case tunnel + ".dial", tunnel + ".listen":
		return tunnel
	}
	return ""
}

func (b *Block) service() bool {
	return b.Creator == files || b.Creator == audio || b.Creator == tunnel
}

func (d *Server) checkServiceOptions(creator string, spec M) error {
	flavor := str(spec, "flavor")
	opts := obj(spec, "options")
	invalid := func(err error) error {
		return badRequest(fmt.Sprintf("creating %q: %s", flavor, err))
	}
	switch creator {
	case files:
		if d.opts.noFS {
			return fmt.Errorf("file transfers disabled")
		}
		type Options struct {
			WorkingDir      string `json:"working_dir"`
			ExclusiveUpload bool   `json:"exclusive_upload"`
		}
		var parsed Options
		if err := json.Unmarshal(encoded(spec["options"]), &parsed); err != nil {
			return invalid(fmt.Errorf("decoding flavor options: %w", err))
		}
	case tunnel:
		if spec["options"] != nil {
			if _, ok := spec["options"].(M); !ok {
				return invalid(fmt.Errorf("expected an options object"))
			}
		}
		listen := flavor == tunnel+".listen"
		if flag(opts, "ssh_agent", false) {
			if !listen || opts["path"] != nil || opts["address"] != nil || opts["host"] != nil || opts["port"] != nil {
				return badRequest("SSH agent forwarding requires an automatic Unix listener")
			}
		} else if _, _, err := forwardEndpoint(opts, listen); err != nil {
			return invalid(err)
		}
	}
	return nil
}

func (d *Server) newServiceBlock(peer *Peer, sid, creator string, spec M) (*Node, error) {
	flavor := str(spec, "flavor")
	b := &Block{ID: newBlockID(), Session: sid, Host: d.HostID, Creator: creator, Flavor: flavor, servicePrincipal: peer.principal()}
	options := obj(spec, "options")
	switch creator {
	case tunnel:
		forward, err := d.startForward(sid, flavor, options)
		if err != nil {
			return nil, err
		}
		b.forward = forward
	case files:
		b.Cwd = pathAt(home(), str(options, "working_dir"))
		b.exclusiveUpload = flag(options, "exclusive_upload", false)
	}
	b.PluginMethods = sortedMethods(b.serviceAPI())
	b.Label = first(str(spec, "label"), strings.TrimPrefix(flavor, creator+"."))
	b.Program = strings.TrimPrefix(flavor, creator+".")
	d.blocks[b.ID] = b
	if b.forward != nil && b.forward.l != nil {
		go d.acceptForward(b)
	}
	return &Node{Block: b.ID}, nil
}

// Keep service calls out of terminalMethod, including a client.key aimed at
// the currently focused pane. Layout edits are shared by all block types.
func (d *Server) serviceMethod(peer *Peer, b *Block, name string, args M) (any, error) {
	switch b.Creator {
	case files:
		if b.Owner != peer.ID || b.servicePrincipal != peer.principal() {
			return nil, fmt.Errorf("file block belongs to another connection")
		}
		if name == "download_begin" || name == "upload_begin" {
			return d.prepare(peer, b, name, args)
		}
	case audio:
		if name == "status" {
			if len(args) != 0 {
				return nil, badRequest("status takes no arguments")
			}
			return d.audioStatus(b), nil
		}
	case tunnel:
		if name == "info" && b.forward != nil {
			return b.forward.info(), nil
		}
	}
	return nil, badRequest(fmt.Sprintf("unsupported %s operation %q", b.Creator, name))
}

func (b *Block) serviceAPI() M {
	switch b.Creator {
	case files:
		return fsAPI
	case audio:
		return audioAPI
	case tunnel:
		return tunnelAPI
	}
	return nil
}
