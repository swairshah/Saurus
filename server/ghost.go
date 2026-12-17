//go:build ghostty && cgo

package main

/*
#cgo darwin CFLAGS: -I${SRCDIR}/../.build/ghostty-vt.xcframework/macos-arm64_x86_64/Headers
#cgo darwin LDFLAGS: ${SRCDIR}/../.build/ghostty-vt.xcframework/macos-arm64_x86_64/libghostty-vt.a
#cgo !darwin,!saurus_static pkg-config: libghostty-vt
#cgo linux,saurus_static CFLAGS: -DGHOSTTY_STATIC
#cgo linux,arm64,saurus_static CFLAGS: -I${SRCDIR}/../.build/vt-linux/arm64/include
#cgo linux,arm64,saurus_static LDFLAGS: ${SRCDIR}/../.build/vt-linux/arm64/lib/libghostty-vt.a
#cgo linux,amd64,saurus_static CFLAGS: -I${SRCDIR}/../.build/vt-linux/amd64/include
#cgo linux,amd64,saurus_static LDFLAGS: ${SRCDIR}/../.build/vt-linux/amd64/lib/libghostty-vt.a
#include <ghostty/vt.h>
#include <stdlib.h>
#include <string.h>

// Resolve replies at the point of each query, including multiple changes
// in one PTY read. Only live terminals register these callbacks.
typedef struct {
    GhosttySizeReportSize size;
    GhosttyColorScheme scheme;
    size_t len;
    uint8_t bytes[8192]; // room for all 256 indexed colors and OSC 10-12
} TerminalReplies;

static void collect_replies(GhosttyTerminal t, void *ctx, const uint8_t *data, size_t len) {
    TerminalReplies *r = ctx;
    if (!len || len > sizeof(r->bytes) - r->len) return;
    memcpy(r->bytes + r->len, data, len);
    r->len += len;
}
static bool report_size(GhosttyTerminal t, void *ctx, GhosttySizeReportSize *size) {
    *size = ((TerminalReplies*)ctx)->size;
    return true;
}
static bool report_scheme(GhosttyTerminal t, void *ctx, GhosttyColorScheme *scheme) {
    *scheme = ((TerminalReplies*)ctx)->scheme;
    return true;
}
static bool report_device(GhosttyTerminal t, void *ctx, GhosttyDeviceAttributes *attrs) {
    attrs->primary.conformance_level = GHOSTTY_DA_CONFORMANCE_VT220;
    attrs->primary.features[0] = GHOSTTY_DA_FEATURE_ANSI_COLOR;
    attrs->primary.num_features = 1;
    attrs->secondary.device_type = GHOSTTY_DA_DEVICE_TYPE_VT220;
    return true;
}
static TerminalReplies *enable_replies(GhosttyTerminal t) {
    TerminalReplies *r = calloc(1, sizeof(TerminalReplies));
    if (!r) return NULL;
    r->scheme = GHOSTTY_COLOR_SCHEME_DARK;
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_USERDATA, r);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_WRITE_PTY, (const void*)collect_replies);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_SIZE, (const void*)report_size);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, (const void*)report_scheme);
    ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_DEVICE_ATTRIBUTES, (const void*)report_device);
    return r;
}

static GhosttyTerminal create_vt(int cols, int rows) {
    GhosttyTerminal terminal = NULL;
    if (ghostty_terminal_new(NULL,&terminal,cols,rows) != GHOSTTY_SUCCESS) return NULL;
    // Match the client surface's Unicode width policy, including after RIS.
    GhosttyTerminalModeConfig graphemes = { .mode = ghostty_mode_new(2027,false), .value = true };
    ghostty_terminal_set(terminal,GHOSTTY_TERMINAL_OPT_MODE_DEFAULT,&graphemes);
    size_t n = 1024 * 1024;
    ghostty_terminal_set(terminal,GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES,&n);
    size_t budget = 64 * 1024 * 1024;
    ghostty_terminal_set(terminal,GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES,&budget);
    return terminal;
}
static GhosttyColorRgb rgb(int32_t value) {
 return (GhosttyColorRgb){(uint8_t)(value>>16),(uint8_t)(value>>8),(uint8_t)value};
}
static void terminal_theme(GhosttyTerminal t,int32_t *colors,int32_t *table) {
 for(int i=0;i<3;i++) {
   GhosttyColorRgb c=rgb(colors[i]);
   ghostty_terminal_set(t,GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND+i,colors[i]<0?NULL:&c);
 }
 GhosttyColorRgb palette[256];
 ghostty_terminal_set(t,GHOSTTY_TERMINAL_OPT_COLOR_PALETTE,NULL);
 if(ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT,palette)!=GHOSTTY_SUCCESS)return;
 for(int i=0;i<256;i++) if(table[i]>=0)palette[i]=rgb(table[i]);
 ghostty_terminal_set(t,GHOSTTY_TERMINAL_OPT_COLOR_PALETTE,palette);
}
static int read_mode(GhosttyTerminal t, int n, bool standard) {
  GhosttyTerminalModeConfig c = { .mode = ghostty_mode_new(n,standard) };
  if (ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_MODE,&c)!=GHOSTTY_SUCCESS) return -1;
  return c.value;
}
// The formatter restores position and SGR, but not DECSCUSR. Only call this
// on a disposable decoder *after* formatting its screen and modes. Changing
// the default blink affects a default cursor, never an application style.
// This distinguishes an explicit steady block from the server's default
// block, which should inherit the viewer's own shape and blink settings.
static int decoded_cursor_style(GhosttyTerminal t) {
    int blink = read_mode(t,12,false);
    bool opposite = !blink;
    if (blink < 0 ||
        ghostty_terminal_set(t,GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK,&opposite) != GHOSTTY_SUCCESS ||
        read_mode(t,12,false) != blink) return 0;
    GhosttyRenderState state = NULL;
    if (ghostty_render_state_new(NULL,&state) != GHOSTTY_SUCCESS) return 0;
    GhosttyCursorStyle shape;
    int style = 0;
    if (ghostty_render_state_update(state,t) == GHOSTTY_SUCCESS &&
        ghostty_render_state_get(state,GHOSTTY_RENDER_STATE_DATA_CURSOR_VISUAL_STYLE,&shape) == GHOSTTY_SUCCESS) {
        switch (shape) {
        case GHOSTTY_CURSOR_STYLE_BLOCK: style = 2; break;
        case GHOSTTY_CURSOR_STYLE_UNDERLINE: style = 4; break;
        case GHOSTTY_CURSOR_STYLE_BAR: style = 6; break;
        default: break;
        }
    }
    ghostty_render_state_free(state);
    return style ? style - blink : 0;
}
static int program_cursor_color(GhosttyTerminal t) {
    GhosttyColorRgb color, theme;
    if (ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_COLOR_CURSOR,&color) != GHOSTTY_SUCCESS)
        return -1;
    if (ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_COLOR_CURSOR_DEFAULT,&theme) == GHOSTTY_SUCCESS &&
        color.r == theme.r && color.g == theme.g && color.b == theme.b) {
        // Ghostty only exposes effective and default colors. With exclusive
        // access during replay, mask the default to see whether OSC 12 also
        // set this color. Restore it before processing any further output.
        if (ghostty_terminal_set(t,GHOSTTY_TERMINAL_OPT_COLOR_CURSOR,NULL) != GHOSTTY_SUCCESS)
            return -1;
        GhosttyResult rc = ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_COLOR_CURSOR,&color);
        ghostty_terminal_set(t,GHOSTTY_TERMINAL_OPT_COLOR_CURSOR,&theme);
        if (rc != GHOSTTY_SUCCESS) return -1;
    }
    return (color.r << 16) | (color.g << 8) | color.b;
}
static bool alternate_screen(GhosttyTerminal t) {
    GhosttyTerminalScreen active;
    return ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &active) == GHOSTTY_SUCCESS &&
        active == GHOSTTY_TERMINAL_SCREEN_ALTERNATE;
}
static bool vt_ground(GhosttyTerminal terminal) {
    bool at_ground = false;
    return ghostty_terminal_get(terminal,GHOSTTY_TERMINAL_DATA_VT_GROUND,&at_ground) == GHOSTTY_SUCCESS && at_ground;
}
static bool write_until_ground(GhosttyTerminal terminal, const uint8_t *bytes, size_t count, size_t *consumed) {
    GhosttyTerminalWriteStop stop = GHOSTTY_INIT_SIZED(GhosttyTerminalWriteStop);
    GhosttyResult status = ghostty_terminal_vt_write_until(terminal,bytes,count,GHOSTTY_TERMINAL_BOUNDARY_GROUND,&stop);
    *consumed = stop.consumed;
    return status == GHOSTTY_SUCCESS;
}
static GhosttyTerminal restore_vt(const uint8_t *bytes, size_t count) {
    GhosttySnapshotDecoder decoder;
    if (ghostty_snapshot_decoder_new_buf(NULL, &decoder, bytes, count) != GHOSTTY_SUCCESS) return NULL;
    bool retain = true;
    size_t limit = 1024 * 1024;
    GhosttyTerminal terminal = NULL;
    if (ghostty_snapshot_decoder_set(decoder,GHOSTTY_SNAPSHOT_DECODER_OPT_MAX_CONTINUATION_BYTES,&limit) == GHOSTTY_SUCCESS &&
        ghostty_snapshot_decoder_set(decoder,GHOSTTY_SNAPSHOT_DECODER_OPT_RETAIN_CONTINUATION,&retain) == GHOSTTY_SUCCESS) {
        ghostty_snapshot_decoder_decode(decoder, &terminal);
    }
    ghostty_snapshot_decoder_free(decoder);
    return terminal;
}
static void scroll_viewport(GhosttyTerminal t, bool bottom, intptr_t rows) {
    GhosttyTerminalScrollViewport change={
        .tag=bottom ? GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM : GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA,
        .value={.delta=rows}
    };
    ghostty_terminal_scroll_viewport(t,change);
}
static bool cursor_at_prompt(GhosttyTerminal t) {
    bool input=false;
    return ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_CURSOR_AT_PROMPT,&input)==GHOSTTY_SUCCESS && input;
}
static size_t screen_rows(GhosttyTerminal t) {
    size_t rows=0;
    ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_TOTAL_ROWS,&rows);
    return rows;
}
static size_t read_prompts(GhosttyTerminal t, uint8_t *rows, size_t count, bool unwrap) {
    size_t n=0;
    bool any=false, previous_wrapped=false;
    for (size_t i=0; i<count; i++) {
        GhosttyPoint p={.tag=GHOSTTY_POINT_TAG_SCREEN,.value={.coordinate={.x=0,.y=i}}};
        GhosttyGridRef ref;
        GhosttyRow row;
        GhosttyRowSemanticPrompt kind;
        if (ghostty_terminal_grid_ref(t,p,&ref)!=GHOSTTY_SUCCESS ||
            ghostty_grid_ref_row(&ref,&row)!=GHOSTTY_SUCCESS) return 0;
        if (!previous_wrapped) {
            if (ghostty_row_get(row,GHOSTTY_ROW_DATA_SEMANTIC_PROMPT,&kind)!=GHOSTTY_SUCCESS) return 0;
            rows[n++]=kind;
            any |= kind!=GHOSTTY_ROW_SEMANTIC_NONE;
        }
        if (unwrap && ghostty_row_get(row,GHOSTTY_ROW_DATA_WRAP,&previous_wrapped)!=GHOSTTY_SUCCESS) return 0;
    }
    return any ? n : 0;
}
static int link_at(GhosttyTerminal t, uint16_t x, uint32_t y, uint8_t *buf, size_t len, size_t *n) {
    GhosttyPoint p={.tag=GHOSTTY_POINT_TAG_SCREEN,.value={.coordinate={.x=x,.y=y}}};
    GhosttyGridRef ref;
    if(ghostty_terminal_grid_ref(t,p,&ref)!=GHOSTTY_SUCCESS) return -1;
    return ghostty_grid_ref_hyperlink_uri(&ref,buf,len,n);
}

static bool expand_click(GhosttyTerminal t, int clicks, GhosttyGridRef *ref, bool end) {
    GhosttySelection range={0};
    if(clicks == 2) {
        GhosttyTerminalSelectWordOptions opts=GHOSTTY_INIT_SIZED(GhosttyTerminalSelectWordOptions);
        opts.ref=*ref;
        if(ghostty_terminal_select_word(t,&opts,&range)!=GHOSTTY_SUCCESS) return false;
    } else {
        GhosttyTerminalSelectLineOptions opts=GHOSTTY_INIT_SIZED(GhosttyTerminalSelectLineOptions);
        opts.ref=*ref;
        if(ghostty_terminal_select_line(t,&opts,&range)!=GHOSTTY_SUCCESS) return false;
    }
    *ref=end ? range.end : range.start;
    return true;
}

// Convert an API selection to untracked grid references immediately before
// formatting. No reference escapes this call or survives a terminal write.
static int capture_vt(GhosttyTerminal terminal, int mode, bool trim, bool unwrap, GhosttyFormatterExtras extras,
    bool selected, bool rectangle, int clicks, uint16_t x0,uint32_t y0,uint16_t x1,uint32_t y1,
    uint8_t **data, size_t *len) {
    GhosttyFormatter formatter;
    if(ghostty_formatter_terminal_new(NULL,&formatter,terminal)!=GHOSTTY_SUCCESS)return -1;
    GhosttyFormatterFormat format=mode;
    int rc=-1;
    if(ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_EMIT,&format)!=GHOSTTY_SUCCESS ||
       ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_TRIM,&trim)!=GHOSTTY_SUCCESS ||
       ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_UNWRAP,&unwrap)!=GHOSTTY_SUCCESS ||
       ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_EXTRAS,&extras)!=GHOSTTY_SUCCESS) goto done;
    if(selected){
        GhosttyPoint a={.tag=GHOSTTY_POINT_TAG_SCREEN,.value={.coordinate={.x=x0,.y=y0}}};
        GhosttyPoint z={.tag=GHOSTTY_POINT_TAG_SCREEN,.value={.coordinate={.x=x1,.y=y1}}};
        GhosttySelection sel={.rectangle=rectangle};
        if(ghostty_terminal_grid_ref(terminal,a,&sel.start)!=GHOSTTY_SUCCESS ||
           ghostty_terminal_grid_ref(terminal,z,&sel.end)!=GHOSTTY_SUCCESS ||
           (clicks>1 && (!expand_click(terminal,clicks,&sel.start,false) ||
                         !expand_click(terminal,clicks,&sel.end,true))) ||
           ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_SELECTION,&sel)!=GHOSTTY_SUCCESS) goto done;
    }
    rc=ghostty_formatter_format_alloc(formatter,NULL,data,len);
done:
    ghostty_formatter_free(formatter);
    return rc;
}
static void capture_position(GhosttyTerminal t,size_t *history,uint16_t *x,uint16_t *y){
    ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS,history);
    ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_CURSOR_X,x);
    ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_CURSOR_Y,y);
}
static int render_vt(GhosttyTerminal terminal, int mode, bool unwrap, uint8_t **data, size_t *len) {
    if (mode == 3) return ghostty_snapshot_encode_alloc(terminal,NULL,data,len);
    GhosttyFormatter formatter;
    if (ghostty_formatter_terminal_new(NULL,&formatter,terminal) != GHOSTTY_SUCCESS) return -1;
    GhosttyFormatterFormat format = mode == 4 ? GHOSTTY_FORMATTER_FORMAT_VT : mode;
    ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_EMIT,&format);
    if (mode == 1 || mode == 4) {
        // The primary buffer behind a full-screen program shares its modes
        // and scroll margins. Apply those only after drawing both buffers.
        GhosttyFormatterExtras extras = mode == 4 ?
            GHOSTTY_FORMATTER_EXTRA_CURSOR | GHOSTTY_FORMATTER_EXTRA_STYLE :
            GHOSTTY_FORMATTER_EXTRAS_ALL & ~GHOSTTY_FORMATTER_EXTRA_PALETTE;
        ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_EXTRAS,&extras);
        bool trim = false;
        ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_TRIM,&trim);
        ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_UNWRAP,&unwrap);
    }
    int rc = ghostty_formatter_format_alloc(formatter,NULL,data,len);
    ghostty_formatter_free(formatter);
    return rc;
}
*/
import "C"
import (
	"bytes"
	"fmt"
	"strings"
	"unsafe"

	"github.com/charmbracelet/x/ansi"
)

