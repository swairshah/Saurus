package main

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

// The embedded node has independent state and never controls the system's
// Tailscale installation. No listener exists until an explicit local enable.
type tailService struct {
	mu       sync.Mutex
	commands sync.Mutex
	node     *tsnet.Server
	client   *local.Client
	host     string
	allow    bool
	cancel   context.CancelFunc
	status   M
}

type remoteContext struct{}
type transportPeer struct {
	principal string
	ctx       context.Context
}

func remote(r *http.Request) *transportPeer {
	p, _ := r.Context().Value(remoteContext{}).(*transportPeer)
	return p
}

func (t *tailService) snapshot() M {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.status == nil {
		return M{"state": "disabled", "allow_tailnet_members": false}
	}
	return t.status
}
func (t *tailService) shutdown(logout bool) error {
	t.mu.Lock()
	node, c, stop := t.node, t.client, t.cancel
	if node == nil {
		t.mu.Unlock()
		return nil
	}
	t.node, t.client, t.cancel, t.status = nil, nil, nil, nil
	t.mu.Unlock()
	stop()
	var e error
	if logout {
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		e = c.Logout(ctx)
	}
	return errors.Join(e, node.Close())
}

var hostPattern = regexp.MustCompile(`^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$`)

func validateEndpoint(v string) (string, error) {
	u, e := url.Parse(v)
	if e != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || u.Path != "" && u.Path != "/" {
		return "", fmt.Errorf("expected an https://host address without credentials, query or path")
	}
	return "https://" + u.Host, nil
}

// A StableNodeID only identifies a node within its own coordination service.
func pinControl(endpoint string) error {
	path := filepath.Join(stateDir(), "coordination")
	name := first(endpoint, "https://controlplane.tailscale.com")
	prev, e := os.ReadFile(path)
	if e == nil {
		if string(prev) != name {
			return fmt.Errorf("this Saurus profile belongs to a different coordination service, use a separate SAURUS_HOME")
		}
		return nil
	}
	if !os.IsNotExist(e) {
		return e
	}
	if endpoint != "" {
		for _, file := range []string{"tailnet", "paired.json"} {
			if _, e := os.Stat(filepath.Join(stateDir(), file)); !os.IsNotExist(e) {
				return fmt.Errorf("use a new SAURUS_HOME for a custom coordination service")
			}
		}
	}
	f, e := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if e != nil {
		return e
	}
	_, err := f.WriteString(name)
	return errors.Join(err, f.Close())
}
func (d *Server) tailCommand(peer *Peer, method string, p M) (any, error) {
	if peer.remote != nil {
		return nil, fmt.Errorf("manage Tailscale from the local server")
	}
	t := &d.tail
	t.commands.Lock()
	defer t.commands.Unlock()
	t.mu.Lock()
	node, c, host := t.node, t.client, t.host
	t.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	action := strings.TrimPrefix(method, "server.tailscale.")
	switch action {
	case "logout", "disable":
		if err := t.shutdown(action == "logout"); err != nil {
			return nil, err
		}
	case "enable":
		host = first(str(p, "hostname"), host, "saurus")
		if !hostPattern.MatchString(host) {
			return nil, fmt.Errorf("expected a single DNS label")
		}
		control := str(p, "control_url")
		if control != "" {
			normalized, e := validateEndpoint(control)
			if e != nil {
				return nil, e
			}
			control = normalized
		}
		allow := flag(p, "allow_tailnet_members", false)
		tags := []string{}
		for _, v := range list(p, "advertise_tags") {
			tag, ok := v.(string)
			if !ok || !strings.HasPrefix(tag, "tag:") {
				return nil, fmt.Errorf("expected tag:NAME")
			}
			tags = append(tags, tag)
		}
		if node != nil {
			if host != t.host || control != "" || len(tags) > 0 || str(p, "auth_key") != "" {
				return nil, fmt.Errorf("disable the node before reconfiguring it, or use rename")
			}
			t.mu.Lock()
			previous := t.allow
			t.allow = allow
			t.mu.Unlock()
			if previous && !allow {
				// Changing policy must also end existing upgraded sockets.
				if err := t.shutdown(false); err != nil {
					return nil, err
				}
				node = nil
			}
		}
		if node == nil {
			if e := pinControl(control); e != nil {
				return nil, e
			}
			node = &tsnet.Server{Dir: filepath.Join(stateDir(), "tailnet"), Hostname: host, ControlURL: control, AuthKey: str(p, "auth_key"), AdvertiseTags: tags,
				Logf: func(string, ...any) {}, UserLogf: func(string, ...any) {}}
			if e := node.Start(); e != nil {
				node.Close()
				return nil, e
			}
			client, e := node.LocalClient()
			if e != nil {
				node.Close()
				return nil, e
			}
			life, stop := context.WithCancel(context.Background())
			t.mu.Lock()
			t.node, t.client, t.cancel, t.host, t.allow = node, client, stop, host, allow
			t.status = M{"state": "starting", "allow_tailnet_members": allow, "https": M{"state": "pending"}}
			t.mu.Unlock()
			go d.watchNode(life, node, client)
		}
	case "login":
		if c == nil {
			return nil, fmt.Errorf("enable Tailscale first")
		}
		if e := c.StartLoginInteractive(ctx); e != nil {
			return nil, e
		}
	case "rename":
		if c == nil {
			return nil, fmt.Errorf("enable Tailscale first")
		}
		host = str(p, "hostname")
		if !hostPattern.MatchString(host) {
			return nil, fmt.Errorf("expected a single DNS label")
		}
		if _, e := c.EditPrefs(ctx, &ipn.MaskedPrefs{Prefs: ipn.Prefs{Hostname: host}, HostnameSet: true}); e != nil {
			return nil, e
		}
		t.mu.Lock()
		t.host = host
		t.mu.Unlock()
	default:
		return nil, fmt.Errorf("unknown Tailscale operation")
	}
	return M{"tailscale": t.snapshot()}, nil
}
func tailState(st *ipnstate.Status, allow, serving bool) M {
	state := map[string]string{"Running": "running", "NeedsLogin": "needs_login", "NeedsMachineAuth": "needs_machine_approval"}[st.BackendState]
	info := M{"state": first(state, "starting"), "allow_tailnet_members": allow, "https": M{"state": "pending"}}
	if st.AuthURL != "" {
		info["auth_url"] = st.AuthURL
	}
	if st.CurrentTailnet != nil {
		info["tailnet_name"] = st.CurrentTailnet.Name
	}
	if st.Self != nil {
		name := strings.TrimSuffix(st.Self.DNSName, ".")
		info["dns_name"] = name
		if user, ok := st.User[st.Self.UserID]; ok {
			info["account"] = M{"login_name": user.LoginName}
		}
		if st.Self.Tags != nil {
			info["tags"] = st.Self.Tags.AsSlice()
		}
	}
	if serving && state == "running" && len(st.CertDomains) > 0 {
		info["https"] = M{"state": "available", "url": "https://" + st.CertDomains[0]}
	}
	return info
}

