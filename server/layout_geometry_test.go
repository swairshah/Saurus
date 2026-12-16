package main

import (
	"encoding/json"
	"testing"
)

func layoutLeaf() M { return M{"block": M{"flavor": onboarding + ".onboarding"}} }

func TestMinimizeAfterFloatingFocusedPane(t *testing.T) {
	for _, explicit := range []bool{false, true} {
		f := setup(t)
		tile := str(f.call("session.create", M{"layout": layoutLeaf()}), "block_id")
		w := f.d.Sessions[0].Windows[0]
		pane := str(f.call("session.new_split", M{"anchor_id": tile, "layout": layoutLeaf(), "focus": true}), "block_id")
		layer := f.call("session.float_block", M{"block_id": pane, "bounds": []any{.2, .2, .4, .4}})
		if w.Focus != pane {
			t.Fatal("floating lost the focused pane")
		}
		want := tile
		if explicit {
			// A focus command for the already selected pane counts as
			// a visit to its new layer, even without a revision change.
			f.call("session.focus_block", M{"block_id": pane})
			want = pane
		}
		f.call("session.resize_layer", M{"layer_id": layer["layer_id"], "bounds": []any{.3, .2, .4, .4}})
		front := f.call("session.new_layer", M{"window_id": w.ID, "layout": layoutLeaf(), "focus": true})
		f.call("session.set_layer_state", M{"layer_id": front["layer_id"], "state": "minimized"})
		if w.Focus != want {
			t.Errorf("after explicit focus=%t, minimizing returned to %s, want %s", explicit, w.Focus, want)
		}
	}
}

func TestFloatLastTile(t *testing.T) {
	f := setup(t)
	a := str(f.call("session.create", M{"layout": layoutLeaf()}), "block_id")
	s := f.d.Sessions[0]
	w := s.Windows[0]
	tile := w.Layers[0].ID
	args := M{"block_id": a, "bounds": []any{.2, .15, .45, .5}}
	floating := str(f.call("session.float_block", args), "layer_id")
	check := func() {
		t.Helper()
		layers := asMaps(asMaps(f.call("session.view", M{}), "windows")[0], "layers")
		if len(layers) != 2 || layers[0]["layer_id"] != tile || layers[0]["kind"] != "tiled" ||
			layers[0]["layout"] != nil || len(asMaps(layers[0], "blocks")) != 0 || layers[1]["layer_id"] != floating {
			t.Fatal("lost public tiled layer or floating identity", layers)
		}
		rev := s.Revision
		_, err := f.d.call(f.p, "session.float_block", args)
		if e, ok := err.(*requestError); !ok || e.code != "bad_request" || e.status != 400 ||
			e.message != "block "+a+" is already in floating layer "+floating || s.Revision != rev {
			t.Fatal("a floating block must not be floated twice", err)
		}
	}
	check()
	if w.Focus != a || len(w.keys()) != 1 {
		t.Fatal("floating the only pane must keep its focus")
	}
	f.call("session.new_split", M{"anchor_id": a, "layout": layoutLeaf()})
	check()
	f.call("session.close_layer", M{"layer_id": floating, "keep_last": true})
	if len(s.Windows) != 0 {
		t.Fatal("an empty tile must not keep the window open")
	}
}

func TestBoundsAndSplitGeometry(t *testing.T) {
	f := setup(t)
	created := f.call("session.create", M{"layout": layoutLeaf()})
	a := str(created, "block_id")
	w := f.d.Sessions[0].Windows[0]
	split := f.call("session.new_split", M{"anchor_id": a, "ratio": 0, "layout": layoutLeaf()})
	b := str(split, "block_id")
	if w.Layers[0].Root.Ratio != .5 {
		t.Fatal("zero creation ratio should divide evenly")
	}
	f.call("session.resize_pane", M{"before_block_id": a, "after_block_id": b, "direction": "horizontal", "ratio": .01})
	if w.Layers[0].Root.Ratio != .01 {
		t.Fatal("small split was clamped")
	}
	reject := func(method string, p M) {
		t.Helper()
		before := string(encoded(w))
		count := len(f.d.blocks)
		if _, err := f.d.call(f.p, method, p); err == nil {
			t.Fatalf("accepted %s %v", method, p)
		}
		if len(f.d.blocks) != count || string(encoded(w)) != before {
			t.Fatalf("failed %s changed layout or allocated blocks", method)
		}
	}
	reject("session.resize_pane", M{"before_block_id": a, "after_block_id": b, "direction": "horizontal", "ratio": 1.0})
	reject("session.new_split", M{"anchor_id": a, "layout": M{"split": M{"ratio": -.1, "before": layoutLeaf(), "after": layoutLeaf()}}})
	for _, bad := range []any{[]any{.5, .6, .6, .6}, []any{.1, .1, 0.0, .3}, []any{.4, .5}, M{"x": .2, "y": .2, "w": .5}, M{"x": -.1, "y": .2, "w": .2, "h": .3}} {
		reject("session.float_block", M{"block_id": b, "bounds": bad})
		reject("session.new_layer", M{"window_id": w.ID, "layout": layoutLeaf(), "bounds": bad})
	}
	f.call("session.float_block", M{"block_id": b, "bounds": M{"x": .1, "y": .2, "w": .05, "h": .07}})
	l := w.layer(b)
	if l.Bounds != (Rect{.1, .2, .05, .07}) {
		t.Fatalf("named bounds = %v", l.Bounds)
	}
	reject("session.resize_layer", M{"layer_id": l.ID, "bounds": []any{.1, .2, .7, 1.0}})
	f.call("session.resize_layer", M{"layer_id": l.ID, "bounds": []float64{0, 0, 1, 1}})
	if l.Bounds != (Rect{0, 0, 1, 1}) {
		t.Fatalf("array bounds = %v", l.Bounds)
	}
}