const supportsTerminalReplies = true

type ghostScreen struct {
	ptr         C.GhosttyTerminal
	replies     *C.TerminalReplies
	mouse       nativeMouse
	savedCursor bool
	cursorStyle int
}

func (g *ghostScreen) promptRows() []byte { return g.promptLines(false) }

func (g *ghostScreen) promptLines(unwrap bool) []byte {
	n := int(C.screen_rows(g.ptr))
	if n <= 0 || n > 1<<20 {
		return nil
	}
	rows := make([]byte, n)
	count := C.read_prompts(g.ptr, (*C.uint8_t)(unsafe.Pointer(&rows[0])), C.size_t(n), C.bool(unwrap))
	return rows[:count]
}

func (g *ghostScreen) cursorAtPrompt() bool {
	return bool(C.cursor_at_prompt(g.ptr))
}

func (b *Block) alternateScreen() bool {
	if b.ghost == nil || b.ghost.ptr == nil {
		return b.vt.IsAltScreen()
	}
	return bool(C.alternate_screen(b.ghost.ptr))
}

// For same-size local attachments we normally skip snapshot decoding.
// Saved positions need a disposable decoder. Track DECSCUSR separately so
// changing the cursor in a shell doesn't force a full scrollback snapshot.
func (b *Block) trackModes() {
	g := b.ghost
	if g.ptr != nil && g.replies == nil {
		g.replies = C.enable_replies(g.ptr)
		g.updateGeometry(b.Cols, b.Rows, b.cellWidth, b.cellHeight)
	}
	b.vt.RegisterEscHandler('7', func() bool { g.savedCursor = true; return false })
	b.vt.RegisterCsiHandler('s', func(ansi.Params) bool { g.savedCursor = true; return false })
	b.vt.RegisterCsiHandler(ansi.Command('?', 0, 'h'), func(params ansi.Params) bool {
		for _, param := range params {
			switch param.Param(-1) {
			case 1048, 1049:
				g.savedCursor = true
			}
		}
		return false
	})
	b.vt.RegisterCsiHandler(ansi.Command(0, ' ', 'q'), func(params ansi.Params) bool {
		if n, _, _ := params.Param(0, 0); n >= 0 && n <= 6 {
			g.cursorStyle = n
		}
		return false
	})
	reset := func() bool {
		g.savedCursor, g.cursorStyle = false, 0
		return false
	}
	b.vt.RegisterEscHandler('c', reset)
	b.vt.RegisterCsiHandler(ansi.Command(0, '!', 'p'), func(ansi.Params) bool { return reset() })
}

