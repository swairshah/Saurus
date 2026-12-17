package main

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"maps"
	"slices"
	"time"
)

const reconnectWindow = time.Minute
const maxLostClients = 256

// Keep only a resumable identity. An independent terminal data socket
// remains on its block under this client ID until detach or expiry.
type lostClient struct {
	key         [32]byte
	principal   string
	origin      string
	summary     M
	attached    map[string]bool
	memberships map[string]sessionPresence
	scope       string
	disabled    bool
	owners      map[string]uint64
	waiting     map[string]bool
	until       time.Time
}

func (p *Peer) issueReconnectToken() string {
	var raw [16]byte
	rand.Read(raw[:])
	token := base64.RawURLEncoding.EncodeToString(raw[:])
	p.reconnectKey = sha256.Sum256([]byte(token))
	return token
}

// The transport has already authenticated the new connection. A token can
// only restore its own principal, once, after the previous transport ended.
func (d *Server) resume(p *Peer, token string, now time.Time) *lostClient {
	d.expireClients(now)
	if len(token) != 22 {
		return nil
	}
	key := sha256.Sum256([]byte(token))
	for id, old := range d.lost {
		if key != old.key || p.principal() != old.principal || p.origin != old.origin || d.peers[id] != nil {
			continue
		}
		delete(d.lost, id)
		p.ID, p.joined = id, old.summary["connected_at"].(time.Time)
		p.attached, p.scope, p.disableControl = old.attached, old.scope, old.disabled
		// Restore the observed sessions now. A fresh subscription will pick
		// up any sessions created offline and start sending snapshots again.
		p.memberships = old.memberships
		p.joinedAs = obj(old.summary, "principal")
		return old
	}
	return nil
}

func (d *Server) restorePeer(p *Peer, old *lostClient) {
	for _, sid := range p.sessionIDs() {
		d.event("client_connection_changed", M{"session_id": sid, "client_id": p.ID, "principal": p.clientPrincipal(), "connection_state": "connected"})
	}
	changes := ownershipChanges{}
	for id, epoch := range old.owners {
		b := d.blocks[id]
		if b == nil || b.held || (b.tracksClaims() && !b.hasClaim(p.ID)) {
			continue
		}
		if b.forward != nil && (b.forward.lastOwner != p.ID || b.servicePrincipal != p.principal()) {
			continue
		}
		if b.Owner != "" && b.claimEpoch != epoch {
			// A deliberate takeover during the outage wins. The returning
			// terminal viewer already has its original place in the queue.
			continue
		}
		previous := b.Owner
		if previous != "" && !b.tracksClaims() {
			b.waiters = append([]string{previous}, remove(b.waiters, previous)...)
		}
		b.Owner = p.ID
		d.reassign(b, previous, "restore", changes)
	}
	for id := range old.waiting {
		if b := d.blocks[id]; b != nil && !b.held && b.tracksClaims() {
			d.reassign(b, b.Owner, "restore", changes)
		}
	}
	changes.publish(d)
	if summary := p.summary(); !bytes.Equal(encoded(summary["info"]), encoded(old.summary["info"])) {
		d.event("client_changed", M{"client": summary})
	}
}

func (d *Server) disconnect(p *Peer, abrupt bool, now time.Time) {
	delete(d.peers, p.ID)
	if abrupt && !d.stopping && (p.remote == nil || p.remote.ctx == nil || p.remote.ctx.Err() == nil) &&
		(len(p.attached) > 0 || p.scope != "" || p.gui || len(p.memberships) > 0) {
		if d.lost == nil {
			d.lost = make(map[string]*lostClient)
		}
		if len(d.lost) >= maxLostClients {
			var first string
			for id, c := range d.lost {
				if first == "" || c.until.Before(d.lost[first].until) {
					first = id
				}
			}
			d.forgetClient(first)
		}
		summary := p.summary()
		// Keep a bounded description even when a client supplied large or
		// unrecognized hello fields. Never retain its action schemas.
		info := M{}
		for _, k := range []string{"kind", "name", "platform", "version", "label"} {
			if v, ok := obj(summary, "info")[k].(string); ok && len(v) <= 1024 {
				info[k] = v
			}
		}
		if len(info) == 0 {
			delete(summary, "info")
		} else {
			summary["info"] = info
		}
		summary["connection_state"], summary["connection_lost_at"] = "lost", now
		old := &lostClient{
			key: p.reconnectKey, principal: p.principal(), origin: p.origin, summary: summary,
			attached: maps.Clone(p.attached), memberships: maps.Clone(p.memberships), scope: p.scope, disabled: p.disableControl,
			owners: map[string]uint64{}, waiting: map[string]bool{}, until: now.Add(reconnectWindow),
		}
		d.lost[p.ID] = old
		for id, b := range d.blocks {
			if b.Owner == p.ID {
				old.owners[id] = b.claimEpoch
			} else if b.hasClaim(p.ID) {
				old.waiting[id] = true
			}
		}
		ids, _ := summary["session_ids"].([]string)
		for _, sid := range ids {
			d.event("client_connection_changed", M{"session_id": sid, "client_id": p.ID, "principal": p.clientPrincipal(), "connection_state": "lost", "connection_lost_at": now})
		}
	}
	d.releasePeer(p)
	if d.lost[p.ID] == nil {
		d.clientLeft(p.ID, p.clientPrincipal(), p.memberships)
	}
}

func (d *Server) clientLeft(id string, principal M, sessions map[string]sessionPresence) {
	for key, t := range d.tickets {
		if t.terminal != nil && t.terminal.clientID == id {
			delete(d.tickets, key)
		}
	}
	if len(sessions) != 0 {
		for _, s := range d.Sessions {
			if _, present := sessions[s.ID]; !present {
				continue
			}
			s.viewers = remove(s.viewers, id)
			d.event("client_disconnected", M{"session_id": s.ID, "client_id": id, "principal": principal})
		}
	}
	d.event("client_left", M{"client_id": id})
}

func (d *Server) expireClients(now time.Time) {
	for id, old := range d.lost {
		if !now.Before(old.until) {
			d.forgetClient(id)
		}
	}
}
func (d *Server) forgetClient(id string) {
	old := d.lost[id]
	delete(d.lost, id)
	d.clearUndo(func(u undoItem) bool { return u.owner == id })
	for _, b := range d.blocks {
		b.finishStreams(id)
		b.clearClaim(id)
		delete(b.desired, id)
		delete(b.themes, id)
	}
	d.clientLeft(id, obj(old.summary, "principal"), old.memberships)
}

func (d *Server) detachLostClients(sid string) {
	for id, old := range d.lost {
		if _, present := old.memberships[sid]; !present {
			continue
		}
		// Freeze the sessions each desktop saw at disconnect. Closed
		// sessions disappear, but new ones wait until the next subscription.
		ids, _ := old.summary["session_ids"].([]string)
		if i := slices.Index(ids, sid); i >= 0 {
			if len(ids) == 1 {
				delete(old.summary, "session_ids")
			} else {
				old.summary["session_ids"] = slices.Delete(slices.Clone(ids), i, i+1)
			}
		}
		delete(old.attached, sid)
		delete(old.memberships, sid)
		d.event("client_disconnected", M{"session_id": sid, "client_id": id, "principal": old.summary["principal"]})
	}
}
