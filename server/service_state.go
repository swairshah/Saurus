package main

import (
	"log/slog"
	"net"
	"slices"
)

// Keep only the requested endpoint. Live clients, tickets, credentials,
// accepted connections and dynamically allocated ports never enter the snapshot.
type savedService struct {
	Principal string `json:"principal"`
	Options   M      `json:"options"`
}

func (b *Block) savedService() (savedService, bool) {
	state := savedService{Principal: b.servicePrincipal}
	switch b.Creator {
	case audio:
	case tunnel:
		if b.forward == nil || b.forward.agent != nil || !restorableForward(b.Flavor, b.forward.options) {
			return savedService{}, false
		}
		state.Options = b.forward.options
	default:
		// A file transfer only lives for this server process.
		return savedService{}, false
	}
	return state, state.Principal != ""
}

// Do not reopen a public listener or route an SSH agent on unattended
// restart. A dial endpoint opens no socket until its owner requests data.
func restorableForward(flavor string, options M) bool {
	if options == nil || options["ssh_agent"] != nil {
		return false
	}
	network, addr, err := forwardEndpoint(options, flavor == tunnel+".listen")
	if err != nil {
		return false
	}
	if flavor == tunnel+".dial" || network == "unix" {
		return true
	}
	host, _, err := net.SplitHostPort(addr)
	return err == nil && net.ParseIP(host).IsLoopback()
}

func (d *Server) restoreService(sid string, b *Block, state savedService) bool {
	if state.Principal == "" || serviceCreator(b.Flavor) != b.Creator {
		return false
	}
	b.PluginMethods = sortedMethods(b.serviceAPI())
	b.servicePrincipal = state.Principal
	b.Session = sid
	b.Owner = ""
	switch b.Creator {
	case audio:
		return true
	case tunnel:
		if !restorableForward(b.Flavor, state.Options) {
			return false
		}
		f, err := d.startForward(sid, b.Flavor, state.Options)
		if err != nil {
			slog.Warn("could not restore forward", "block", b.ID, "error", err)
			return false
		}
		b.forward = f
		if f.l != nil {
			go d.acceptForward(b)
		}
		return true
	}
	return false
}

// Prune only the snapshot's copy. Removing a transient leaf must also
// collapse its split, and remove a layer or a tab if that leaf stood alone.
func (s *Session) filterServices(keep func(*Block) bool) {
	discard := func(b *Block) bool { return b.service() && !keep(b) }
	s.Detached = slices.DeleteFunc(s.Detached, discard)
	s.Windows = slices.DeleteFunc(s.Windows, func(w *Window) bool {
		w.Layers = slices.DeleteFunc(w.Layers, func(l *Layer) bool {
			l.Blocks = slices.DeleteFunc(l.Blocks, func(b *Block) bool {
				if !discard(b) {
					return false
				}
				l.Root = l.Root.cut(b.ID)
				return true
			})
			return l.Root == nil
		})
		return len(w.Layers) == 0
	})
}