func (d *Server) watchNode(ctx context.Context, node *tsnet.Server, client *local.Client) {
	var srv *http.Server
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	defer func() {
		if srv != nil {
			srv.Close()
		}
	}()
	failed := make(chan error, 1)
	t := &d.tail
	for {
		child, cancel := context.WithTimeout(ctx, 3*time.Second)
		st, e := client.StatusWithoutPeers(child)
		cancel()
		if ctx.Err() != nil {
			return
		}
		t.mu.Lock()
		allow := t.allow
		t.mu.Unlock()
		info := M{"state": "starting", "allow_tailnet_members": allow}
		if e == nil {
			if srv == nil && st.BackendState == "Running" && len(st.CertDomains) > 0 {
				ln, err := node.Listen("tcp", ":443")
				if err == nil {
					srv = &http.Server{ReadHeaderTimeout: 5 * time.Second, TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12, GetCertificate: client.GetCertificate},
						Handler: d.tailHandler(ctx, client)}
					go func(s *http.Server) { failed <- s.ServeTLS(ln, "", "") }(srv)
				} else {
					e = err
				}
			}
			info = tailState(st, allow, srv != nil)
		}
		if e != nil {
			info["error"] = e.Error()
		}
		t.mu.Lock()
		if t.node == node {
			t.status = info
		}
		t.mu.Unlock()
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		case <-failed:
			srv = nil
		}
	}
}

func (d *Server) mux() *http.ServeMux {
	mux := http.NewServeMux()
	mux.HandleFunc("/api/control", d.control)
	mux.HandleFunc("/api/data", d.data)
	return mux
}
func sameOwner(st *ipnstate.Status, source *tailcfg.Node) bool {
	return st != nil && st.Self != nil && st.Self.UserID != 0 && source != nil && !source.IsTagged() && source.User == st.Self.UserID && (st.Self.Tags == nil || st.Self.Tags.Len() == 0)
}
func (d *Server) tailHandler(life context.Context, client *local.Client) http.Handler {
	mux := d.mux()
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reject := func() { http.Error(w, "access denied", http.StatusForbidden) }
		if r.Header.Get("Origin") != "" || life.Err() != nil {
			reject()
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
		defer cancel()
		who, e := client.WhoIs(ctx, r.RemoteAddr)
		if e != nil || who.Node == nil || who.Node.StableID == "" {
			reject()
			return
		}
		identity := "ts:" + string(who.Node.StableID)
		if r.URL.Path == "/api/pair" {
			d.pairRequest(w, r, identity)
			return
		}
		d.tail.mu.Lock()
		allow := d.tail.allow
		d.tail.mu.Unlock()
		if !allow {
			st, e := client.StatusWithoutPeers(ctx)
			allow = e == nil && sameOwner(st, who.Node)
		}
		valid, release, ok := d.authorization(life, identity, allow)
		if !ok {
			reject()
			return
		}
		defer release()
		principal := &transportPeer{principal: identity, ctx: valid}
		mux.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), remoteContext{}, principal)))
	})
}
