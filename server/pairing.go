package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"math/big"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"
)

// Pairing grants a specific authenticated tailnet node access to the shell.
// The link permits a request only. Tokens are never persisted, and the owner
// must compare the code on the two devices and confirm on the local server.
type pairedNode struct {
	ID       string    `json:"id"`
	Name     string    `json:"name"`
	PairedAt time.Time `json:"paired_at"`
	ctx      context.Context
	cancel   context.CancelFunc
}
type pairingState struct {
	token   [32]byte
	until   time.Time
	pending M
	devices []*pairedNode
}

func (p *pairingState) load() error {
	data, e := os.ReadFile(filepath.Join(stateDir(), "paired.json"))
	if os.IsNotExist(e) {
		return nil
	}
	if e != nil {
		return e
	}
	return json.Unmarshal(data, &p.devices)
}
func (p *pairingState) store(devices []*pairedNode) error {
	path := filepath.Join(stateDir(), "paired.json")
	if e := os.WriteFile(path+".tmp", encoded(devices), 0600); e != nil {
		return e
	}
	if e := os.Rename(path+".tmp", path); e != nil {
		return e
	}
	p.devices = devices
	return nil
}
func (p *pairingState) close() {
	p.token = [32]byte{}
	p.until = time.Time{}
	p.pending = nil
}
func (p *pairingState) device(id string) *pairedNode {
	for _, node := range p.devices {
		if node.ID == id {
			return node
		}
	}
	return nil
}
func (d *Server) pairStatus() M {
	p := &d.pair
	if !p.until.IsZero() && time.Now().After(p.until) {
		p.close()
	}
	result := M{"state": "off"}
	if p.pending != nil {
		result["request"] = p.pending
	}
	if !p.until.IsZero() {
		result["open_until"] = p.until
	}
	if !p.until.IsZero() || len(p.devices) > 0 {
		result["state"] = "starting"
		if str(obj(d.tail.snapshot(), "https"), "url") != "" {
			result["state"] = "on"
		}
	}
	devices := []M{}
	for _, node := range p.devices {
		connected := false
		for _, peer := range d.peers {
			if peer.principal() == node.ID {
				connected = true
				break
			}
		}
		devices = append(devices, M{"id": node.ID, "name": node.Name, "paired_at": node.PairedAt, "connected": connected})
	}
	result["devices"] = devices
	return result
}
func cleanLabel(v string) string {
	var out strings.Builder
	for _, r := range strings.TrimSpace(v) {
		if !unicode.IsControl(r) {
			if out.Len()+len(string(r)) > 64 {
				break
			}
			out.WriteRune(r)
		}
	}
	return out.String()
}
func (d *Server) pairCommand(peer *Peer, method string, a M) (any, error) {
	if peer.remote != nil {
		return nil, fmt.Errorf("manage paired devices locally")
	}
	id := str(a, "device_id")
	p := &d.pair
	d.pairStatus()
	result := M{}
	switch method {
	case "server.pairing.open":
		if p.pending != nil {
			return nil, &requestError{"conflict", "review the pending device before creating another pairing code", 409}
		}
		addr := str(obj(d.tail.snapshot(), "https"), "url")
		if addr == "" {
			return nil, fmt.Errorf("Saurus pairing requires an active Tailscale HTTPS address")
		}
		token := newToken()
		p.token = sha256.Sum256([]byte(token))
		p.pending = nil
		p.until = time.Now().UTC().Add(5 * time.Minute)
		host, _ := os.Hostname()
		q := url.Values{"a": {addr}, "n": {first(cleanLabel(str(a, "name")), host)}, "t": {token}}
		result["link"] = "saurus://pair?" + q.Encode()
	case "server.pairing.close":
		p.close()
	case "server.pairing.reject", "server.pairing.confirm":
		if id == "" || str(p.pending, "device_id") != id {
			return nil, fmt.Errorf("no matching pending request")
		}
		if method == "server.pairing.reject" {
			p.pending = nil
			break
		}
		n := &pairedNode{ID: id, Name: str(p.pending, "name"), PairedAt: time.Now().UTC()}
		if e := p.store(append(slices.Clone(p.devices), n)); e != nil {
			return nil, e
		}
		p.close()
	case "server.pairing.remove":
		node := p.device(id)
		if node == nil {
			return nil, fmt.Errorf("unknown device")
		}
		if e := p.store(remove(slices.Clone(p.devices), node)); e != nil {
			return nil, e
		}
		if node.cancel != nil {
			node.cancel()
		}
	default:
		return nil, fmt.Errorf("unknown pairing command")
	}
	result["pairing"] = d.pairStatus()
	return result, nil
}
func (d *Server) pairRequest(w http.ResponseWriter, r *http.Request, id string) {
	w.Header().Set("Cache-Control", "no-store")
	deny := func() { http.Error(w, "pairing unavailable", 403) }
	if r.Method != "POST" || r.Header.Get("Content-Type") != "application/json" || id == "" {
		deny()
		return
	}
	var request M
	if e := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048)).Decode(&request); e != nil {
		deny()
		return
	}
	d.Lock()
	defer d.Unlock()
	p := &d.pair
	digest := sha256.Sum256([]byte(str(request, "token")))
	if time.Now().After(p.until) || subtle.ConstantTimeCompare(digest[:], p.token[:]) != 1 || p.device(id) != nil {
		deny()
		return
	}
	if p.pending != nil && str(p.pending, "device_id") != id {
		http.Error(w, "a request is pending", 409)
		return
	}
	if p.pending == nil {
		n, e := rand.Int(rand.Reader, big.NewInt(1000000))
		if e != nil {
			deny()
			return
		}
		p.pending = M{"device_id": id, "code": fmt.Sprintf("%06d", n), "name": first(cleanLabel(str(request, "name")), "Device"), "requested_at": time.Now().UTC()}
	}
	w.Header().Set("Content-Type", "application/json")
	w.Write(encoded(M{"code": p.pending["code"], "device_id": id}))
}
func (d *Server) authorization(life context.Context, id string, owner bool) (context.Context, func(), bool) {
	if owner {
		return life, func() {}, true
	}
	d.Lock()
	defer d.Unlock()
	node := d.pair.device(id)
	if node == nil {
		return nil, nil, false
	}
	if node.ctx == nil {
		node.ctx, node.cancel = context.WithCancel(context.Background())
	}
	ctx, stop := context.WithCancel(life)
	release := context.AfterFunc(node.ctx, stop)
	return ctx, func() { release(); stop() }, true
}