func (g *ghostScreen) needsCursorReplay() bool { return g.savedCursor }
func (g *ghostScreen) fallbackCursor() string  { return g.replayCursorShape() }

// Native captures and replays already include the keyboard mode.
func (g *ghostScreen) fallbackKeyboard() string { return "" }
func (g *ghostScreen) fallbackScreen(alternate bool) string {
	if alternate {
		return "\x1b[?1049h"
	}
	return ""
}

func (g *ghostScreen) handlesReplies() bool { return g.replies != nil }

func (b *Block) writeEmulator(data []byte) {
	b.flushReplies()
	_, _ = b.vt.Write(data)
}

func (b *Block) flushReplies() {
	if r := b.ghost.replies; r != nil && r.len != 0 {
		// A visible native surface already answers its own queries.
		if b.responders.Load() == 0 {
			b.writeReply(unsafe.Slice((*byte)(unsafe.Pointer(&r.bytes[0])), int(r.len)))
		}
		r.len = 0
	}
}

func (g *ghostScreen) modeValue(id ansi.Mode) (bool, bool) {
	if g.ptr == nil {
		return false, false
	}
	_, standard := id.(ansi.ANSIMode)
	v := C.read_mode(g.ptr, C.int(id.Mode()), C.bool(standard))
	return v == 1, v >= 0
}
func (g *ghostScreen) theme(t *terminalTheme) {
	if r := g.replies; r != nil {
		r.scheme = C.GHOSTTY_COLOR_SCHEME_DARK
		if t.scheme == "light" {
			r.scheme = C.GHOSTTY_COLOR_SCHEME_LIGHT
		}
	}
	if g.ptr != nil {
		C.terminal_theme(g.ptr, (*C.int32_t)(unsafe.Pointer(&t.colors[0])), (*C.int32_t)(unsafe.Pointer(&t.palette[0])))
	}
}

