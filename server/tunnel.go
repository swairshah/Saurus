package main

import (
	"context"
	"fmt"
	"io"
	"maps"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
	"golang.org/x/net/idna"
)

const tunnel = "com.superlogical.tunnel"

type forwarding struct {
	agent                    *agentRoute
	away                     M
	pending                  sync.Map
	ctx                      context.Context
	cancel                   context.CancelFunc
	l                        net.Listener
	network, addr, path      string
	clientAddr, clientTarget string
	lastOwner, principal     string
	connections              atomic.Int32
}

// A dropped forwarding CLI stays visible to "forward ls" during the
// reconnect window. Keep only its public record, never a live *Peer.
func (d *Server) awayForwards(sid string, now time.Time) map[string]M {
	var lost map[string]M
	for _, b := range d.blocks {
		f := b.forward
		if f == nil || f.away == nil || (sid != "" && b.Session != sid) {
			continue
		}
		at, _ := f.away["connection_lost_at"].(time.Time)
		if now.Sub(at) >= time.Minute {
			f.away = nil
			continue
		}
		if lost == nil {
			lost = map[string]M{}
		}
		lost[f.lastOwner] = maps.Clone(f.away)
	}
	return lost
}

// Resolve a destination on the dialing side, including names that only
// exist on the other machine. Binding outside loopback requires an explicit
// listen address. Never infer a wildcard from a missing host.
func forwardHost(host string, listen bool) (string, error) {
	if listen {
		switch host {
		case "*":
			return "", nil
		case "", "localhost":
			return "127.0.0.1", nil
		}
	}
	if ip, err := netip.ParseAddr(host); err == nil {
		return ip.String(), nil
	}
	name, err := idna.Lookup.ToASCII(host)
	if err != nil || name == "" || strings.Trim(name, ".") == "" || strings.Contains(name, "..") {
		return "", fmt.Errorf("invalid forwarding host %q", host)
	}
	return name, nil
}

func forwardEndpoint(a M, listen bool) (network, address string, e error) {
	if path := str(a, "path"); path != "" {
		full := expand(path)
		if !filepath.IsAbs(full) || strings.ContainsRune(full, 0) {
			return "", "", fmt.Errorf("expected an absolute path or ~/path")
		}
		return "unix", filepath.Clean(full), nil
	}
	host, e := forwardHost(first(str(a, "host"), str(a, "address"), "127.0.0.1"), listen)
	if e != nil {
		return "", "", e
	}
	port := num(a, "port", -1)
	// Rex omits the zero-valued port when it requests a dynamic listener.
	if _, provided := a["port"]; listen && !provided {
		port = 0
	}
	if port < 0 || port > 65535 || !listen && port == 0 || float64(int(port)) != port {
		return "", "", fmt.Errorf("invalid forwarding port")
	}
	return "tcp", net.JoinHostPort(host, strconv.Itoa(int(port))), nil
}
func (d *Server) newTunnel(p *Peer, sid string, spec M) (*Block, error) {
	a := obj(spec, "options")
	listen := str(spec, "flavor") == tunnel+".listen"
	var route *agentRoute
	var network, addr string
	if flag(a, "ssh_agent", false) {
		if !listen || a["path"] != nil || a["address"] != nil || a["host"] != nil || a["port"] != nil {
			return nil, badRequest("SSH agent forwarding requires an automatic Unix listener")
		}
		link, err := d.agents.session(sid)
		if err != nil {
			return nil, err
		}
		network, addr = "unix", d.agents.path("f", sid)
		if target, _ := os.Readlink(link); target == addr {
			return nil, &requestError{"conflict", "session already has a forwarded SSH agent", 409}
		}
		route = &agentRoute{link: link, fallback: d.agents.fallback}
	} else {
		var err error
		network, addr, err = forwardEndpoint(a, listen)
		if err != nil {
			return nil, err
		}
	}
	f := &forwarding{
		agent:   route,
		network: network, addr: addr, path: str(a, "path"),
		clientAddr: str(a, "client_address"), clientTarget: str(a, "client_target"),
		lastOwner: p.ID, principal: p.principal(),
	}
	if listen {
		l, e := listenForward(network, addr)
		if e != nil {
			return nil, e
		}
		f.l = l
		f.addr = l.Addr().String()
		if route != nil {
			if err := replaceAgentLink(route.link, f.addr); err != nil {
				l.Close()
				return nil, err
			}
		}
	}
	f.ctx, f.cancel = context.WithCancel(context.Background())
	b := &Block{ID: id("block"), Placement: "detached", Host: d.HostID, Session: sid, Owner: p.ID, Creator: tunnel, Flavor: str(spec, "flavor"), Label: str(spec, "label"), forward: f}
	return b, nil
}

