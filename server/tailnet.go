package main

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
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
	mu         sync.Mutex
	commands   sync.Mutex
	node       *tsnet.Server
	client     *local.Client
	host       string
	allow      bool
	route      *tailRoute
	members    context.Context
	endMembers context.CancelFunc
	control    string
	cancel     context.CancelFunc
	status     M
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
	result := maps.Clone(t.status)
	result["allow_tailnet_members"] = t.allow
	if t.route != nil {
		result["outbound"] = true
	}
	if t.control != "" {
		result["control_url"] = t.control
	}
	return result
}
func (t *tailService) shutdown(logout bool) error {
	t.mu.Lock()
	node, c, stop := t.node, t.client, t.cancel
	t.configureRoutes(false, false)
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

// Rex publishes its tailnet URL as HTTPS. Preserve SSH aliases, explicit
// schemes and user@machine even when the destination has a tailnet name.
func normalizeHostEndpoint(v string) string {
	if strings.Contains(v, "://") || strings.Contains(v, "@") {
		return v
	}
	u, err := url.Parse("https://" + v)
	if err == nil && strings.HasSuffix(strings.ToLower(u.Hostname()), ".ts.net") && eligibleHost(u.Hostname()) {
		if addr, err := validateEndpoint("https://" + v); err == nil {
			return addr
		}
	}
	return v
}

func validateEndpoint(v string) (string, error) {
	u, e := url.Parse(v)
	if e != nil || u.Scheme != "https" || u.Hostname() == "" || strings.HasSuffix(u.Host, ":") || u.User != nil || strings.ContainsAny(v, "?#") || u.Path != "" && u.Path != "/" {
		return "", fmt.Errorf("expected an https://host address without credentials, query or path")
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return "", fmt.Errorf("invalid endpoint port")
		}
	}
	u.Path, u.RawPath = "", ""
	return u.String(), nil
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
	case "saurus.tailnet.policy":
		// A switch in Settings updates exactly one policy on a running node.
		// Do not restart a disabled node or reapply a stale access grant.
		if node == nil || str(p, "instance_id") != d.instance {
			return nil, &requestError{"conflict", "refresh the server status before changing Tailscale settings", 409}
		}
		key := str(p, "field")
		value, ok := p["value"].(bool)
		if !ok || (key != "outbound" && key != "allow_tailnet_members") {
			return nil, badRequest("expected one Tailscale policy switch")
		}
		t.mu.Lock()
		if key == "outbound" {
			t.configureRoutes(t.allow, value)
		} else {
			t.configureRoutes(value, t.route != nil)
		}
		t.mu.Unlock()
	case "logout", "disable":
		if err := t.shutdown(action == "logout"); err != nil {
			return nil, err
		}
	case "enable":
		for _, key := range []string{"allow_tailnet_members", "outbound"} {
			if _, ok := p[key].(bool); !ok && p[key] != nil {
				return nil, badRequest(key + " must be a boolean")
			}
		}
		allow, outbound := flag(p, "allow_tailnet_members", false), flag(p, "outbound", false)
		if node != nil {
			t.mu.Lock()
			t.configureRoutes(allow, outbound)
			t.mu.Unlock()
			break
		}
		host = first(str(p, "hostname"), host, d.opts.tail.hostname, "saurus")
		if !hostPattern.MatchString(host) {
			return nil, fmt.Errorf("expected a single DNS label")
		}
		control := first(str(p, "control_url"), d.opts.tail.control)
		if control != "" {
			normalized, e := validateEndpoint(control)
			if e != nil {
				return nil, e
			}
			control = normalized
		}
		tags := []string{}
		for _, v := range list(p, "advertise_tags") {
			tag, ok := v.(string)
			if !ok || !strings.HasPrefix(tag, "tag:") || !hostPattern.MatchString(strings.TrimPrefix(tag, "tag:")) {
				return nil, fmt.Errorf("expected tag:NAME")
			}
			tags = append(tags, tag)
		}
		if len(tags) > 0 && !allow {
			return nil, badRequest("tagged devices require allow_tailnet_members")
		}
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
		t.node, t.client, t.cancel, t.host, t.control = node, client, stop, host, control
		t.configureRoutes(allow, outbound)
		t.status = M{"state": "starting", "allow_tailnet_members": allow, "https": M{"state": "pending"}}
		t.mu.Unlock()
		go d.watchNode(life, node, client)
	case "login":
		if c == nil {
			return nil, &requestError{"conflict", "enable Tailscale before requesting a sign-in link", 409}
		}
		if e := c.StartLoginInteractive(ctx); e != nil {
			return nil, e
		}
	case "rename":
		if c == nil {
			return nil, &requestError{"conflict", "enable Tailscale before renaming it", 409}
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
	for _, path := range []string{"/api/help", "/llms.txt", "/llms.html"} {
		mux.HandleFunc("GET "+path, d.serveHelp)
	}
	return mux
}
func sameOwner(st *ipnstate.Status, source *tailcfg.Node) bool {
	return st != nil && st.Self != nil && st.Self.UserID != 0 && source != nil && !source.IsTagged() && source.User == st.Self.UserID && (st.Self.Tags == nil || st.Self.Tags.Len() == 0)
}
func (d *Server) tailHandler(life context.Context, client *local.Client) http.Handler {
	mux := d.mux()
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reject := func() { http.Error(w, "access denied", http.StatusForbidden) }
		if !d.checkOrigin(r) || life.Err() != nil {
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
		st, err := client.StatusWithoutPeers(ctx)
		owner := err == nil && sameOwner(st, who.Node)
		d.tail.mu.Lock()
		members := d.tail.members
		d.tail.mu.Unlock()
		requestLife := life
		if !owner && members != nil {
			linked, stop := context.WithCancel(life)
			defer stop()
			defer context.AfterFunc(members, stop)()
			requestLife = linked
		}
		valid, release, ok := d.authorization(requestLife, identity, owner || members != nil)
		if !ok {
			reject()
			return
		}
		defer release()
		if valid.Err() != nil || (!owner && members != nil && members.Err() != nil) {
			reject()
			return
		}
		principal := &transportPeer{principal: identity, ctx: valid}
		mux.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), remoteContext{}, principal)))
	})
}