func pairingClient(ctx context.Context, link, name string) (M, error) {
	u, e := url.Parse(link)
	if e != nil || u.Scheme != "saurus" || u.Host != "pair" {
		return nil, fmt.Errorf("invalid Saurus pairing link")
	}
	q := u.Query()
	addr, e := validateEndpoint(q.Get("a"))
	if e != nil || q.Get("t") == "" {
		return nil, fmt.Errorf("invalid pairing address or token")
	}
	req, e := http.NewRequestWithContext(ctx, "POST", addr+"/api/pair", bytes.NewReader(encoded(M{"name": name, "token": q.Get("t")})))
	if e != nil {
		return nil, e
	}
	req.Header.Set("Content-Type", "application/json")
	client := http.Client{Transport: &http.Transport{DialContext: dialHost, DisableKeepAlives: true}, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	response, e := client.Do(req)
	if e != nil {
		return nil, e
	}
	defer response.Body.Close()
	if response.StatusCode != 200 {
		return nil, fmt.Errorf("pairing request failed (%d)", response.StatusCode)
	}
	var v M
	if e := json.NewDecoder(response.Body).Decode(&v); e != nil {
		return nil, e
	}
	return M{"code": v["code"], "address": addr, "label": cleanLabel(q.Get("n"))}, nil
}