// The listener belongs to the block. Streams, pending connections and
// tickets belong to a single control connection, even after a fast reattach.
func (f *forwarding) release() {
	f.cancel()
	f.pending.Range(func(k, v any) bool {
		if c, ok := f.pending.LoadAndDelete(k); ok {
			c.(net.Conn).Close()
		}
		return true
	})
}

func (f *forwarding) close() {
	f.release()
	if f.agent != nil {
		f.agent.restore(f.addr)
	}
	if f.l != nil {
		f.l.Close()
	}
}

// Called under the server lock, just like ticket creation and consumption.
func (d *Server) changeForwardOwner(b *Block) {
	f := b.forward
	f.release()
	for key, t := range d.tickets {
		if t.block == b {
			delete(d.tickets, key)
		}
	}
	if b.Owner != "" {
		f.away = nil
		f.lastOwner = b.Owner
		f.ctx, f.cancel = context.WithCancel(context.Background())
	}
}
func (f *forwarding) info() M {
	r := M{"flavor": "dial", "target": f.addr, "connections": f.connections.Load(), "last_owner": f.lastOwner}
	if f.l != nil {
		r["flavor"] = "listen"
		r["address"] = f.addr
		delete(r, "target")
	}
	if f.path != "" {
		r["requested_path"] = f.path
	}
	if f.agent != nil {
		r["ssh_agent"] = true
	}
	if f.clientAddr != "" {
		r["client_address"] = f.clientAddr
	}
	if f.clientTarget != "" {
		r["client_target"] = f.clientTarget
	}
	return r
}

func (d *Server) acceptForward(b *Block) {
	f := b.forward
	for {
		c, e := f.l.Accept()
		if e != nil {
			return
		}
		ref := id("conn")
		d.Lock()
		if b.closed || b.Owner == "" || f.connections.Load() >= 128 {
			c.Close()
			d.Unlock()
			continue
		}
		count := 0
		f.pending.Range(func(k, v any) bool { count++; return count < 128 })
		if count == 128 {
			c.Close()
			d.Unlock()
			continue
		}
		f.pending.Store(ref, c)
		d.event("tunnel.connection_requested", M{"block_id": b.ID, "session_id": b.Session, "client": b.Owner, "ref": ref, "peer": c.RemoteAddr().String()})
		d.Unlock()
		time.AfterFunc(30*time.Second, func() {
			if v, ok := f.pending.LoadAndDelete(ref); ok {
				v.(net.Conn).Close()
			}
		})
	}
}

func (f *forwarding) serve(ctx context.Context, socket *websocket.Conn, ref string) {
	var c net.Conn
	if f.l == nil {
		dialer := net.Dialer{Timeout: 8 * time.Second}
		c, _ = dialer.DialContext(ctx, f.network, f.addr)
	} else if v, ok := f.pending.LoadAndDelete(ref); ok {
		c = v.(net.Conn)
	}
	if c == nil {
		socket.WriteMessage(websocket.BinaryMessage, []byte{0x82, 2})
		return
	}
	defer c.Close()
	defer context.AfterFunc(ctx, func() { c.Close(); socket.Close() })()
	if f.connections.Add(1) > 128 {
		f.connections.Add(-1)
		return
	}
	defer f.connections.Add(-1)
	hello := make([]byte, 32)
	hello[0] = 0x81
	hello[24] = 1
	if e := socket.WriteMessage(websocket.BinaryMessage, hello); e != nil {
		return
	}
	relay(c, &byteSocket{conn: socket, duplex: true})
}

// An empty binary frame carries a half-close. Leave the reverse direction
// open until the other side has also finished writing.
func relay(c net.Conn, s *byteSocket) {
	s.conn.SetReadDeadline(time.Time{})
	s.conn.SetReadLimit(4 << 20)
	done := make(chan error, 2)
	go func() {
		_, e := io.Copy(s, c)
		if e == nil {
			e = s.finish()
		}
		done <- e
	}()
	go func() {
		_, e := io.Copy(c, s)
		if h, ok := c.(interface{ CloseWrite() error }); ok && e == nil {
			e = h.CloseWrite()
		}
		done <- e
	}()
	for i := 0; i < 2; i++ {
		if e := <-done; e != nil {
			c.Close()
			s.conn.Close()
		}
	}
	s.conn.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""), time.Now().Add(time.Second))
}