// The snapshot stores semantic prompt rows but the VT formatter only
// emits their text. Restore the boundaries used by jump_to_prompt.
// End the prompt before writing output. Never synthesize a command exit.
func (g *ghostScreen) replayRows(mode int) []byte {
	// Replaying a soft wrap as CRLF looks identical until the viewer
	// resizes, selects a line, or copies a long command.
	data := g.formatRows(mode, true)
	if len(data) == 0 {
		return data
	}
	// The formatter emits modes and tab stops before drawing the cells.
	// Delay disabling autowrap until the history has wrapped naturally.
	// Only edit the mode prefix, never the contents or a partial sequence.
	prefix := 0
	if mode == 1 {
		const home, off = "\x1b[H", "\x1b[?7l"
		if i := bytes.Index(data, []byte(home)); i >= 0 {
			prefix = i + len(home)
			if j := bytes.Index(data[:i], []byte(off)); j >= 0 {
				copy(data[j:], data[j+len(off):])
				copy(data[len(data)-len(off):], off)
				prefix -= len(off)
			}
		}
	}
	rows := g.promptLines(true)
	const input = "\x1b]133;B\x1b\\"
	atPrompt := g.cursorAtPrompt()
	if len(rows) == 0 {
		if atPrompt {
			return append(data, input...)
		}
		return data
	}
	// RIS assumes a shell will redraw on resize. A spectator resizing
	// locally may never trigger a SIGWINCH on the owner's PTY.
	const start = "\x1b]133;A;redraw=0\x1b\\"
	const continuation = "\x1b]133;P;k=c\x1b\\"
	const end = "\x1b]133;C\x1b\\"
	// Ghostty recreates continuation markers while wrapping each logical
	// prompt. Only hard line breaks have a CRLF in the formatted stream.
	if bytes.Count(data, []byte("\r\n")) != len(rows)-1 {
		return data
	}
	size := len(data) + len(input) +
		bytes.Count(rows, []byte{C.GHOSTTY_ROW_SEMANTIC_PROMPT})*len(start+end) +
		bytes.Count(rows, []byte{C.GHOSTTY_ROW_SEMANTIC_PROMPT_CONTINUATION})*len(continuation+end)
	out := make([]byte, 0, size)
	out = append(out, data[:prefix]...)
	data = data[prefix:]
	for i, kind := range rows {
		line, rest, _ := bytes.Cut(data, []byte("\r\n"))
		data = rest
		if i > 0 {
			out = append(out, '\r', '\n')
		}
		switch kind {
		case C.GHOSTTY_ROW_SEMANTIC_PROMPT:
			out = append(out, start...)
		case C.GHOSTTY_ROW_SEMANTIC_PROMPT_CONTINUATION:
			out = append(out, continuation...)
		}
		out = append(out, line...)
		if kind != C.GHOSTTY_ROW_SEMANTIC_NONE {
			out = append(out, end...)
		}
	}
	if atPrompt {
		out = append(out, input...)
	}
	return out
}