func TestMoveKeepsPaneFocus(t *testing.T) {
	f := setup(t)
	a := str(f.call("session.create", M{"layout": layoutLeaf()}), "block_id")
	s := f.d.Sessions[0]
	w := s.Windows[0]
	r := f.call("session.new_split", M{"anchor_id": a, "direction": "horizontal", "layout": M{"split": M{"direction": "vertical", "before": layoutLeaf(), "after": layoutLeaf(), "ratio": .1}}})
	root := w.Layers[0].Root
	b, c := root.After.Before.Block, root.After.After.Block
	split := root.After.ID
	if ids := list(r, "split_ids"); len(ids) != 2 || ids[0] != root.ID || ids[1] != split {
		t.Fatalf("missing nested split ID %v", ids)
	}
	f.call("session.focus_direction", M{"direction": "right"})
	f.call("session.swap_blocks", M{"block_id": a, "other_block_id": c})
	if w.Focus != b {
		t.Fatal("unexpected focus after background swap")
	}
	move := M{"block_id": b, "anchor_block_id": c, "side": "before", "direction": "vertical"}
	r = f.call("session.move_block", move)
	if r["removed_split_id"] != split || r["created_split_id"] != root.Before.ID {
		t.Fatalf("moving a split returned %v", r)
	}
	f.call("session.detach_block", M{"block_id": b})
	if w.Focus != a {
		t.Fatal("lost most recent surviving pane")
	}
	r = f.call("session.move_block", move)
	if r["removed_split_id"] != nil || r["created_split_id"] != root.Before.ID || w.Focus != a {
		t.Fatalf("reattachment changed focus or split IDs %v", r)
	}
	next := f.call("session.new_window", M{"layout": layoutLeaf(), "focus": false})
	dest := str(next, "block_id")
	f.call("session.move_block", M{"block_id": b, "anchor_block_id": dest})
	if s.Active != w.ID || w.Focus != a || s.window(b).Focus != dest {
		t.Fatal("moving a background pane changed focus")
	}
	f.call("session.swap_blocks", M{"block_id": dest, "other_block_id": a})
	if s.Active != next["window_id"] || s.window(a).Focus != a || w.Focus != dest {
		t.Fatal("focus failed to follow active pane across windows")
	}
}

func TestResizeLayerOutsideActiveSession(t *testing.T) {
	f := setup(t)
	f.call("session.create", M{"layout": layoutLeaf()})
	w := f.d.Sessions[0].Windows[0]
	layer := f.call("session.new_layer", M{"window_id": w.ID, "layout": layoutLeaf()})
	other := f.call("session.create", M{"layout": layoutLeaf()})
	f.call("session.resize_layer", M{"layer_id": layer["layer_id"], "bounds": []float64{.1, .2, .3, .4}})
	if w.layer(str(layer, "layer_id")).Bounds != (Rect{.1, .2, .3, .4}) || f.d.Active != other["session_id"] {
		t.Fatal("resize did not stay scoped to the selected tab")
	}
}

// Results measured with session.focus_direction on Rex Server. The tall
// right-hand pane faces two neighbors. The lower left area is split again.
func TestDirectionalFocus(t *testing.T) {
	leaf := func(id string) *Node { return &Node{Block: id} }
	root := &Node{Direction: "horizontal", Ratio: .5,
		Before: &Node{Direction: "vertical", Ratio: .60, Before: leaf("a"),
			After: &Node{Direction: "horizontal", Ratio: .5, Before: leaf("c"), After: leaf("e")}},
		After: &Node{Direction: "vertical", Ratio: .35, Before: leaf("b"), After: leaf("d")}}
	root.arrange(Rect{0, 0, 1, 1})
	w := &Window{Layers: []*Layer{{Root: root}}}
	for _, tc := range []struct{ from, plain, wrapped string }{
		{"a", "--bc", "bcbc"}, {"b", "a--d", "aead"}, {"c", "-ae-", "daea"},
		{"d", "eb--", "ebcb"}, {"e", "cbd-", "cbdb"},
	} {
		for i, dir := range []string{"left", "up", "right", "down"} {
			for _, wrap := range []bool{false, true} {
				want := tc.plain[i : i+1]
				if wrap {
					want = tc.wrapped[i : i+1]
				}
				if want == "-" {
					want = ""
				}
				if got := w.paneTarget("session.focus_direction", tc.from, dir, wrap); got != want {
					t.Errorf("from %s %s wrap=%v got %q, want %q", tc.from, dir, wrap, got, want)
				}
			}
		}
	}
}

