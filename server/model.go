package main

import (
	"encoding/json"
	"fmt"
	"log/slog"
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

// The public block list follows creation order across placement changes.
// Sortable IDs also retain that order after a server restart.
func newBlockID() string { return "block:" + uuid.Must(uuid.NewV7()).String() }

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
	// The wire layout scales both extents independently. Subtracting
	// the first extent can round the adjacent edge into a different pane.
	b[i+2] *= 1 - n.Ratio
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
	root, _ := n.cutSplit(key)
	return root
}

// Removing a leaf collapses exactly its parent split, unless it was the root.
func (n *Node) cutSplit(key string) (*Node, string) {
	if n == nil || n.Block == key {
		return nil, ""
	}
	if n.Block != "" {
		return n, ""
	}
	var removed string
	n.Before, removed = n.Before.cutSplit(key)
	if n.Before == nil {
		return n.After, n.ID
	}
	if removed == "" {
		n.After, removed = n.After.cutSplit(key)
		if n.After == nil {
			return n.Before, n.ID
		}
	}
	return n, removed
}

func (n *Node) appendSplitIDs(ids []string) []string {
	if n == nil || n.Block != "" {
		return ids
	}
	ids = n.Before.appendSplitIDs(append(ids, n.ID))
	return n.After.appendSplitIDs(ids)
}
func validateSplitRatio(p M) error {
	if p["ratio"] != nil {
		if r := num(p, "ratio", -1); !(r >= 0 && r < 1) {
			return badRequest("invalid split ratio")
		}
	}
	return nil
}

func (n *Node) split(o M, newNode *Node) {
	old := *n
	a, b := &old, newNode
	if str(o, "side") == "before" {
		a, b = b, a
	}
	ratio := num(o, "ratio", .5)
	if ratio == 0 {
		ratio = .5
	}
	*n = Node{ID: id("split"), Direction: first(str(o, "direction"), "horizontal"), Ratio: ratio, Before: a, After: b}
}

type Layer struct {
	focusOrder []string
	lastUsed   uint64
	ID         string   `json:"layer_id"`
	Kind       string   `json:"kind"`
	Bounds     Rect     `json:"bounds"`
	Root       *Node    `json:"layout"`
	Blocks     []*Block `json:"blocks"`
	Minimized  bool     `json:"minimized"`
}
type Window struct {
	focusCounter  uint64
	recordedFocus string
	tiledID       string
	ID            string   `json:"window_id"`
	Label         string   `json:"label"`
	Focus         string   `json:"focused_block_id"`
	Zoom          string   `json:"zoomed_block_id,omitempty"`
	TiledZoom     string   `json:"tiled_zoomed_block_id,omitempty"`
	Layers        []*Layer `json:"layers"`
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

// Resolve relative navigation from the requesting desktop's pane, which
// need not belong to the server's active window.
func (w *Window) paneTarget(method, key, direction string, wrap bool) string {
	if method == "session.focus_direction" {
		l := w.layer(key)
		if l == nil || l.Minimized {
			return ""
		}
		leaf := l.Root.find(key)
		if leaf == nil || leaf.Block == "" {
			return ""
		}
		return w.directionalFocus(leaf, direction, wrap)
	}
	// A minimized pane remains addressable by ID, but cycling through
	// visible panes must never implicitly restore its window.
	var keys []string
	for _, l := range w.Layers {
		if !l.Minimized {
			keys = append(keys, l.Root.leaves()...)
		}
	}
	idx := slices.Index(keys, key)
	if idx < 0 {
		return ""
	}
	if method == "session.focus_previous_pane" {
		idx--
	} else {
		idx++
	}
	if !wrap && (idx < 0 || idx >= len(keys)) {
		return ""
	}
	return keys[(idx+len(keys))%len(keys)]
}

// Directional focus compares the origins of panes entirely beyond the
// requested edge. They need not share a border. On wrap, move the source
// one window width or height back and search in the same direction again.
// Keep swap's adjacent-edge search separate.
func (w *Window) directionalFocus(from *Node, direction string, wrap bool) string {
	axis := 0
	if direction == "up" || direction == "down" {
		axis = 1
	} else if direction != "left" && direction != "right" {
		return ""
	}
	forward := direction == "right" || direction == "down"
	origin := from.Rect
	distance := math.Inf(1)
	target := ""
	var visit func(*Node)
	visit = func(n *Node) {
		if n == nil || n == from {
			return
		}
		if n.Block == "" {
			visit(n.Before)
			visit(n.After)
			return
		}
		r := n.Rect
		if forward && r[axis] < origin[axis]+origin[axis+2] ||
			!forward && r[axis]+r[axis+2] > origin[axis] {
			return
		}
		x, y := r[0]-origin[0], r[1]-origin[1]
		// Equal distances prefer the later leaf in split order.
		if d := x*x + y*y; d <= distance {
			distance, target = d, n.Block
		}
	}
	search := func() {
		for _, l := range w.Layers {
			if !l.Minimized {
				visit(l.Root)
			}
		}
	}
	search()
	if target == "" && wrap {
		if forward {
			origin[axis]--
		} else {
			origin[axis]++
		}
		search()
	}
	return target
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
		// Only panes facing this edge are candidates. Keep layout order
		// when several leaves share the same border.
		if min(q[j]+q[j+2], r[j]+r[j+2]) <= max(q[j], r[j])+1e-10 {
			continue
		}
		if d < best-1e-10 {
			best = d
			target = k
		}
	}
	return target
}