// The formatter emits complete cells and modes. Include the beginning of
// any unfinished scalar or control sequence so the first live bytes are
// interpreted just as they were on the PTY, even on a same-size attach.
func (g *ghostScreen) replay() []byte {
	return g.appendContinuation(g.replayRows(1))
}

func (g *ghostScreen) appendContinuation(result []byte) []byte {
	if result == nil {
		return nil
	}
	if g.cursorStyle != 0 {
		result = append(result, g.replayCursorShape()...)
	}
	// Only replay a program override. A viewer can have a different theme.
	if color := C.program_cursor_color(g.ptr); color >= 0 {
		result = fmt.Appendf(result, "\x1b]12;#%06x\x1b\\", color)
	}
	var data *C.uint8_t
	var n C.size_t
	if C.ghostty_terminal_continuation_alloc(g.ptr, nil, &data, &n) == 0 && data != nil {
		defer C.ghostty_free(nil, data, n)
		result = append(result, C.GoBytes(unsafe.Pointer(data), C.int(n))...)
	}
	return result
}

// A viewer can have a different grid without resizing the PTY. The shell
// will not get SIGWINCH, even when its last OSC 133 promised a redraw.
// Suppress prompt clearing only for this final, viewer-local reflow. Real
// PTY resizes earlier in the stream must keep their normal semantics.
func (g *ghostScreen) fitPrompt(cols, rows int, size terminalSizeRequest) []byte {
	if g.atGround() {
		g.write([]byte("\x1b]133;C\x1b\\"))
		g.resize(size.cols, size.rows)
		g.write([]byte("\x1b]133;B\x1b\\"))
		return g.replay()
	}
	// Never insert an OSC inside a partial codepoint or control sequence.
	// Reflow just the complete cells on a fresh screen, then reattach the
	// original parser's continuation exactly once.
	cells := g.replayRows(1)
	if cells == nil {
		return nil
	}
	viewer := newScreen(cols, rows)
	if viewer.ptr == nil {
		return nil
	}
	defer viewer.free()
	viewer.write(cells)
	viewer.resize(size.cols, size.rows)
	// Keep the saved cursor on the same grid as the visible cursor, too.
	g.resize(size.cols, size.rows)
	return g.appendContinuation(viewer.replayRows(1))
}

