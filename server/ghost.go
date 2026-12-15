//go:build ghostty && cgo

package main

/*
#cgo darwin CFLAGS: -I${SRCDIR}/../.build/ghostty-vt.xcframework/macos-arm64_x86_64/Headers
#cgo darwin LDFLAGS: ${SRCDIR}/../.build/ghostty-vt.xcframework/macos-arm64_x86_64/libghostty-vt.a
#cgo !darwin pkg-config: libghostty-vt
#include <ghostty/vt.h>

static GhosttyTerminal create_vt(int cols, int rows) {
    GhosttyTerminal terminal = NULL;
    if (ghostty_terminal_new(NULL,&terminal,cols,rows) != GHOSTTY_SUCCESS) return NULL;
    size_t n = 1024 * 1024;
    ghostty_terminal_set(terminal,GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES,&n);
    size_t lines = 10000;
    ghostty_terminal_set(terminal,GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES,&lines);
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
static int read_mode(GhosttyTerminal t, int n) {
  GhosttyTerminalModeConfig c = { .mode = ghostty_mode_new(n,false) };
  if (ghostty_terminal_get(t,GHOSTTY_TERMINAL_DATA_MODE,&c)!=GHOSTTY_SUCCESS) return -1;
  return c.value;
}
static int render_vt(GhosttyTerminal terminal, int mode, uint8_t **data, size_t *len) {
    if (mode == 3) return ghostty_snapshot_encode_alloc(terminal,NULL,data,len);
    GhosttyFormatter formatter;
    if (ghostty_formatter_terminal_new(NULL,&formatter,terminal) != GHOSTTY_SUCCESS) return -1;
    GhosttyFormatterFormat format = mode;
    ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_EMIT,&format);
    if (mode == 1) {
        GhosttyFormatterExtras extras = GHOSTTY_FORMATTER_EXTRAS_ALL & ~GHOSTTY_FORMATTER_EXTRA_PALETTE;
        ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_EXTRAS,&extras);
        bool trim = false;
        ghostty_formatter_set(formatter,GHOSTTY_FORMATTER_OPT_TRIM,&trim);
    }
    int rc = ghostty_formatter_format_alloc(formatter,NULL,data,len);
    ghostty_formatter_free(formatter);
    return rc;
}
*/
import "C"
import "unsafe"

type ghostScreen struct{ ptr C.GhosttyTerminal }

func (g *ghostScreen) mode(n int) (bool, bool) {
	if g.ptr == nil {
		return false, false
	}
	v := C.read_mode(g.ptr, C.int(n))
	return v == 1, v >= 0
}
func (g *ghostScreen) theme(t *terminalTheme) {
	if g.ptr != nil {
		C.terminal_theme(g.ptr, (*C.int32_t)(unsafe.Pointer(&t.colors[0])), (*C.int32_t)(unsafe.Pointer(&t.palette[0])))
	}
}
func newScreen(cols, rows int) *ghostScreen {
	return &ghostScreen{C.create_vt(C.int(cols), C.int(rows))}
}
func (g *ghostScreen) write(data []byte) {
	if g.ptr != nil && len(data) > 0 {
		C.ghostty_terminal_vt_write(g.ptr, (*C.uint8_t)(unsafe.Pointer(&data[0])), C.size_t(len(data)))
	}
}
func (g *ghostScreen) resize(cols, rows int) {
	if g.ptr != nil {
		C.ghostty_terminal_resize(g.ptr, C.uint16_t(cols), C.uint16_t(rows), 8, 16)
	}
}
func (g *ghostScreen) free() {
	if g.ptr != nil {
		C.ghostty_terminal_free(g.ptr)
		g.ptr = nil
	}
}
func (g *ghostScreen) render(mode int) []byte {
	var data *C.uint8_t
	var n C.size_t
	if g.ptr == nil || C.render_vt(g.ptr, C.int(mode), &data, &n) != 0 {
		return nil
	}
	defer C.ghostty_free(nil, data, n)
	return C.GoBytes(unsafe.Pointer(data), C.int(n))
}
