package main

import (
	"context"
	"encoding/base64"
	"fmt"
	"net"
	"os"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

func openStream(host, ticket string) (*byteSocket, error) {
	c, _, e := openDataStream(host, ticket, byteProtocol)
	if e != nil {
		return nil, e
	}
	return &byteSocket{conn: c}, nil
}
func openDataStream(host, ticket, protocol string) (*websocket.Conn, []byte, error) {
	c, e := dialDataStream(context.Background(), host, protocol)
	if e != nil {
		return nil, nil, e
	}
	welcome, e := greetDataStream(c, ticket, protocol)
	if e != nil {
		return nil, nil, e
	}
	return c, welcome, nil
}
func greetDataStream(c *websocket.Conn, ticket, protocol string) ([]byte, error) {
	data, e := base64.RawURLEncoding.DecodeString(ticket)
	if e != nil || len(data) != 16 {
		c.Close()
		return nil, fmt.Errorf("invalid data ticket")
	}
	c.SetReadLimit(4 << 20)
	c.SetWriteDeadline(time.Now().Add(10 * time.Second))
	if e = c.WriteMessage(websocket.BinaryMessage, append([]byte{1}, data...)); e != nil {
		c.Close()
		return nil, e
	}
	c.SetWriteDeadline(time.Time{})
	c.SetReadDeadline(time.Now().Add(10 * time.Second))
	typ, welcome, e := c.ReadMessage()
	if e != nil || typ != websocket.BinaryMessage || len(welcome) < 1 || welcome[0] != 0x81 || c.Subprotocol() != protocol {
		c.Close()
		return nil, fmt.Errorf("%s handshake failed", protocol)
	}
	return welcome, nil
}
func dialDataStream(ctx context.Context, host, protocol string) (*websocket.Conn, error) {
	dialer := websocket.Dialer{Subprotocols: []string{protocol}, HandshakeTimeout: 10 * time.Second}
	address := "ws://localhost/api/data"
	if strings.HasPrefix(host, "https://") {
		dialer.NetDialContext = dialHost
		endpoint, e := validateEndpoint(host)
		if e != nil {
			return nil, e
		}
		address = "wss://" + strings.TrimPrefix(endpoint, "https://") + "/api/data"
	} else {
		dialer.NetDialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socketPath())
		}
	}
	c, _, e := dialer.DialContext(ctx, address, nil)
	return c, e
}
func (s *byteSocket) ack() error {
	s.conn.SetReadDeadline(time.Now().Add(30 * time.Second))
	for {
		_, p, e := s.conn.ReadMessage()
		if websocket.IsCloseError(e, websocket.CloseNormalClosure) {
			return nil
		}
		if e != nil {
			return e
		}
		if len(p) > 0 {
			return fmt.Errorf("unexpected transfer response")
		}
	}
}
func transferArgs(args []string, host string) ([]string, string, bool, error) {
	if len(args) < 3 {
		return nil, "", false, fmt.Errorf("expected cp SOURCE... DESTINATION")
	}
	paths := []string{}
	upload := false
	for i, v := range args[1:] {
		prefix, name, remote := strings.Cut(v, ":")
		if strings.Contains(prefix, "/") {
			remote = false
		}
		if remote {
			if prefix != "" && host != "" && prefix != host {
				return nil, "", false, fmt.Errorf("conflicting server names")
			}
			if prefix != "" {
				host = prefix
			}
			if name == "" {
				name = "~"
			}
			v = name
		}
		if i == 0 {
			upload = !remote
		}
		if remote != (upload == (i == len(args)-2)) {
			return nil, "", false, fmt.Errorf("use :path for exactly one side of the copy")
		}
		paths = append(paths, v)
	}
	return paths, host, upload, nil
}
func copyFiles(c *websocket.Conn, host, sid string, paths []string, upload, recursive bool) error {
	specification := M{"flavor": files + ".fs", "session_id": sid, "label": "saurus cp", "options": M{"working_dir": "~"}}
	block, e := rpc(c, "session.new_block", specification)
	if e != nil {
		return e
	}
	id := str(block, "block_id")
	defer rpc(c, "block.close", M{"session_id": sid, "block_id": id})
	sources, dest := paths[:len(paths)-1], paths[len(paths)-1]
	args := M{"recursive": recursive, "paths": sources, "ref": "download:" + uuid.NewString()}
	method := "download_begin"
	cwd, e := os.Getwd()
	if e != nil {
		return e
	}
	tr := transfer{archive: true, path: pathAt(cwd, dest)}
	if upload {
		tr.plan, e = planArchive(cwd, sources, recursive)
		if e != nil {
			return e
		}
		method = "upload_begin"
		args = M{"roots": tr.plan.roots, "entries": len(tr.plan.entries), "size": tr.plan.size, "path": dest, "ref": "upload:" + uuid.NewString()}
	}
	response, e := rpc(c, "block.method", M{"session_id": sid, "block_id": id, "method": method, "args": args})
	if e != nil {
		return e
	}
	socket, e := openStream(host, str(response, "ticket"))
	if e != nil {
		return e
	}
	defer socket.conn.Close()
	if upload {
		if e := tr.send(socket); e != nil {
			return e
		}
		if e := socket.finish(); e != nil {
			return e
		}
		return socket.ack()
	}
	tr.roots = int(num(response, "roots", 0))
	tr.entries = int(num(response, "entries", 0))
	tr.size = int64(num(response, "size", 0))
	return tr.receive(socket)
}
