package main

import (
	"context"
	"encoding/json"
	"fmt"
	"github.com/gorilla/websocket"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/user"
	"time"
)

type localConnectionKey struct{}

// Check the kernel's credentials on the local listener before accepting
// control, stream or file connections. HTTPS has a separate admission path.
func localConnection(ctx context.Context, c net.Conn) context.Context {
	socket, ok := c.(*net.UnixConn)
	if !ok {
		return ctx
	}
	raw, e := socket.SyscallConn()
	if e != nil {
		return ctx
	}
	var uid, gid, pid int
	var err error
	if e = raw.Control(func(fd uintptr) { uid, gid, pid, err = localIdentity(int(fd)) }); e != nil || err != nil || uid != os.Geteuid() {
		return ctx
	}
	principal := M{"kind": "peer", "transport": "unix", "uid": uid, "gid": gid, "display": fmt.Sprintf("uid %d", uid)}
	if pid > 0 {
		principal["pid"] = pid
	}
	return context.WithValue(ctx, localConnectionKey{}, principal)
}
func localOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Context().Value(localConnectionKey{}) == nil {
			http.Error(w, "local user required", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}
func (p *Peer) identity() M {
	if p.remote != nil {
		return M{"kind": "node", "transport": "https", "display": p.principal()}
	}
	if p.local != nil {
		return p.local
	}
	return M{"kind": "peer", "transport": "unix", "display": fmt.Sprintf("uid %d", os.Getuid()), "uid": os.Getuid(), "gid": os.Getgid()}
}
func accountName() string {
	if u, e := user.Current(); e == nil && u.Username != "" {
		return u.Username
	}
	return first(os.Getenv("USER"), fmt.Sprint(os.Getuid()))
}
func whoami(c *websocket.Conn, host string, asJSON bool) error {
	result, e := rpc(c, "server.whoami", M{})
	if e != nil {
		return e
	}
	status, e := rpc(c, "server.status", M{})
	if e != nil {
		return e
	}
	version, e := rpc(c, "server.version", M{})
	if e != nil {
		return e
	}
	for _, key := range []string{"pid", "instance_id", "host_id", "started_at", "exit_empty", "session_count", "tailscale"} {
		if value, ok := status[key]; ok {
			result[key] = value
		}
	}
	result["rex_version"] = first(str(version, "rex_version"), str(version, "version"))
	result["api_revision"] = version["api_revision"]
	result["exit_empty"] = flag(status, "exit_empty", false)
	if u, ok := result["account"].(M); ok {
		result["account"] = str(u, "login_name")
	}
	if host == "" {
		host = (&url.URL{Scheme: "unix", Path: socketPath()}).String()
		if id := os.Getenv("SAURUS_BLOCK"); id != "" {
			if b, err := cliTarget(c, id, "block", "", ""); err == nil {
				for _, k := range []string{"session_id", "window_id", "block_id"} {
					if s := str(b, k); s != "" {
						result[k] = s
					}
				}
			}
		}
	}
	result["endpoint"] = host
	if asJSON {
		encoder := json.NewEncoder(os.Stdout)
		encoder.SetIndent("", "  ")
		return encoder.Encode(result)
	}
	p := obj(result, "principal")
	fmt.Printf("you: %s over %s, acting as %s\nendpoint: %s\n", first(str(p, "display"), str(p, "name")), str(p, "transport"), str(result, "account"), host)
	for _, listener := range asMaps(status, "listeners") {
		detail := str(listener, "transport")
		if s := str(listener, "admission"); s != "" {
			detail += ", " + s
		}
		if flag(listener, "primary", false) {
			detail += ", primary"
		}
		fmt.Printf("listener: %s (%s)\n", str(listener, "endpoint"), detail)
	}
	started := str(result, "started_at")
	if t, e := time.Parse(time.RFC3339Nano, started); e == nil {
		started = t.Format(time.RFC3339)
	}
	fmt.Printf("pid: %v\ninstance: %s\nhost: %s\nstarted: %s\nversion: %s\n", result["pid"], str(result, "instance_id"), str(result, "host_id"), started, str(result, "rex_version"))
	fmt.Printf("api: revision %v (supports %v to %v)\nexit-empty: %v\nsessions: %v\ntailscale: %s\n", result["api_revision"], num(version, "api_min_revision", 0), result["api_revision"], result["exit_empty"], result["session_count"], str(obj(status, "tailscale"), "state"))
	if status["device_policy"] == nil {
		fmt.Println("policy: none")
	} else {
		fmt.Println("policy: configured")
	}
	for _, key := range []string{"session", "window", "block"} {
		fmt.Printf("%s: %s\n", key, first(str(result, key+"_id"), "-"))
	}
	return nil
}