type Session struct {
	viewers  []string  // attachment order, including clients in the recovery window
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

// Server is the daemon's whole state: sessions, blocks and connected peers.
//
// Locking. The embedded mutex guards State, blocks, peers and every other
// field below it, and also the fields of each Block, Session and Peer the
// server owns. It is not reentrant.
//
//   - Server.call takes the lock and runs Server.request under it, so a
//     request handler and everything it calls must not lock again.
//   - Goroutines that start elsewhere (PTY readers, timers, plugin and
//     tailnet callbacks, the Lua runtime) take the lock themselves before
//     they touch that state.
//   - A method that expects the lock to be held says so in its comment, or
//     has a name ending in Locked. When adding one, do the same.
//   - Unlock with defer whenever the locked section calls anything that can
//     panic or return early. A lock left held stops every pane.
//   - Do not block on the network, a child process or another peer while
//     holding the lock. Collect what is needed, unlock, then wait.
//
// pluginMu serializes plugin reconfiguration with disk snapshots (see
// plugins.go). Lock order is pluginMu first, then the server lock; never
// take pluginMu while holding the server lock. The plugins map itself is
// read and written under the server lock.
type Server struct {
	agents         agentDirectory
	rexdTempLink   string
	automation     rexdManager
	deviceBackend  audioBackend
	audioDevices   map[bool]*audioPipe
	pluginMu       sync.Mutex
	plugins        map[string]*hostedPlugin
	opts           serverOptions
	book           hostBook
	web            webOrigins
	pair           pairingState
	tail           tailService
	instance       string
	started        time.Time
	scripts        map[*Runtime]bool
	receipts       []receipt
	tickets        map[string]ticket
	liveBytes      map[[32]byte]byteEndpoint
	pausedRelays   int
	liveDisplays   map[[32]byte]*displayWriter
	pausedDisplays map[[32]byte]*pausedDisplay
	endedStreams   []endedStream
	sync.Mutex
	State
	blocks       map[string]*Block
	peers        map[string]*Peer
	lost         map[string]*lostClient
	seq          uint64
	batchDesktop bool
	config       *Runtime
	configError  string
	history      map[string]*focusHistory
	undo         []undoItem
	wake         chan struct{}
	exits        []exitRecord
	changed      chan struct{}
	idleDeadline time.Time
	stop         chan struct{}
	stopping     bool
}
type undoItem struct {
	owner        string
	timer        *time.Timer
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
		if s.Label == "" {
			s.Label = defaultSessionName(s.ID)
		}
		// Resolve the final selection before notifying any terminal or plugin.
		if s.window(s.Active) == nil {
			s.Active = ""
			if len(s.Windows) > 0 {
				s.Active = s.Windows[0].ID
			}
		}
		for _, w := range s.Windows {
			if w.Label == "" {
				w.Label = defaultLabel("Window", w.ID)
			}
			// Empty tiles do not participate in focus, close or undo. Keep
			// the public layer identity when its last block floats or moves.
			if len(w.Layers) > 0 && w.Layers[0].Kind == "tiled" {
				w.tiledID = w.Layers[0].ID
			} else if w.tiledID == "" {
				w.tiledID = id("layer")
			}
			if active := w.layer(w.Focus); active == nil || active.Minimized {
				var next *Layer
				for _, l := range w.Layers {
					if !l.Minimized && (next == nil || l.lastUsed > next.lastUsed) {
						next = l
					}
				}
				if next == nil {
					next = w.Layers[0]
					next.Minimized = false
				}
				w.Focus = next.preferredBlock()
			}
			// Moving the focused pane to a new layer preserves focus.
			// A layout refresh alone must not promote that layer in history.
			if w.Focus != w.recordedFocus {
				w.recordFocus()
			}
			w.reconcileZoom()
			for _, l := range w.Layers {
				l.Blocks = nil
				// Public rectangles and focus span the entire window, including
				// leaves of a floating split after moving or resizing the layer.
				l.Root.arrange(l.Bounds)
				for _, k := range l.Root.leaves() {
					b := d.blocks[k]
					if b.Creator == terminal && b.Label == "" {
						b.Label = "shell"
					}
					if b.plugin != nil && b.Session != s.ID {
						b.notifyPlugin("session_attached", M{"session_id": s.ID, "block_id": b.ID})
					}
					if b.Session != s.ID {
						// The PTY moves with its tab. A viewer on the old
						// session must open a stream in the destination.
						b.finishStreams("")
					}
					if b.agentPath != "" && b.Session != s.ID {
						if err := d.agents.terminal(b, s.ID); err != nil {
							// Never retain the previous session's agent after a move.
							b.removeAgentLink()
							slog.Warn("could not move terminal agent link", "error", err)
						}
					}
					b.Session = s.ID
					focused := s.Active == w.ID && w.Focus == k
					if b.Creator == terminal {
						b.syncLayoutFocus(focused)
					} else if b.plugin != nil {
						b.pluginFocus(focused)
					}
					b.Window = w.ID
					b.Layer = l.ID
					b.Placement = "placed"
					l.Blocks = append(l.Blocks, b)
				}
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

// The tiled pane can stay maximized behind a floating window. A zoom on a
// floating pane, on the other hand, lasts only while that pane has focus.
// Reconcile after layout changes too, since a pane may have moved or closed.
func (w *Window) reconcileZoom() {
	if w.TiledZoom != "" {
		if tile := w.layer(w.TiledZoom); tile == nil || tile.Kind != "tiled" {
			if w.Zoom == w.TiledZoom {
				w.Zoom = ""
			}
			w.TiledZoom = ""
		}
	}
	if active := w.layer(w.Focus); active != nil && active.Kind == "tiled" {
		if w.TiledZoom != w.Focus {
			w.TiledZoom = ""
		}
		w.Zoom = w.TiledZoom
	} else if w.Zoom != w.Focus {
		w.Zoom = ""
	}
}

func (d *Server) focus(peer *Peer, s *Session, w *Window, k string) {
	if l := w.layer(k); l != nil {
		d.noteFocus(peer, k)
		l.Minimized = false
		d.Active = s.ID
		s.Active = w.ID
		w.Focus = k
		w.recordFocus()
		w.reconcileZoom()
	}
}
func (d *Server) layout(layout M, cwd string, depth int, sid string, peer *Peer) (*Node, error) {
	if depth > 16 {
		return nil, fmt.Errorf("layout is too deep")
	}
	if layout["split"] != nil {
		split := obj(layout, "split")
		a, e := d.layout(obj(split, "before"), cwd, depth+1, sid, peer)
		if e != nil {
			return nil, e
		}
		b, e := d.layout(obj(split, "after"), cwd, depth+1, sid, peer)
		if e != nil {
			d.discard(a.leaves())
			return nil, e
		}
		split["side"] = "after"
		a.split(split, b)
		return a, nil
	}
	spec := obj(layout, "block")
	if label, err := normalizedLabel(spec, "label"); err != nil {
		return nil, err
	} else if spec != nil {
		spec["label"] = label
	}
	if str(spec, "flavor") == onboarding+".onboarding" {
		step, ok := obj(spec, "options")["step"].(string)
		if !ok && obj(spec, "options")["step"] != nil {
			return nil, badRequest("step must be a string")
		}
		b := &Block{ID: newBlockID(), Host: d.HostID, Creator: onboarding, Flavor: onboarding + ".onboarding", Program: "Welcome", Label: first(str(spec, "label"), "onboarding"), Step: step}
		d.blocks[b.ID] = b
		return &Node{Block: b.ID}, nil
	}
	if flavor := str(spec, "flavor"); flavor != "" && flavor != terminal+".shell" {
		if creator := serviceCreator(flavor); creator != "" {
			return d.newServiceBlock(peer, sid, creator, spec)
		}
		return d.newPluginBlock(spec, sid, peer.ID)
	}
	options := obj(spec, "options")
	cols, rows, err := paneGrid(options)
	if err != nil {
		return nil, err
	}
	theme, err := launchTheme(options)
	if err != nil {
		return nil, err
	}
	b := &Block{ID: newBlockID(), Session: sid, Label: first(str(spec, "label"), "shell"), Creator: terminal, Flavor: terminal + ".shell", Host: d.HostID, Cwd: first(str(options, "cwd"), cwd, home()), Cols: cols, Rows: rows}
	if err := d.spawn(b, options); err != nil {
		return nil, err
	}
	// The PTY reader acquires the same server lock before handling any
	// output, including OSC color queries issued by the startup script.
	if theme != nil {
		if d.peers[peer.ID] != nil {
			b.themes[peer.ID] = theme
		}
		b.applyTheme(theme)
	}
	// A launch size is the creator's first measurement. Record it even
	// before session.attach, without taking ownership or emitting a resize.
	if size := obj(options, "size"); len(size) > 0 {
		initial := measuredGrid(size, cols, rows)
		if initial.width > 0 {
			b.cellWidth, b.cellHeight = initial.width, initial.height
			b.ghost.resizeCells(cols, rows, b.cellWidth, b.cellHeight)
		}
		if d.peers[peer.ID] != nil {
			b.desired[peer.ID] = initial
		}
	}
	d.blocks[b.ID] = b
	return &Node{Block: b.ID}, nil
}
func defaultFloatBounds() Rect { return Rect{.16, .14, .68, .68} }

// Decode both wire representations before allocating blocks or editing a tree.
func floatingBounds(p M, peer *Peer) (Rect, error) {
	if p["bounds"] == nil && (peer.gui || peer.revision == 0) {
		return defaultFloatBounds(), nil
	}
	return decodeLayerBounds(p)
}

func decodeLayerBounds(p M) (Rect, error) {
	values := list(p, "bounds")
	if m, ok := p["bounds"].(M); ok {
		values = []any{m["x"], m["y"], m["w"], m["h"]}
	}
	var r Rect
	if len(values) != len(r) {
		return r, badRequest("expected four bounds coordinates")
	}
	for i, value := range values {
		n, ok := value.(float64)
		if !ok || !(n >= 0 && n <= 1) {
			return Rect{}, badRequest("invalid bounds coordinate")
		}
		r[i] = n
	}
	if r[2] == 0 || r[3] == 0 || r[0]+r[2] > 1 || r[1]+r[3] > 1 {
		return Rect{}, badRequest("bounds must have positive size and fit inside the window")
	}
	return r, nil
}

func layer(root *Node, floating bool) *Layer {
	l := &Layer{ID: id("layer"), Root: root, Kind: "tiled", Bounds: Rect{0, 0, 1, 1}}
	if floating {
		l.Kind = "floating"
		l.Bounds = defaultFloatBounds()
	}
	return l
}
func (d *Server) newWindow(s *Session, p M, cwd string, peer *Peer) (*Window, error) {
	if err := capacity("windows", d.opts.maxWindows, len(s.Windows), 1); err != nil {
		return nil, err
	}
	if err := d.allowLayout(0, obj(p, "layout")); err != nil {
		return nil, err
	}
	label, e := normalizedLabel(p, "window_label")
	if e != nil {
		return nil, e
	}
	root, e := d.layout(obj(p, "layout"), cwd, 0, s.ID, peer)
	if e != nil {
		return nil, e
	}
	wid := id("window")
	w := &Window{ID: wid, Label: first(label, defaultLabel("Window", wid)), Focus: root.leaves()[0], Layers: []*Layer{layer(root, false)}}
	s.Windows = append(s.Windows, w)
	if s.Active == "" || flag(p, "focus", true) {
		s.Active = w.ID
	}
	return w, nil
}
func (d *Server) discard(keys []string) {
	for _, k := range keys {
		if b := d.blocks[k]; b != nil {
			b.closePlugin()
			b.kill()
			delete(d.blocks, k)
			for _, peer := range d.peers {
				delete(peer.reportedOutput, k)
			}
		}
	}
}
func (d *Server) closeWindow(s *Session, w *Window, undo *undoHold, keep bool) {
	if !keep && len(s.Windows) == 1 && len(s.Detached) == 0 {
		d.destroySession(s, undo)
		return
	}
	if undo != nil {
		d.remember(undoItem{session: s, window: w, index: slices.Index(s.Windows, w)}, undo)
	} else {
		d.discard(w.keys())
	}
	idx := slices.Index(s.Windows, w)
	s.Windows = remove(s.Windows, w)
	if len(s.Windows) == 0 {
		s.Active = ""
	} else if s.Active == w.ID {
		s.Active = s.Windows[min(idx, len(s.Windows)-1)].ID
	}
}
func (d *Server) closeBlock(s *Session, w *Window, k string, undo *undoHold, keep bool) {
	if len(w.keys()) == 1 {
		d.closeWindow(s, w, undo, keep)
		return
	}
	l := w.layer(k)
	u := undoItem{session: s, window: w, block: k, layer: l, index: slices.Index(w.Layers, l)}
	if undo != nil {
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
	if undo != nil {
		d.remember(u, undo)
	} else {
		d.discard([]string{k})
	}
}
func (d *Server) restoreClose(peer *Peer) error {
	u, e := d.takeUndo(peer)
	if e != nil {
		return e
	}
	defer d.batchDesktopChanges()()
	s, w := u.session, u.window
	previous := s.Active
	wasHidden := d.session(s.ID) == nil
	if wasHidden {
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
			w.Focus = u.block
		} else {
			s.Windows = slices.Insert(s.Windows, min(u.index, len(s.Windows)), w)
		}
		s.Active = w.ID
	}
	d.Active = s.ID
	d.tidy()
	if wasHidden {
		d.sessionCreated(s)
		if i := slices.Index(d.Sessions, s); i >= 0 && i < len(d.Sessions)-1 {
			d.event("session_moved", M{"session_id": s.ID, "before_session_id": d.Sessions[i+1].ID})
		}
	} else if w != nil {
		if u.block == "" {
			d.publish("window_created", M{"session_id": s.ID, "window_id": w.ID, "label": w.Label}, true)
		}
		d.layoutChanged(s, previous)
	}
	if w != nil {
		// The window is visible before the restoring viewer takes control.
		// Use the normal ownership path so its grid and theme also return.
		changes := ownershipChanges{}
		for _, id := range u.keys() {
			if b := d.blocks[id]; b != nil && b.canClaim(peer) {
				d.setOwnership(peer, b, true, false, changes)
			}
		}
		changes.publish(d)
	}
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
	Services map[string]savedService `json:"services,omitempty"`
	Plugins  map[string]pluginState  `json:"plugin_state,omitempty"`
	State
	Resume map[string]*savedProgram `json:"resume,omitempty"`
}

func (d *Server) save() error {
	if d.opts.noRestore {
		return nil
	}
	d.pluginMu.Lock()
	defer d.pluginMu.Unlock()
	d.snapshotPlugins(nil)
	d.Lock()
	disk := diskState{State: d.State, Services: map[string]savedService{}, Resume: map[string]*savedProgram{}, Plugins: map[string]pluginState{}}
	for _, s := range d.Sessions {
		for _, b := range s.allBlocks() {
			if state, ok := b.savedService(); ok {
				disk.Services[b.ID] = state
			}
			if b.plugin != nil {
				disk.Plugins[b.ID] = b.plugin.saved
			}
			if b.restart != nil && (d.stopping || !b.Exited) {
				disk.Resume[b.ID] = b.restart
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
		s.filterServices(func(b *Block) bool {
			_, ok := clean.Services[b.ID]
			return ok
		})
		for _, b := range s.allBlocks() {
			b.Title = ""
			b.State = ""
			b.Message = ""
			b.PID = 0
			b.Foreground = nil
			b.Progress = nil
			b.StatusTitle = ""
			b.StatusUpdatedAt = ""
			b.StatusApp = ""
			b.StatusPID = 0
			b.RecordCount = 0
			b.StatusRows = nil
			b.Owner = ""
		}
	}
	return writeSnapshot(encoded(clean))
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
	pending := disk.Resume
	if len(pending) > 0 {
		disk.Resume = nil
		if err := writeSnapshot(encoded(disk)); err != nil {
			return err
		}
	}
	d.State = disk.State
	// Validate saved reports again against the current configuration, with plain shells as fallback.
	for _, s := range d.Sessions {
		s.filterServices(func(b *Block) bool {
			return d.restoreService(s.ID, b, disk.Services[b.ID])
		})
		for _, b := range s.allBlocks() {
			if b.service() {
				d.blocks[b.ID] = b
				continue
			}
			if b.Creator != terminal && b.Creator != "" {
				if b.Creator != onboarding {
					b.plugin = &pluginBlock{saved: disk.Plugins[b.ID]}
					b.State, b.Message = "error", "Plugin unavailable"
				}
				d.blocks[b.ID] = b
				continue
			}
			b.State = ""
			b.Message = ""
			b.Title = ""
			b.Exited = false
			b.Owner = ""
			b.Session = s.ID
			if _, e := os.Stat(b.Cwd); e != nil {
				b.Cwd = home()
			}
			opt := d.resumeOptions(pending[b.ID])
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
