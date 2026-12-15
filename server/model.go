package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
)

type M = map[string]any

func id(kind string) string    { return kind + ":" + uuid.NewString() }
func str(m M, k string) string { v, _ := m[k].(string); return v }
func obj(m M, k string) M {
	v, _ := m[k].(M)
	if v == nil {
		return M{}
	}
	return v
}
func list(m M, k string) []any { v, _ := m[k].([]any); return v }
func flag(m M, k string, def bool) bool {
	v, ok := m[k].(bool)
	if !ok {
		return def
	}
	return v
}
func num(m M, k string, def float64) float64 {
	v, ok := m[k].(float64)
	if !ok {
		return def
	}
	return v
}
func first(xs ...string) string {
	for _, x := range xs {
		if x != "" {
			return x
		}
	}
	return ""
}
func encoded(v any) []byte {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}
func clamp(x, a, b float64) float64 { return math.Min(math.Max(x, a), b) }
func remove[T comparable](xs []T, v T) []T {
	return slices.DeleteFunc(xs, func(x T) bool { return x == v })
}
func move[T comparable](xs []T, x T, idx int) []T {
	xs = remove(xs, x)
	return slices.Insert(xs, max(0, min(len(xs), idx)), x)
}

type Rect [4]float64
type Node struct {
	ID        string  `json:"split_id,omitempty"`
	Block     string  `json:"block_id,omitempty"`
	Direction string  `json:"direction,omitempty"`
	Ratio     float64 `json:"ratio,omitempty"`
	Before    *Node   `json:"before,omitempty"`
	After     *Node   `json:"after,omitempty"`
	Rect      Rect    `json:"rect"`
}

func (n *Node) arrange(r Rect) {
	n.Rect = r
	if n.Block != "" {
		return
	}
	a, b := r, r
	i := 0
	if n.Direction == "vertical" {
		i = 1
	}
	a[i+2] *= n.Ratio
	b[i] += a[i+2]
	b[i+2] -= a[i+2]
	n.Before.arrange(a)
	n.After.arrange(b)
}
func (n *Node) find(key string) *Node {
	if n == nil || key == "" {
		return nil
	}
	if n.Block == key || n.ID == key {
		return n
	}
	if v := n.Before.find(key); v != nil {
		return v
	}
	return n.After.find(key)
}
func (n *Node) leaves() []string {
	if n == nil {
		return nil
	}
	if n.Block != "" {
		return []string{n.Block}
	}
	return append(n.Before.leaves(), n.After.leaves()...)
}
func (n *Node) cut(key string) *Node {
	if n == nil || n.Block == key {
		return nil
	}
	if n.Block != "" {
		return n
	}
	n.Before = n.Before.cut(key)
	n.After = n.After.cut(key)
	if n.Before == nil {
		return n.After
	}
	if n.After == nil {
		return n.Before
	}
	return n
}
func (n *Node) split(o M, newNode *Node) {
	old := *n
	a, b := &old, newNode
	if str(o, "side") == "before" {
		a, b = b, a
	}
	*n = Node{ID: id("split"), Direction: first(str(o, "direction"), "horizontal"), Ratio: clamp(num(o, "ratio", .5), .05, .95), Before: a, After: b}
}

type Layer struct {
	ID        string   `json:"layer_id"`
	Kind      string   `json:"kind"`
	Bounds    Rect     `json:"bounds"`
	Root      *Node    `json:"layout"`
	Blocks    []*Block `json:"blocks"`
	Minimized bool     `json:"minimized"`
}
type Window struct {
	ID     string   `json:"window_id"`
	Label  string   `json:"label"`
	Focus  string   `json:"focused_block_id"`
	Zoom   string   `json:"zoomed_block_id,omitempty"`
	Layers []*Layer `json:"layers"`
}

func (w *Window) keys() []string {
	var ids []string
	for _, l := range w.Layers {
		ids = append(ids, l.Root.leaves()...)
	}
	return ids
}
func (w *Window) layer(key string) *Layer {
	for _, l := range w.Layers {
		if l.ID == key || l.Root.find(key) != nil {
			return l
		}
	}
	return nil
}
func (w *Window) nearest(key, dir string) string {
	l := w.layer(key)
	if l == nil {
		return ""
	}
	r := l.Root.find(key).Rect
	best := math.Inf(1)
	target := ""
	i := 0
	if dir == "up" || dir == "down" {
		i = 1
	}
	for _, k := range l.Root.leaves() {
		q := l.Root.find(k).Rect
		d := q[i] - r[i] - r[i+2]
		if dir == "up" || dir == "left" {
			d = r[i] - q[i] - q[i+2]
		}
		if d < -0.0001 {
			continue
		}
		j := 1 - i
		score := d + math.Abs(q[j]+q[j+2]/2-r[j]-r[j+2]/2)
		if score < best {
			best = score
			target = k
		}
	}
	return target
}