// Ghostty formats the current cursor but omits the one a program saved
// with DECSC. Restore it on a disposable decoder after exporting the live
// screen and continuation. Format only one cell with and without extras
// to isolate the exact cursor and SGR sequence without scanning history.
func (g *ghostScreen) takeSavedCursor() []byte {
	activeOrigin, _ := g.mode(6)
	g.write([]byte("\x18\x1b8"))
	savedOrigin, _ := g.mode(6)
	opts := captureOptions{mode: 1, selected: true}
	cell, ok := g.captureArea(opts)
	if !ok {
		return nil
	}
	opts.extras = C.GHOSTTY_FORMATTER_EXTRA_CURSOR | C.GHOSTTY_FORMATTER_EXTRA_STYLE | C.GHOSTTY_FORMATTER_EXTRA_PROTECTION
	formatted, ok := g.captureArea(opts)
	state, matched := strings.CutPrefix(formatted, cell)
	if !ok || !matched || state == "" || (state == "\x1b[1;1H\x1b[0m" && !savedOrigin) {
		return nil
	}

	// The scroll margins are still full screen. Address the saved position
	// in absolute coordinates and reinstate the active origin afterwards.
	var out []byte
	if activeOrigin != savedOrigin {
		out = append(out, originMode(savedOrigin)...)
	}
	out = append(out, state...)
	out = append(out, "\x1b7\x1b[0m\x1b[0\"q"...)
	if activeOrigin != savedOrigin {
		out = append(out, originMode(activeOrigin)...)
	}
	return out
}

