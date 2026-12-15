package main

import (
	"context"
	"fmt"
	"github.com/gorilla/websocket"
	"io"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const tunnel = "com.superlogical.tunnel"

type forwarding struct {
	pending                                                  sync.Map
	ctx                                                      context.Context
	cancel                                                   context.CancelFunc
	l                                                        net.Listener
	network, addr, path, clientAddr, clientTarget, lastOwner string
	connections                                              atomic.Int32
}

// Embedded forwards are for development services on this machine. Never bind
// a wildcard listener or relay to a non-loopback TCP address.
func forwardEndpoint(a M, listen bool) (network, address string, e error) {
	if path := str(a, "path"); path != "" {
		full := expand(path)
		if !filepath.IsAbs(full) || strings.ContainsRune(full, 0) {
			return "", "", fmt.Errorf("expected an absolute path or ~/path")
		}
		return "unix", filepath.Clean(full), nil
	}
	host := first(str(a, "host"), str(a, "address"), "127.0.0.1")
	if host == "localhost" {
		host = "127.0.0.1"
	}
	ip, e := netip.ParseAddr(host)
	port := num(a, "port", -1)
	if e != nil || !ip.IsLoopback() || port < 0 || port > 65535 || !listen && port == 0 || float64(int(port)) != port {
		return "", "", fmt.Errorf("expected a loopback address and valid port")
	}
	return "tcp", net.JoinHostPort(ip.String(), strconv.Itoa(int(port))), nil
}
func newTunnel(p *Peer, host, sid string, spec M) (*Block, error) {
	a := obj(spec, "options")
	listen := str(spec, "flavor") == tunnel+".listen"
	if flag(a, "ssh_agent", false) {
		return nil, fmt.Errorf("SSH agent forwarding is unsupported")
	}
	network, addr, e := forwardEndpoint(a, listen)
	if e != nil {
		return nil, e
	}
	f := &forwarding{network: network, addr: addr, clientAddr: str(a, "client_address"), clientTarget: str(a, "client_target"), path: str(a, "path"), lastOwner: p.ID}
	if listen {
		l, e := net.Listen(network, addr)
		if e != nil {
			return nil, e
		}
		if network == "unix" {
			if e := os.Chmod(addr, 0600); e != nil {
				l.Close()
				return nil, e
			}
		}
		f.l = l
		f.addr = l.Addr().String()
	}
	f.ctx, f.cancel = context.WithCancel(context.Background())
	b := &Block{ID: id("block"), Placement: "detached", Host: host, Session: sid, Owner: p.ID, Creator: tunnel, Flavor: str(spec, "flavor"), Label: str(spec, "label"), forward: f}
	return b, nil
}
func (f *forwarding) close() {
	f.cancel()
	f.pending.Range(func(k, v any) bool {
		if c, ok := f.pending.LoadAndDelete(k); ok {
			c.(net.Conn).Close()
		}
		return true
	})
	if f.l != nil {
		f.l.Close()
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
		if b.closed || f.connections.Load() >= 128 {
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

func (f *forwarding) serve(socket *websocket.Conn, ref string) {
	var c net.Conn
	if f.l == nil {
		dialer := net.Dialer{Timeout: 8 * time.Second}
		c, _ = dialer.DialContext(f.ctx, f.network, f.addr)
	} else if v, ok := f.pending.LoadAndDelete(ref); ok {
		c = v.(net.Conn)
	}
	if c == nil {
		socket.WriteMessage(websocket.BinaryMessage, []byte{0x82, 2})
		return
	}
	defer c.Close()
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
	defer context.AfterFunc(f.ctx, func() { c.Close(); socket.Close() })()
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