type Session struct {
	Detached []*Block  `json:"detached,omitempty"`
	ID       string    `json:"session_id"`
	Label    string    `json:"label"`
	Active   string    `json:"active_window_id,omitempty"`
	Windows  []*Window `json:"windows"`
	Revision int       `json:"revision"`
}

func (s *Session) window(key string) *Window {
	for _, w := range s.Windows {
		if w.ID == key || w.layer(key) != nil {
			return w
		}
	}
	return nil
}

type State struct {
	Sessions []*Session `json:"sessions"`
	Active   string     `json:"active_session_id"`
	Hosts    []M        `json:"hosts"`
	HostID   string     `json:"host_id"`
}
type Server struct {
	opts     serverOptions
	pair     pairingState
	tail     tailService
	instance string
	started  time.Time
	scripts  map[*Runtime]bool
	receipts []receipt
	tickets  map[string]ticket
	sync.Mutex
	State
	blocks      map[string]*Block
	peers       map[string]*Peer
	seq         uint64
	config      *Runtime
	configError string
	history     []string
	forward     []string
	undo        []undoItem
	wake        chan struct{}
	exits       []exitRecord
	changed     chan struct{}
	stop        chan struct{}
	stopping    bool
	prompts     map[string]chan M
}
type undoItem struct {
	token        string
	layer        *Layer
	sessionIndex int
	session      *Session
	window       *Window
	index        int
	block        string
	anchor       string
	opts         M
}

