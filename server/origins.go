package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"golang.org/x/net/publicsuffix"
)

// Browser policy is an additional check on control and data WebSockets.
// It does not create a listener or replace transport authentication.
type webOrigins struct {
	active []string // immutable after startup
	saved  []string // protected by the server lock
}

const originFlag = "--websocket-origin-pattern"
const maxOrigins = 128

func normalizeOrigin(raw string, pattern bool) (string, error) {
	invalid := fmt.Errorf("use an HTTPS origin or an HTTP loopback origin without a path, e.g. https://app.example.com")
	if raw == "" || len(raw) > 512 || strings.ContainsAny(raw, "\\,?#% \r\n\t") {
		return "", invalid
	}
	u, e := url.Parse(strings.ToLower(raw))
	if e != nil || u.User != nil || u.Opaque != "" || u.Host == "" || strings.HasSuffix(u.Host, ":") || u.Path != "" && (!pattern || u.Path != "/") {
		return "", invalid
	}
	host := u.Hostname()
	wildcard := strings.HasPrefix(host, "*.")
	base := strings.TrimPrefix(host, "*.")
	ip, ipe := netip.ParseAddr(base)
	if len(base) > 253 || base == "" {
		return "", invalid
	}
	if wildcard {
		if !pattern || ipe == nil || base == "localhost" {
			return "", invalid
		}
		if _, e := publicsuffix.EffectiveTLDPlusOne(base); e != nil {
			return "", fmt.Errorf("a wildcard must be below a registrable domain")
		}
	}
	if ipe == nil {
		host = ip.String()
		if ip.Is6() {
			host = "[" + host + "]"
		}
	} else {
		for _, part := range strings.Split(base, ".") {
			if !hostPattern.MatchString(part) {
				return "", invalid
			}
		}
		if strings.ContainsAny(u.Host, "[]") {
			return "", invalid
		}
	}
	if u.Scheme != "https" && !(u.Scheme == "http" && (host == "localhost" || ip.IsLoopback())) {
		return "", invalid
	}
	if port := u.Port(); port != "" {
		n, err := strconv.ParseUint(port, 10, 16)
		if err != nil || n == 0 {
			return "", invalid
		}
		if !(u.Scheme == "https" && n == 443 || u.Scheme == "http" && n == 80) {
			host += fmt.Sprintf(":%d", n)
		}
	}
	return u.Scheme + "://" + host, nil
}

func normalizePatterns(names []string) ([]string, error) {
	if len(names) > maxOrigins {
		return nil, fmt.Errorf("too many WebSocket origins")
	}
	out := make([]string, 0, len(names))
	for _, value := range names {
		normal, e := normalizeOrigin(value, true)
		if e != nil {
			return nil, e
		}
		if !slices.Contains(out, normal) {
			out = append(out, normal)
		}
	}
	return out, nil
}

func (web *webOrigins) load(flags []string) error {
	data, e := os.ReadFile(filepath.Join(stateDir(), "web-origins.json"))
	if e != nil && !os.IsNotExist(e) {
		return e
	}
	var saved []string
	if e == nil {
		if e = json.Unmarshal(data, &saved); e != nil {
			return e
		}
	}
	web.saved, e = normalizePatterns(saved)
	if e != nil {
		return e
	}
	web.active, e = normalizePatterns(append(slices.Clone(web.saved), flags...))
	return e
}

func (d *Server) checkOrigin(r *http.Request) bool {
	headers := r.Header.Values("Origin")
	if len(headers) == 0 {
		return true
	}
	if len(headers) != 1 || (r.URL.Path != "/api/control" && r.URL.Path != "/api/data") {
		return false
	}
	value, e := normalizeOrigin(headers[0], false)
	if e != nil {
		return false
	}
	if slices.Contains(d.web.active, value) {
		return true
	}
	// Only match one DNS label. Never match the parent or a suffix lookalike.
	scheme, host, _ := strings.Cut(value, "://")
	_, rest, ok := strings.Cut(host, ".")
	return ok && slices.Contains(d.web.active, scheme+"://*."+rest)
}

func (d *Server) originStatus() M {
	pending, _ := normalizePatterns(append(slices.Clone(d.web.saved), d.opts.origins...))
	return M{"configured": append([]string{}, d.web.saved...), "flags": append([]string{}, d.opts.origins...), "active": append([]string{}, d.web.active...), "restart_required": !slices.Equal(pending, d.web.active)}
}

// Calls come from the owner's Unix socket. Edit one entry at a time so two
// windows opened at once cannot overwrite one another's changes.
func (d *Server) changeOrigin(peer *Peer, p M) (M, error) {
	if peer.remote != nil || peer.local == nil {
		return nil, fmt.Errorf("edit web client origins locally")
	}
	if str(p, "instance_id") != d.instance {
		return nil, fmt.Errorf("the server changed, reopen settings")
	}
	value, e := normalizeOrigin(str(p, "pattern"), true)
	if e != nil {
		return nil, badRequest(e.Error())
	}
	saved := slices.Clone(d.web.saved)
	switch str(p, "operation") {
	case "add":
		if !slices.Contains(saved, value) {
			saved = append(saved, value)
		}
	case "remove":
		saved = slices.DeleteFunc(saved, func(s string) bool { return s == value })
	default:
		return nil, badRequest("expected add or remove")
	}
	if len(saved)+len(d.opts.origins) > maxOrigins {
		return nil, badRequest("too many WebSocket origins")
	}
	f, e := os.CreateTemp(stateDir(), ".web-origins-*")
	if e != nil {
		return nil, e
	}
	defer os.Remove(f.Name())
	if e = json.NewEncoder(f).Encode(saved); e != nil {
		f.Close()
		return nil, e
	}
	if e = f.Close(); e != nil {
		return nil, e
	}
	if e = os.Rename(f.Name(), filepath.Join(stateDir(), "web-origins.json")); e != nil {
		return nil, e
	}
	d.web.saved = saved
	return d.originStatus(), nil
}
