package main

import (
	"testing"
	"time"
)

func TestLaunchThemeBeforeAttachAndLiveOverride(t *testing.T) {
	f := setup(t)
	f.p.revision = 41
	node := leaf("/bin/cat")
	obj(obj(node, "block"), "options")["theme"] = M{
		"background": "FFFFFF", "foreground": "#333333", "palette": []string{"1=123456", "1=ABCDEF"},
	}
	created := f.call("session.create", M{"initial_windows": []any{M{"layout": node}}})
	bid := firstBlock(list(created, "initial_windows")[0].(M))
	f.d.Lock()
	b := f.d.blocks[bid]
	initial := b.theme
	remembered := b.themes[f.p.ID]
	f.d.Unlock()
	if initial == nil || remembered != initial || initial.scheme != "light" ||
		initial.colors != [3]int32{0x333333, 0xffffff, -1} || initial.palette[1] != 0xabcdef {
		t.Fatal("launch colors unavailable before attach")
	}

	sid := str(created, "session_id")
	f.call("session.attach", M{"session_id": sid})
	f.call(terminal+".set_theme", M{"session_id": sid, "block_id": bid, "args": M{"scheme": "dark"}})
	f.d.Lock()
	defer f.d.Unlock()
	if b.theme == nil || b.theme.scheme != "dark" || b.theme.palette[1] != -1 || b.themes[f.p.ID] != b.theme {
		t.Fatal("live theme did not replace launch colors")
	}
}

func TestThemeAndClipboard(t *testing.T) {
	f := setup(t)
	k := f.create()
	theme := M{"foreground": "#111111", "background": "ffffff", "palette": []string{"12=385689", "255=deadbe"}}
	f.call(terminal+".set_theme", M{"block_id": k, "args": theme})
	f.d.Lock()
	b := f.d.blocks[k]
	if b.theme == nil || b.theme.scheme != "light" || b.theme.palette[255] != 0xdeadbe {
		t.Error("theme not applied")
	}
	for _, body := range []string{"52;c;?", "52;c;not-data", "52;c;/w=="} {
		if _, ok := b.clipboard(body); ok {
			t.Error("accepted invalid clipboard message")
		}
	}
	ev, ok := b.clipboard("52;c;SGVsbG8h")
	if !ok || str(ev, "text") != "Hello!" {
		t.Error(ev)
	}
	f.d.Unlock()
	result := f.call(terminal+".clipboard_read", M{"block_id": k, "args": M{"id": ev["id"], "offset": 1, "max_bytes": 3}})
	if str(result, "data") != "ell" || flag(result, "eof", true) {
		t.Fatal(result)
	}
	f.d.Lock()
	b.clip.until = time.Now().Add(-time.Second)
	f.d.Unlock()
	if _, e := f.d.call(f.p, terminal+".clipboard_read", M{"block_id": k}); e == nil {
		t.Fatal("expired clipboard data")
	}
	f.call(terminal+".set_theme", M{"block_id": k, "args": M{"scheme": "dark"}})
	if _, e := parseTheme(M{"palette": []any{"256=ffffff"}}); e == nil {
		t.Fatal("out of bounds")
	}
}

func TestOnboarding(t *testing.T) {
	f := setup(t)
	sid := f.call("session.create", M{"initial_windows": []M{{"layout": M{"block": M{"flavor": onboarding + ".onboarding"}}}}})
	a := M{"block_id": sid["block_id"], "args": M{"step": "appearance"}}
	for _, method := range []string{"set_step", "set_step", "state"} {
		r := f.call(onboarding+"."+method, a)
		if str(r, "step") != "appearance" || num(r, "generation", 0) != 1 {
			t.Fatal(r)
		}
	}
	if _, e := f.d.call(f.p, terminal+".resize", a); e == nil {
		t.Fatal("resized a welcome page")
	}
	f.call("block.close", M{"block_id": sid["block_id"]})
}

func TestPinControl(t *testing.T) {
	setup(t)
	for i := 0; i < 2; i++ {
		if e := pinControl("https://example.test"); e != nil {
			t.Fatal(e)
		}
	}
	if pinControl("") == nil || pinControl("https://other.test") == nil {
		t.Fatal("changed identity provider")
	}
}