func originMode(enabled bool) string {
	if enabled {
		return "\x1b[?6h"
	}
	return "\x1b[?6l"
}

func replaySnapshot(frame []byte, size terminalSizeRequest) []byte {
	return replayAtResize(frame, nil, size)
}

func replayAtResize(frame, output []byte, size terminalSizeRequest) []byte {
	replay, _ := decodeReplay(frame, output, size, false)
	return replay
}

// A speculative stream has never requested a size. Sparse full-screen
// updates require an exact grid, so fall back to a negotiated snapshot
// when the application was drawing for a different viewer.
func decodeReplay(frame, output []byte, size terminalSizeRequest, speculative bool, changes ...replayResize) ([]byte, bool) {
	if len(frame) == 0 {
		return nil, false
	}
	screen := ghostScreen{ptr: C.restore_vt((*C.uint8_t)(unsafe.Pointer(&frame[0])), C.size_t(len(frame)))}
	if screen.ptr == nil {
		return nil, false
	}
	defer screen.free()
	start := 0
	for _, step := range changes {
		screen.write(output[start:step.offset])
		screen.resize(step.cols, step.rows)
		start = step.offset
	}
	screen.write(output[start:])
	alternate := bool(C.alternate_screen(screen.ptr))
	var result []byte
	// A second viewer may have a different grid from the PTY owner. Reflow
	// text and cursor together before the formatter emits an absolute CUP.
	if size.cols > 0 && size.rows > 0 && size.cols <= 1024 && size.rows <= 512 {
		var cols, rows C.uint16_t
		C.ghostty_terminal_get(screen.ptr, C.GHOSTTY_TERMINAL_DATA_COLS, unsafe.Pointer(&cols))
		C.ghostty_terminal_get(screen.ptr, C.GHOSTTY_TERMINAL_DATA_ROWS, unsafe.Pointer(&rows))
		if int(cols) != size.cols || int(rows) != size.rows {
			if alternate && speculative {
				return nil, true
			}
			if !alternate && screen.cursorAtPrompt() {
				result = screen.fitPrompt(int(cols), int(rows), size)
			} else {
				screen.resize(size.cols, size.rows)
			}
		}
	}
	if result == nil {
		result = screen.replay()
	}
	if result == nil {
		return nil, alternate
	}
	style := C.decoded_cursor_style(screen.ptr)
	saved := screen.takeSavedCursor()
	// The formatter exports only the active screen. Recover the underlying
	// shell from the disposable decoder *after* saving the application's
	// cursor and partial escape sequence. Never switch the live PTY's screen.
	prefix := []byte("\x1bc")
	if alternate {
		screen.write([]byte("\x18\x1b[?1049l\x1b[?1047l\x1b[?47l"))
		if !C.alternate_screen(screen.ptr) {
			prefix = append(prefix, screen.replayRows(4)...)
			// 1049 saves the shell cursor on entry. Legacy 47 and 1047
			// programs save it themselves with DECSC before switching.
			prefix = append(prefix, "\x1b7"...)
		}
	}
	// Apply the saved state after switching buffers and before restoring
	// tab stops, cells, margins and the live cursor. An alternate screen
	// inherits the shell rendition on entry.
	if alternate || len(saved) != 0 || style != 0 {
		if i := bytes.Index(result, []byte("\x1b[3g")); i >= 0 {
			prefix = append(prefix, result[:i]...)
			if alternate {
				prefix = append(prefix, "\x1b[0m"...)
			}
			prefix = append(prefix, saved...)
			if style != 0 {
				prefix = append(prefix, '\x1b', '[', '0'+byte(style), ' ', 'q')
			}
			result = result[i:]
		}
	}
	return append(prefix, result...), alternate
}
func newScreen(cols, rows int) *ghostScreen {
	return &ghostScreen{ptr: C.create_vt(C.int(cols), C.int(rows))}
}
func (g *ghostScreen) write(data []byte) {
	if g.ptr != nil && len(data) > 0 {
		C.ghostty_terminal_vt_write(g.ptr, (*C.uint8_t)(unsafe.Pointer(&data[0])), C.size_t(len(data)))
	}
}
func (g *ghostScreen) atGround() bool {
	return g.ptr == nil || bool(C.vt_ground(g.ptr))
}
func (g *ghostScreen) writeUntilGround(data []byte) (int, bool) {
	var consumed C.size_t
	ok := C.write_until_ground(g.ptr, (*C.uint8_t)(unsafe.Pointer(&data[0])), C.size_t(len(data)), &consumed)
	return int(consumed), bool(ok)
}
func (g *ghostScreen) updateGeometry(cols, rows, width, height int) {
	if r := g.replies; r != nil {
		r.size = C.GhosttySizeReportSize{columns: C.uint16_t(cols), rows: C.uint16_t(rows), cell_width: C.uint32_t(width), cell_height: C.uint32_t(height)}
	}
}
func (g *ghostScreen) resize(cols, rows int) {
	g.resizeCells(cols, rows, 8, 16)
}
func (g *ghostScreen) resizeCells(cols, rows, width, height int) {
	if g.ptr != nil {
		g.updateGeometry(cols, rows, width, height)
		C.ghostty_terminal_resize(g.ptr, C.uint16_t(cols), C.uint16_t(rows), C.uint32_t(width), C.uint32_t(height))
	}
}
func (g *ghostScreen) free() {
	g.mouse.free()
	if g.ptr != nil {
		C.ghostty_terminal_free(g.ptr)
		g.ptr = nil
	}
	C.free(unsafe.Pointer(g.replies))
	g.replies = nil
}
func (g *ghostScreen) render(mode int) []byte { return g.formatRows(mode, false) }