func TestFloatingPaneNavigation(t *testing.T) {
	f := setup(t)
	a := str(f.call("session.create", M{"layout": layoutLeaf()}), "block_id")
	s := f.d.Sessions[0]
	w := s.Windows[0]
	makeFloat := func(x float64) string {
		return str(f.call("session.new_layer", M{"window_id": w.ID, "layout": layoutLeaf(), "bounds": []float64{x, 0, .25, .5}}), "block_id")
	}
	b, c := makeFloat(0), makeFloat(.75)
	d := str(f.call("session.new_split", M{"anchor_id": b, "direction": "vertical", "side": "after", "layout": layoutLeaf()}), "block_id")
	f.call("session.resize_layer", M{"layer_id": w.layer(b).ID, "bounds": []float64{.125, .25, .5, .5}})
	remote := func() *Window {
		var view M
		if err := json.Unmarshal(encoded(f.d.view(s)), &view); err != nil {
			t.Fatal(err)
		}
		return remoteWindow(asMaps(view, "windows")[0])
	}
	for _, window := range []*Window{w, remote()} {
		if rect := window.layer(d).Root.find(d).Rect; rect != (Rect{.125, .5, .5, .25}) {
			t.Fatalf("floating split rect = %v", rect)
		}
		if window.paneTarget("session.focus_direction", b, "right", false) != c || window.paneTarget("session.focus_direction", c, "right", true) != a {
			t.Fatal("failed to navigate between floating layers")
		}
	}
	f.call("session.set_layer_state", M{"layer_id": w.layer(b).ID, "state": "minimized"})
	for _, window := range []*Window{w, remote()} {
		if window.paneTarget("session.focus_next_pane", a, "", true) != c || window.paneTarget("session.focus_previous_pane", c, "", true) != a || window.paneTarget("session.focus_direction", c, "left", false) != "" {
			t.Fatal("navigated to minimized layer")
		}
	}
	f.call("session.focus_block", M{"block_id": d})
	if w.Focus != d || w.layer(d).Minimized {
		t.Fatal("explicit focus did not restore hidden split")
	}
}

func TestTiledZoomBehindFloatingWindow(t *testing.T) {
	f := setup(t)
	a := str(f.call("session.create", M{"layout": layoutLeaf()}), "block_id")
	s := f.d.Sessions[0]
	w := s.Windows[0]
	zoom := func(key string, desired bool, steps int) {
		t.Helper()
		before := s.Revision
		got := f.call("session.zoom_block", M{"block_id": key, "zoom": desired})
		if w.Focus != key || got["zoomed"] != desired || int(s.Revision-before) != steps {
			t.Fatalf("zoom %s=%v got %v in %v steps", key, desired, got, s.Revision-before)
		}
	}
	zoom(a, true, 1)
	zoom(a, true, 0)
	b := str(f.call("session.new_split", M{"anchor_id": a, "layout": layoutLeaf(), "focus": false}), "block_id")
	c := str(f.call("session.new_layer", M{"window_id": w.ID, "layout": layoutLeaf(), "focus": false}), "block_id")
	if w.Zoom != a || w.TiledZoom != a {
		t.Fatal("background creation changed zoom")
	}
	zoom(c, true, 2)
	if w.Zoom != c || w.TiledZoom != a {
		t.Fatal("lost tiled zoom behind floating pane")
	}
	f.call("session.set_layer_state", M{"layer_id": w.layer(c).ID, "state": "minimized"})
	if w.Focus != a || w.Zoom != a {
		t.Fatal("minimizing did not restore zoom")
	}
	f.call("session.focus_block", M{"block_id": c})
	if w.Zoom != "" || w.TiledZoom != a {
		t.Fatal("floating zoom outlived focus")
	}
	if got := f.call("session.zoom_block", M{"block_id": a}); got["zoomed"] != false || w.TiledZoom != "" {
		t.Fatal("toggle did not consider the restored tiled zoom")
	}
	zoom(a, true, 1)
	f.call("session.focus_block", M{"block_id": b})
	if w.Zoom != "" || w.TiledZoom != "" {
		t.Fatal("zoom followed focus to another tile")
	}
	zoom(b, true, 1)
	f.call("session.float_block", M{"block_id": b})
	if w.Zoom != "" || w.TiledZoom != "" {
		t.Fatal("a floated pane retained tiled zoom")
	}
}
