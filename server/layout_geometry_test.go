package main

import "testing"

func layoutLeaf() M { return M{"block": M{"flavor": onboarding + ".onboarding"}} }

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