func (g *ghostScreen) formatRows(mode int, unwrap bool) []byte {
	var data *C.uint8_t
	var n C.size_t
	if g.ptr == nil || C.render_vt(g.ptr, C.int(mode), C.bool(unwrap), &data, &n) != 0 {
		return nil
	}
	defer C.ghostty_free(nil, data, n)
	return C.GoBytes(unsafe.Pointer(data), C.int(n))
}
func (g *ghostScreen) capturePosition() (history, x, y int, valid bool) {
	if g == nil || g.ptr == nil {
		return
	}
	var lines C.size_t
	var col, row C.uint16_t
	C.capture_position(g.ptr, &lines, &col, &row)
	return int(lines), int(col), int(row), true
}

func (b *Block) scrollViewport(rows int) {
	C.scroll_viewport(b.ghost.ptr, false, C.intptr_t(rows))
}

func (b *Block) followOutput() {
	C.scroll_viewport(b.ghost.ptr, true, 0)
}

func (b *Block) viewportTop() int {
	var bar C.GhosttyTerminalScrollbar
	C.ghostty_terminal_get(b.ghost.ptr, C.GHOSTTY_TERMINAL_DATA_SCROLLBAR, unsafe.Pointer(&bar))
	return int(bar.offset)
}

func (b *Block) mouseLink(at captureCell) string {
	var n C.size_t
	if C.link_at(b.ghost.ptr, C.uint16_t(at.x), C.uint32_t(at.y), nil, 0, &n) != C.GHOSTTY_OUT_OF_SPACE || n == 0 || n > 1<<20 {
		return ""
	}
	buf := make([]byte, int(n))
	if C.link_at(b.ghost.ptr, C.uint16_t(at.x), C.uint32_t(at.y), (*C.uint8_t)(&buf[0]), n, &n) != C.GHOSTTY_SUCCESS {
		return ""
	}
	return string(buf[:n])
}

func (g *ghostScreen) captureArea(opts captureOptions) (string, bool) {
	if g == nil || g.ptr == nil {
		return "", false
	}
	var data *C.uint8_t
	var n C.size_t
	if C.capture_vt(g.ptr, C.int(opts.mode), C.bool(opts.trim), C.bool(opts.unwrap), C.GhosttyFormatterExtras(opts.extras), C.bool(opts.selected), C.bool(opts.rect), C.int(opts.clicks),
		C.uint16_t(opts.start.x), C.uint32_t(opts.start.y), C.uint16_t(opts.end.x), C.uint32_t(opts.end.y), &data, &n) != 0 {
		return "", false
	}
	if data == nil {
		return "", n == 0
	}
	defer C.ghostty_free(nil, data, n)
	return C.GoStringN((*C.char)(unsafe.Pointer(data)), C.int(n)), true
}