func (d *Server) session(key string) *Session {
	for _, s := range d.Sessions {
		if s.ID == key || s.window(key) != nil || s.detached(key) != nil {
			return s
		}
	}
	return nil
}
func (d *Server) tidy() {
	for _, s := range d.Sessions {
		for _, w := range s.Windows {
			for _, l := range w.Layers {
				l.Blocks = nil
				l.Root.arrange(Rect{0, 0, 1, 1})
				for _, k := range l.Root.leaves() {
					b := d.blocks[k]
					b.Session = s.ID
					b.Window = w.ID
					b.Layer = l.ID
					b.Placement = "placed"
					l.Blocks = append(l.Blocks, b)
				}
			}
			if w.layer(w.Focus) == nil {
				w.Focus = w.keys()[0]
			}
			if w.layer(w.Zoom) == nil {
				w.Zoom = ""
			}
		}
		if s.window(s.Active) == nil {
			s.Active = ""
			if len(s.Windows) > 0 {
				s.Active = s.Windows[0].ID
			}
		}
	}
	if d.session(d.Active) == nil {
		d.Active = ""
		if len(d.Sessions) > 0 {
			d.Active = d.Sessions[0].ID
		}
	}
}
func (d *Server) focus(s *Session, w *Window, k string) {
	if l := w.layer(k); l != nil {
		if d.Active != "" {
			if prev := d.session(d.Active); prev != nil {
				if win := prev.window(prev.Active); win != nil && win.Focus != k {
					d.forward = nil
					d.history = append(d.history, win.Focus)
					if len(d.history) > 200 {
						d.history = d.history[1:]
					}
				}
			}
		}
		l.Minimized = false
		d.Active = s.ID
		s.Active = w.ID
		w.Focus = k
		if w.Zoom != "" {
			w.Zoom = k
		}
	}
}
func (d *Server) layout(layout M, cwd string, depth int) (*Node, error) {
	if depth > 16 {
		return nil, fmt.Errorf("layout is too deep")
	}
	if _, ok := layout["split"]; ok {
		split := obj(layout, "split")
		a, e := d.layout(obj(split, "before"), cwd, depth+1)
		if e != nil {
			return nil, e
		}
		b, e := d.layout(obj(split, "after"), cwd, depth+1)
		if e != nil {
			d.discard(a.leaves())
			return nil, e
		}
		split["side"] = "after"
		a.split(split, b)
		return a, nil
	}
	spec := obj(layout, "block")
	if str(spec, "flavor") == onboarding+".onboarding" {
		b := &Block{ID: id("block"), Host: d.HostID, Creator: onboarding, Flavor: onboarding + ".onboarding", Program: "Welcome", Label: first(str(spec, "label"), "Welcome"), Generation: 1}
		d.blocks[b.ID] = b
		return &Node{Block: b.ID}, nil
	}
	if flavor := str(spec, "flavor"); flavor != "" && flavor != terminal+".shell" {
		return nil, fmt.Errorf("unknown block flavor %q", flavor)
	}
	options := obj(spec, "options")
	b := &Block{ID: id("block"), Label: str(spec, "label"), Creator: terminal, Flavor: terminal + ".shell", Host: d.HostID, Cwd: first(str(options, "cwd"), cwd, home()), Cols: 100, Rows: 30}
	if err := d.spawn(b, options); err != nil {
		return nil, err
	}
	d.blocks[b.ID] = b
	return &Node{Block: b.ID}, nil
}
func layer(root *Node, floating bool) *Layer {
	l := &Layer{ID: id("layer"), Root: root, Kind: "tiled", Bounds: Rect{0, 0, 1, 1}}
	if floating {
		l.Kind = "floating"
		l.Bounds = Rect{.16, .14, .68, .68}
	}
	return l
}
func (d *Server) newWindow(s *Session, p M, cwd string) (*Window, error) {
	if err := capacity("windows", d.opts.maxWindows, len(s.Windows), 1); err != nil {
		return nil, err
	}
	if err := d.allowLayout(0, obj(p, "layout")); err != nil {
		return nil, err
	}
	root, e := d.layout(obj(p, "layout"), cwd, 0)
	if e != nil {
		return nil, e
	}
	w := &Window{ID: id("window"), Label: str(p, "window_label"), Focus: root.leaves()[0], Layers: []*Layer{layer(root, false)}}
	s.Windows = append(s.Windows, w)
	if s.Active == "" || flag(p, "focus", true) {
		s.Active = w.ID
	}
	return w, nil
}
func (d *Server) discard(keys []string) {
	for _, k := range keys {
		if b := d.blocks[k]; b != nil {
			b.kill()
			delete(d.blocks, k)
		}
	}
}
func (d *Server) closeWindow(s *Session, w *Window, undo bool, keep ...bool) {
	if undo {
		d.remember(undoItem{session: s, window: w, index: slices.Index(s.Windows, w)})
	} else {
		d.discard(w.keys())
	}
	s.Windows = remove(s.Windows, w)
	if len(s.Windows) == 0 && len(s.Detached) == 0 && !(len(keep) > 0 && keep[0]) {
		d.Sessions = remove(d.Sessions, s)
	}
}
func (d *Server) closeBlock(s *Session, w *Window, k string, undo bool, keep ...bool) {
	if len(w.keys()) == 1 {
		d.closeWindow(s, w, undo, keep...)
		return
	}
	l := w.layer(k)
	u := undoItem{session: s, window: w, block: k, layer: l, index: slices.Index(w.Layers, l)}
	if undo {
		// Preserve the immediate split and the sibling subtree. Later edits can
		// change the hierarchy, so restoration falls back to a surviving leaf.
		for n := l.Root; n.Block == ""; {
			side, child, sibling := "before", n.Before, n.After
			if n.After.find(k) != nil {
				side, child, sibling = "after", n.After, n.Before
			}
			u.opts = M{"direction": n.Direction, "ratio": n.Ratio, "side": side, "id": n.ID, "sibling": sibling.ID}
			u.anchor = sibling.leaves()[0]
			n = child
		}
	}
	l.Root = l.Root.cut(k)
	if l.Root == nil {
		w.Layers = remove(w.Layers, l)
	}
	if undo {
		d.remember(u)
	} else {
		d.discard([]string{k})
	}
}
func (d *Server) remember(item undoItem) {
	item.token = id("undo")
	item.sessionIndex = slices.Index(d.Sessions, item.session)
	d.undo = append(d.undo, item)
	time.AfterFunc(30*time.Second, func() {
		d.Lock()
		defer d.Unlock()
		for i, u := range d.undo {
			if u.token == item.token {
				d.undo = slices.Delete(d.undo, i, i+1)
				if u.block != "" {
					d.discard([]string{u.block})
				} else if u.window != nil {
					d.discard(u.window.keys())
				} else {
					d.dropSession(u.session)
				}
				break
			}
		}
	})
}
func (d *Server) restoreClose() error {
	if len(d.undo) == 0 {
		return fmt.Errorf("nothing to reopen")
	}
	i := len(d.undo) - 1
	u := d.undo[i]
	d.undo = d.undo[:i]
	s, w := u.session, u.window
	if d.session(s.ID) == nil {
		d.Sessions = slices.Insert(d.Sessions, max(0, min(u.sessionIndex, len(d.Sessions))), s)
	}
	if w != nil {
		if u.block != "" {
			if s.window(w.ID) == nil { // a non-undoable close removed its parent
				if current := s.window(s.Active); current != nil {
					w = current
				} else {
					w.Layers = nil
					s.Windows = append(s.Windows, w)
				}
			}
			n := &Node{Block: u.block}
			if u.anchor == "" || len(w.Layers) == 0 {
				l := u.layer
				l.Root = n
				w.Layers = slices.Insert(w.Layers, min(u.index, len(w.Layers)), l)
			} else {
				l := w.layer(u.anchor)
				if l == nil {
					l = w.Layers[0]
				}
				a := l.Root.find(str(u.opts, "sibling"))
				if a == nil {
					a = l.Root.find(u.anchor)
				}
				if a == nil {
					a = l.Root
				}
				a.split(u.opts, n)
				a.ID = str(u.opts, "id")
			}
			w.Zoom = ""
			w.Focus = u.block
		} else {
			s.Windows = slices.Insert(s.Windows, min(u.index, len(s.Windows)), w)
		}
		s.Active = w.ID
	}
	d.Active = s.ID
	return nil
}
func home() string { h, _ := os.UserHomeDir(); return h }
func stateDir() string {
	return first(os.Getenv("SAURUS_HOME"), filepath.Join(home(), ".local", "state", "saurus"))
}
func configPath() string {
	return first(os.Getenv("SAURUS_CONFIG"), filepath.Join(first(os.Getenv("XDG_CONFIG_HOME"), filepath.Join(home(), ".config")), "saurus", "init.lua"))
}
func expand(s string) string {
	if s == "~" || strings.HasPrefix(s, "~/") {
		return home() + s[1:]
	}
	return s
}

type diskState struct {
	State
	Resume map[string]*Resume `json:"resume,omitempty"`
}

func (d *Server) save() error {
	if d.opts.noRestore {
		return nil
	}
	d.Lock()
	disk := diskState{d.State, map[string]*Resume{}}
	for _, s := range d.Sessions {
		for _, b := range s.allBlocks() {
			if b.resume != nil {
				disk.Resume[b.ID] = b.resume
			}
		}
	}
	// Do not persist ephemeral status text or command titles.
	data := encoded(disk)
	d.Unlock()
	var clean diskState
	if err := json.Unmarshal(data, &clean); err != nil {
		return err
	}
	for _, s := range clean.Sessions {
		s.Detached = slices.DeleteFunc(s.Detached, func(b *Block) bool { return b.Creator == files || b.Creator == tunnel })
		for _, b := range s.allBlocks() {
			b.Title = ""
			b.State = ""
			b.Message = ""
			b.PID = 0
			b.Progress = nil
			b.StatusTitle = ""
			b.StatusApp = ""
			b.RecordCount = 0
			b.Owner = ""
		}
	}
	data = encoded(clean)
	dest := filepath.Join(stateDir(), "state.json")
	if err := os.WriteFile(dest+".tmp", data, 0600); err != nil {
		return err
	}
	return os.Rename(dest+".tmp", dest)
}
func (d *Server) load() error {
	if d.opts.noRestore {
		return nil
	}
	buf, err := os.ReadFile(filepath.Join(stateDir(), "state.json"))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	var disk diskState
	if err = json.Unmarshal(buf, &disk); err != nil {
		return err
	}
	d.State = disk.State
	// Validate saved reports again against the current configuration, with plain shells as fallback.
	for _, s := range d.Sessions {
		for _, b := range s.allBlocks() {
			if b.Creator == onboarding {
				d.blocks[b.ID] = b
				continue
			}
			b.State = ""
			b.Message = ""
			b.Title = ""
			b.Exited = false
			b.Owner = ""
			if _, e := os.Stat(b.Cwd); e != nil {
				b.Cwd = home()
			}
			opt := M{}
			if d.configError == "" {
				opt = restoreOptions(disk.Resume[b.ID], obj(d.config.meta, "settings"))
			}
			cwd := b.Cwd
			if dir := str(opt, "cwd"); dir != "" {
				b.Cwd = dir
			}
			if e := d.spawn(b, opt); e != nil {
				b.Cwd = cwd
				if e := d.spawn(b, M{}); e != nil {
					return e
				}
			}
			d.blocks[b.ID] = b
		}
	}
	d.tidy()
	return nil
}
