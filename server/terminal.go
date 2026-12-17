package main

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"log/slog"
	"maps"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/charmbracelet/x/vt"
	"github.com/creack/pty"
)

const onboarding = "com.superlogical.onboarding"
const terminal = "com.superlogical.terminal"

type Block struct {
	servicePrincipal                string
	exclusiveUpload                 bool // transient file block for a Finder drop
	plugin                          *pluginBlock
	PluginMethods                   []string `json:"plugin_methods,omitempty"`
	audio                           *audioPipe
	forward                         *forwarding
	agentPath                       string
	Step                            string `json:"step,omitempty"`
	Generation                      int    `json:"generation,omitempty"`
	clip                            clip
	focusOut, layoutFocusOut        bool
	ports                           portWatch
	theme                           *terminalTheme
	themes                          map[string]*terminalTheme
	Progress                        *int   `json:"progress,omitempty"`
	StatusApp                       string `json:"app,omitempty"`
	StatusPID                       int    `json:"status_pid,omitempty"`
	StatusTitle                     string `json:"status_title,omitempty"`
	StatusUpdatedAt                 string `json:"status_updated_at,omitempty"`
	RecordCount                     int    `json:"status_count,omitempty"`
	StatusRows                      []M    `json:"status_rows,omitempty"`
	blobs                           []blob
	nextBlob, cellWidth, cellHeight int
	token                           string
	resume                          *Resume
	restart                         *savedProgram
	resumeView                      M
	Placement                       string `json:"placement"`
	waiters                         []string
	takers                          []string
	claimEpoch                      uint64
	gridVersion                     uint64
	desired                         map[string]terminalSizeRequest
	ID                              string              `json:"block_id"`
	Session                         string              `json:"session_id"`
	Window                          string              `json:"window_id,omitempty"`
	Layer                           string              `json:"layer_id,omitempty"`
	Creator                         string              `json:"creator_name"`
	Flavor                          string              `json:"flavor"`
	Host                            string              `json:"host_id"`
	Label                           string              `json:"label"`
	Cwd                             string              `json:"cwd"`
	Program                         string              `json:"program"`
	Foreground                      *foregroundIdentity `json:"foreground,omitempty"`
	processGeneration               uint64
	nextProcessCheck                time.Time
	Title                           string `json:"title"`
	State                           string `json:"state"`
	Message                         string `json:"message"`
	Exited                          bool   `json:"exited"`
	ExitCode                        int    `json:"exit_code"`
	Cols                            int    `json:"cols"`
	Rows                            int    `json:"rows"`
	PID                             int    `json:"pid"`
	argv0, reportedPWD              string
	TitleProgram                    M `json:"title_owner,omitempty"`
	pwdProgram                      M
	Owner                           string `json:"owner,omitempty"`
	pty                             *os.File
	vt                              *vt.Emulator
	ghost                           *ghostScreen
	channels                        map[*dataChannel]bool
	metadataPending                 bool
	input                           chan []byte
	done                            chan struct{}
	records                         map[string]M
	autoClose                       bool
	closed, held                    bool
	responders                      atomic.Int32
}

func (b *Block) kill() {
	if b.closed {
		return
	}
	b.closed = true
	b.removeAgentLink()
	b.endAudio()
	if b.forward != nil {
		b.forward.close()
	}
	if b.Creator != terminal {
		return
	}
	b.ghost.free()
	b.finishStreams("")
	if !b.Exited {
		syscall.Kill(-b.PID, syscall.SIGHUP)
	}
	b.pty.Close()
	b.vt.Close()
}
func (b *Block) write(data []byte) error {
	if b.Exited || b.closed {
		return fmt.Errorf("terminal exited")
	}
	select {
	case b.input <- data:
		return nil
	default:
		return fmt.Errorf("terminal input queue full")
	}
}

// TIOCGWINSZ reports total pixel dimensions, each in an unsigned short.
// Applications can read these before a client has attached to the shell.
func ptyGrid(cols, rows, width, height int) *pty.Winsize {
	return &pty.Winsize{
		Cols: uint16(cols), Rows: uint16(rows),
		X: uint16(min(cols*width, 65535)), Y: uint16(min(rows*height, 65535)),
	}
}

func (b *Block) resize(cols, rows, width, height int) error {
	if cols < 1 || rows < 1 || cols > 1024 || rows > 512 {
		return fmt.Errorf("invalid terminal size")
	}
	resized := b.Cols != cols || b.Rows != rows
	if !b.Exited && (resized || b.cellWidth != width || b.cellHeight != height) {
		if err := pty.Setsize(b.pty, ptyGrid(cols, rows, width, height)); err != nil {
			return err
		}
	}
	if resized {
		b.Cols = cols
		b.Rows = rows
		b.gridVersion++
		b.vt.Resize(cols, rows)
	}
	b.cellWidth, b.cellHeight = width, height
	b.ghost.resizeCells(cols, rows, width, height)
	b.flushReplies()
	return nil
}
func (b *Block) format(ansi, active bool) string {
	if !active {
		mode := 0
		if ansi {
			mode = 1
		}
		if data := b.ghost.render(mode); data != nil {
			return string(data)
		}
	}
	var buf strings.Builder
	if !active {
		for _, line := range b.vt.Scrollback().Lines() {
			if ansi {
				buf.WriteString(line.Render())
			} else {
				buf.WriteString(line.String())
			}
			buf.WriteByte('\n')
		}
	}
	if ansi {
		buf.WriteString(b.vt.Render())
	} else {
		buf.WriteString(b.vt.String())
	}
	return buf.String()
}

// Delete only the rows above the edit line, preserving attributes, the
// cursor column and any text below it. Apply the same edit to every viewer.
func (b *Block) clearSequence() string {
	if b.alternateScreen() {
		return ""
	}
	_, _, row, native := b.ghost.capturePosition()
	if !native {
		row = b.vt.CursorPosition().Y
	}
	if row == 0 {
		return "\x1b[3J"
	}
	return fmt.Sprintf("\x1b7\x1b[H\x1b[%dM\x1b8\x1b[%dA\x1b[3J", row, row)
}

func (b *Block) snapshot(size terminalSizeRequest) []byte {
	// A spectator's geometry must never resize the owner's live PTY.
	alternate := b.alternateScreen()
	if alternate || b.ghost.needsCursorReplay() || size.cols > 0 && size.rows > 0 && (size.cols != b.Cols || size.rows != b.Rows) {
		if data := replaySnapshot(b.ghost.render(3), size); data != nil {
			return data
		}
	}
	if data := b.ghost.replay(); len(data) > 0 {
		return append([]byte("\x1bc"), data...)
	}
	pos := b.vt.CursorPosition()
	mode := "\x1bc" + b.ghost.fallbackScreen(alternate)
	// The portable snapshot rebuilds the screen from cells. A client
	// joining later still needs the program's focus-reporting opt-in.
	if enabled, _ := b.ghost.mode(1004); enabled {
		mode += "\x1b[?1004h"
	}
	content := strings.ReplaceAll(b.format(true, alternate), "\n", "\r\n")
	cursor := fmt.Sprintf("\x1b[0m\x1b[%d;%dH", pos.Y+1, pos.X+1)
	if b.vt.CursorHidden() {
		cursor += "\x1b[?25l"
	}
	return []byte(mode + content + cursor + b.ghost.fallbackCursor())
}

var statusID = regexp.MustCompile(`^[A-Za-z0-9_.+-]{1,32}(/[A-Za-z0-9_.+-]{1,32}){0,7}$`)
var statusValue = regexp.MustCompile(`^[A-Za-z0-9_.,+/=-]*$`)

func (b *Block) statusRecord(id string) M {
	record := maps.Clone(b.records[id])
	for {
		if app := str(b.records[id], "app"); app != "" {
			record["effective_app"] = app
			break
		}
		if id == "" {
			break
		}
		if i := strings.LastIndexByte(id, '/'); i >= 0 {
			id = id[:i]
		} else {
			id = ""
		}
	}
	return record
}

func (d *Server) terminalEvents(b *Block) func(string, M) {
	return func(name string, p M) {
		if b.held {
			return
		}
		p["block_id"] = b.ID
		p["session_id"] = b.Session
		p["creator_name"] = terminal
		d.event("terminal."+name, p)
	}
}

func (b *Block) status(body string) bool {
	return b.reportStatus(body, nil)
}

func (b *Block) reportStatus(body string, emit func(string, M)) bool {
	if len(body) > 4086 {
		return false
	}
	m := M{}
	for _, pair := range strings.Split(body, ":") {
		k, v, ok := strings.Cut(pair, "=")
		k = strings.TrimSpace(k)
		v = strings.TrimSpace(v)
		if len(k) > 16 {
			return false
		}
		if !ok || !statusValue.MatchString(v) {
			continue
		}
		switch k {
		case "msg", "title":
			limit := 2048
			if k == "title" {
				limit = 192
			}
			if len(v) > base64.StdEncoding.EncodedLen(limit) {
				return false
			}
			text, valid := decodedText(v)
			data := []byte(text)
			if !valid || len(data) > limit || !utf8.Valid(data) || strings.IndexFunc(string(data), unicode.IsControl) >= 0 {
				return false
			}
			m[k] = string(data)
		case "id":
			if len(v) > 128 || !statusID.MatchString(v) {
				return false
			}
			m[k] = v
		case "app":
			if len(v) > 32 {
				return false
			}
			if statusID.MatchString(v) && !strings.Contains(v, "/") {
				m[k] = v
			}
		case "state":
			m[k] = v
		case "kind":
			if v == "permission" || v == "question" || v == "auth" {
				m[k] = v
			}
		case "progress":
			if n, err := strconv.Atoi(v); err == nil && n >= 0 && n <= 100 {
				m[k] = n
			}
		}
	}
	key := str(m, "id")
	var removed []string
	switch str(m, "state") {
	case "clear":
		for k := range b.records {
			if k == key || key == "" || strings.HasPrefix(k, key+"/") {
				delete(b.records, k)
				removed = append(removed, k)
			}
		}
	case "idle", "blocked", "done", "working", "error":
		// Progress belongs to active work. Only a blocked program has
		// an outstanding permission, question or authentication prompt.
		if m["state"] != "blocked" {
			delete(m, "kind")
			if m["state"] != "working" {
				delete(m, "progress")
			}
		}
		if len(b.records) >= 256 && b.records[key] == nil {
			oldest := ""
			age := ""
			for k, r := range b.records {
				if age == "" || str(r, "updated_at") < age {
					oldest = k
					age = str(r, "updated_at")
				}
			}
			delete(b.records, oldest)
		}
		if owner := b.reportingProgram(); owner != nil {
			m["owner"] = owner
			if b.Foreground == nil || owner["pid"] != b.Foreground.PID {
				b.nextProcessCheck = time.Time{}
			}
		}
		m["updated_at"] = time.Now().UTC().Format(time.RFC3339Nano)
		b.records[key] = m
	default:
		return false
	}
	b.summarize()
	if emit != nil {
		if str(m, "state") != "clear" {
			emit("program_status_changed", M{"id": key, "reason": "report", "record": b.statusRecord(key)})
		} else if len(removed) > 0 {
			slices.Sort(removed)
			emit("program_status_removed", M{"ids": removed, "reason": "clear"})
		}
	}
	return true
}

// Preserve the task hierarchy for desktop previews without copying process
// owners or the entire status history into every snapshot. A single report
// already fits in the block summary. Leave the full program_status API intact.
func desktopStatusRows(records []M) []M {
	if len(records) < 2 {
		return nil
	}
	slices.SortFunc(records, func(a, b M) int { return strings.Compare(str(a, "id"), str(b, "id")) })
	rows := make([]M, min(len(records), 8))
	for i := range rows {
		rows[i] = fields(records[i], "id state progress app effective_app title msg")
	}
	return rows
}

// RFC 3339 strings with different offsets or fractional widths don't sort
// chronologically. Compare only on equal priority, including on Rex hosts.
func newerStatus(candidate, current string) bool {
	if current == "" {
		return candidate != ""
	}
	a, e1 := time.Parse(time.RFC3339Nano, candidate)
	b, e2 := time.Parse(time.RFC3339Nano, current)
	return e1 == nil && (e2 != nil || a.After(b))
}

func (b *Block) summarize() {
	rank := map[string]int{"blocked": 5, "error": 4, "working": 3, "done": 2, "idle": 1}
	b.State = ""
	b.Message = ""
	b.Progress = nil
	b.StatusApp = ""
	b.StatusPID = 0
	b.StatusTitle = ""
	b.RecordCount = len(b.records)
	b.StatusRows = nil
	if b.RecordCount > 1 {
		records := make([]M, 0, b.RecordCount)
		for id := range b.records {
			records = append(records, b.statusRecord(id))
		}
		b.StatusRows = desktopStatusRows(records)
	}
	newest := ""
	for key, record := range b.records {
		if s := str(record, "state"); rank[s] > rank[b.State] || (rank[s] == rank[b.State] && newerStatus(str(record, "updated_at"), newest)) {
			newest = str(record, "updated_at")
			b.StatusTitle = str(record, "title")
			b.StatusApp = str(record, "app")
			b.StatusPID, _ = obj(record, "owner")["pid"].(int)
			b.Progress = nil
			if n, yes := record["progress"].(int); yes {
				b.Progress = &n
			}
			for key != "" && b.StatusApp == "" {
				if i := strings.LastIndexByte(key, '/'); i >= 0 {
					key = key[:i]
				} else {
					key = ""
				}
				b.StatusApp = str(b.records[key], "app")
			}
			b.State = s
			b.Message = first(str(record, "msg"), str(record, "title"))
		}
	}
	b.StatusUpdatedAt = newest
}
func (b *Block) prompt() []string {
	var removed []string
	for k, v := range b.records {
		if s := str(v, "state"); s == "blocked" || s == "working" {
			delete(b.records, k)
			removed = append(removed, k)
		}
	}
	b.summarize()
	slices.Sort(removed)
	return removed
}
func (d *Server) spawn(b *Block, o M) error {
	b.focusOut = b.layoutFocusOut
	b.Cwd = expand(b.Cwd)
	if info, err := os.Stat(b.Cwd); err != nil || !info.IsDir() {
		b.Cwd = home()
	}
	sh := first(str(o, "shell"), os.Getenv("SHELL"), "/bin/sh")
	args := []string{}
	for _, v := range list(o, "command") {
		a, ok := v.(string)
		if !ok {
			return fmt.Errorf("command must be a list of strings")
		}
		args = append(args, a)
	}
	if c := str(o, "command"); c != "" {
		args = []string{"/bin/sh", "-c", c}
	}
	interactive := len(args) == 0
	if interactive {
		if flag(o, "interactive", false) {
			return fmt.Errorf("--interactive requires a command")
		}
		if sh == "none" {
			sh = first(os.Getenv("SHELL"), "/bin/sh")
		}
		args = []string{sh}
		if flag(o, "login", true) {
			args = append(args, "-l")
		}
	}
	if args[0] == "" {
		return fmt.Errorf("empty executable")
	}
	b.Program = filepath.Base(args[0])
	originalCommand := args[0]
	if !interactive {
		var e error
		args, e = shellCommand(sh, args, o)
		if e != nil {
			return e
		}
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	// macOS can return the Homebrew or dist symlink used to start us.
	// Look up shell hooks and companion commands beside the actual helper.
	if resolved, err := filepath.EvalSymlinks(exe); err == nil {
		exe = resolved
	}
	// A typed resume plan can only be supplied by the local snapshot loader.
	resuming, _ := o["resumeProgram"].(*savedProgram)
	if resuming != nil {
		args = resumeShellArgs(sh, exe)
	}
	policy := obj(o, "exit")
	b.autoClose = flag(policy, "on_completion", true)
	threshold := num(policy, "quick_exit_threshold_ms", 250)
	if threshold < 0 || threshold > 4294967295 || threshold != float64(int64(threshold)) {
		return fmt.Errorf("invalid quick exit threshold")
	}
	quick := time.Duration(threshold) * time.Millisecond
	command := exec.Command(args[0], args[1:]...)
	command.Dir = b.Cwd
	bin := filepath.Dir(exe)
	env := []string{}
	overrides := obj(o, "env")
	removed := func(key string) bool {
		v, exists := overrides[key]
		return exists && (v == false || v == nil)
	}
	for _, v := range os.Environ() {
		k, _, _ := strings.Cut(v, "=")
		if removed(k) || strings.HasPrefix(k, "REX_") || strings.HasPrefix(k, "GHOSTTY_") || k == "ZDOTDIR" || k == "OSC7577_TOKEN" || k == restartVariable {
			continue
		}
		env = append(env, v)
	}
	env = append(env, "TERM="+terminalType(), "COLORTERM=truecolor", "TERM_PROGRAM=Saurus", "SAURUS_BLOCK="+b.ID, "PATH="+bin+":"+os.Getenv("PATH"))
	if ctx := rexdContext(originalCommand); ctx != nil {
		ctx["REX_BLOCK"], ctx["REX_SESSION"] = b.ID, b.Session
		if dir, err := d.rexdTemp(); err != nil {
			return err
		} else if dir != "" {
			ctx["TMPDIR"] = dir
		}
		for k, v := range ctx {
			if !removed(k) {
				env = append(env, k+"="+v)
			}
		}
	}
	if _, specified := overrides["BROWSER"]; !specified && os.Getenv("BROWSER") == "" && os.Getenv("SAURUS_BROWSER") != "off" {
		if st, e := os.Stat(filepath.Join(bin, "saurus-open")); e == nil && st.Mode().IsRegular() && st.Mode().Perm()&0111 != 0 {
			env = append(env, "BROWSER=saurus-open")
		}
	}
	zshDir := filepath.Join(bin, "../Resources/GhosttyKit_GhosttyTerminal.bundle/Contents/Resources/Ghostty/shell-integration/zsh")
	if _, e := os.Stat(filepath.Join(zshDir, ".zshenv")); interactive && b.Program == "zsh" && e == nil {
		if orig, ok := os.LookupEnv("ZDOTDIR"); ok {
			env = append(env, "GHOSTTY_ZSH_ZDOTDIR="+orig)
		}
		env = append(env, "ZDOTDIR="+zshDir, "GHOSTTY_SHELL_FEATURES=title")
	} else if orig, ok := os.LookupEnv("ZDOTDIR"); ok {
		env = append(env, "ZDOTDIR="+orig)
	}
	for k, v := range overrides {
		if k == "OSC7577_TOKEN" {
			continue
		}
		if k == "" || strings.ContainsAny(k, "=\x00") {
			return fmt.Errorf("invalid environment key")
		}
		if v != false && v != nil {
			env = append(env, k+"="+fmt.Sprint(v))
		}
	}
	if resuming != nil {
		payload := M{"program_path": resuming.ProgramPath, "command": resuming.Command, "cwd": resuming.Cwd, "env": resuming.Env, "review": resuming.Review, "helper": exe}
		env = append(env, restartVariable+"="+string(encoded(payload)))
	}
	if !d.opts.noRestore && os.Geteuid() != 0 {
		b.token = newToken()
		env = append(env, "OSC7577_TOKEN="+b.token)
	}
	// Explicit environment overrides and removals belong to the caller.
	if _, specified := overrides["SSH_AUTH_SOCK"]; !specified {
		if err := d.agents.terminal(b, b.Session); err != nil {
			slog.Warn("terminal starting without session agent forwarding", "error", err)
		} else {
			env = append(env, "SSH_AUTH_SOCK="+b.agentPath)
		}
	}
	command.Env = env
	dims := measuredGrid(obj(o, "size"), b.Cols, b.Rows)
	if dims.width == 0 {
		dims.width, dims.height = 8, 16
	}
	started := time.Now()
	f, err := pty.StartWithSize(command, ptyGrid(b.Cols, b.Rows, dims.width, dims.height))
	if err != nil {
		b.removeAgentLink()
		return err
	}
	b.PID = command.Process.Pid
	b.Foreground = nil
	b.argv0 = args[0]
	b.reportedPWD = ""
	b.TitleProgram, b.pwdProgram = nil, nil
	b.themes = map[string]*terminalTheme{}
	b.desired = map[string]terminalSizeRequest{}
	b.cellWidth, b.cellHeight = dims.width, dims.height
	b.pty = f
	b.ports = portWatch{}
	b.ghost = newScreen(b.Cols, b.Rows)
	b.vt = vt.NewEmulator(b.Cols, b.Rows)
	b.vt.SetScrollbackSize(10000)
	b.input = make(chan []byte, 512)
	b.done = make(chan struct{})
	b.records = map[string]M{}
	event := d.terminalEvents(b)
	b.trackModes()
	b.vt.SetCallbacks(vt.Callbacks{
		Title: func(title string) {
			if len(title) >= 4096 {
				return
			}
			owner := b.reportingProgram()
			if b.Title == title && b.TitleProgram["pid"] == owner["pid"] && b.TitleProgram["name"] == owner["name"] {
				return
			}
			b.Title, b.TitleProgram = title, owner
			event("title_changed", M{"title": title, "owner": owner})
		},
		WorkingDirectory: func(path string) {
			raw := path
			if u, e := url.Parse(path); e == nil && u.Scheme == "file" {
				path = u.Path
			}
			if filepath.IsAbs(path) && (raw != b.reportedPWD || path != b.Cwd) {
				b.Cwd = path
				if !strings.HasPrefix(raw, "file:") {
					raw = (&url.URL{Scheme: "file", Path: path}).String()
				}
				b.reportedPWD = raw
				b.pwdProgram = b.reportingProgram()
				event("pwd_changed", M{"pwd": raw, "owner": b.pwdProgram})
			}
		},
		Bell: func() { event("bell", M{}) },
	})
	registerTerminalReports(b.vt, event, d.progressReporter(b, event))
	b.vt.RegisterOscHandler(52, func(data []byte) bool {
		if m, ok := b.clipboard(string(data)); ok {
			event("clipboard_written", m)
			return true
		}
		return false
	})
	b.vt.RegisterOscHandler(7577, func(data []byte) bool {
		if reason := b.report(strings.TrimPrefix(string(data), "7577;")); reason != "" {
			d.refreshProgram(b)
			event("program_resume_changed", resumeChange(reason, b.resumeView))
		}
		return true
	})
	b.registerProgramStatus(event)
	b.vt.RegisterOscHandler(133, func(data []byte) bool {
		if strings.HasPrefix(string(data), "133;A") {
			if ids := b.prompt(); len(ids) > 0 {
				event("program_status_removed", M{"ids": ids, "reason": "prompt"})
			}
		}
		return true
	})
	go func() {
		for {
			select {
			case data := <-b.input:
				if _, err := f.Write(data); err != nil {
					return
				}
			case <-b.done:
				return
			}
		}
	}()
	// Always drain the secondary parser. Only portable builds need its
	// replies when there is no native desktop answering the terminal.
	primaryReplies := b.ghost.handlesReplies()
	go func() {
		buf := make([]byte, 4096)
		for {
			n, e := b.vt.Read(buf)
			if e != nil {
				return
			}
			if !primaryReplies && b.responders.Load() == 0 {
				b.writeReply(buf[:n])
			}
		}
	}()
	go func() {
		defer close(b.done)
		buf := make([]byte, 32768)
		for {
			n, e := f.Read(buf)
			if n > 0 {
				// A parser fault on one chunk must not end the process
				// or leave the server lock held for every other pane.
				func() {
					d.Lock()
					defer d.Unlock()
					defer survive("terminal output")
					if !b.closed {
						before := b.State
						b.consumePTY(buf[:n])
						d.output(b, buf[:n])
						if b.State != before && (b.State == "done" || b.State == "idle" && before == "working") {
							d.previewCompletion(b)
						}
					}
				}()
			}
			if e != nil {
				break
			}
		}
		command.Wait()
		elapsed := time.Since(started)
		d.Lock()
		defer d.Unlock()
		b.Exited = true
		b.removeAgentLink()
		b.ExitCode = command.ProcessState.ExitCode()
		f.Close()
		if !b.closed && !d.stopping && !b.ghost.atGround() {
			// No more bytes will arrive to complete the sequence. CAN
			// returns the local screen and viewers to ground and flushes
			// any deferred resize/theme before the final status marker.
			cancel := []byte{0x18}
			b.writeVT(cancel)
			b.writeEmulator(cancel)
			d.output(b, cancel)
		}
		b.vt.Close()
		if b.closed || d.stopping {
			return
		}
		b.resume, b.restart, b.resumeView = nil, nil, nil
		b.prompt()
		d.recordExit(b)
		exit := M{"exit_code": b.ExitCode}
		if b.ExitCode != 0 {
			exit["error"] = command.ProcessState.String()
		}
		if len(b.channels) > 0 {
			b.publishMetadata(b.exitMetadata(), false)
		}
		event("child_exited", exit)
		if b.autoClose && (b.ExitCode == 0 || elapsed >= quick) {
			if s := d.session(b.Session); s != nil {
				closed := closedEvent(s.ID, b, "exit")
				if s.detached(b.ID) != nil {
					s.Detached = remove(s.Detached, b)
					d.discard([]string{b.ID})
					d.event("block_closed", closed)
				} else if w := s.window(b.ID); w != nil {
					previous := s.Active
					d.closeBlock(s, w, b.ID, nil, true)
					d.afterClose(s, w, previous, []M{closed})
				}
			}
		}
	}()
	if t := str(o, "initial_input"); t != "" {
		b.write([]byte(t))
	}
	return nil
}

const programStatusReply = "\x1b]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\x1b\\"

func (b *Block) registerProgramStatus(event func(string, M)) {
	b.vt.RegisterOscHandler(7501, func(data []byte) bool {
		body := strings.TrimPrefix(string(data), "7501;")
		if body == "?" {
			b.writeReply([]byte(programStatusReply))
		} else {
			b.reportStatus(body, event)
		}
		return true
	})
}

// Pi probes keyboard support, program status and device attributes in one
// write. It treats the device attributes reply as the end of negotiation.
// Ghostty answers the first and last, while the OSC handler above answers
// the middle one. Let both parsers finish a possible probe before feeding
// later bytes to Ghostty. Only the parser decides whether to send a reply.
func (b *Block) consumePTY(data []byte) {
	start := 0
	for pos := 0; pos < len(data); {
		i := bytes.IndexAny(data[pos:], "\a\\")
		if i < 0 {
			break
		}
		pos += i + 1
		probe := "\x1b]7501;?\x1b\\"
		if data[pos-1] == '\a' {
			probe = "\x1b]7501;?\a"
		}
		// The beginning of the sequence may be in the previous PTY read.
		if bytes.HasSuffix([]byte(probe), data[max(0, pos-len(probe)):pos]) {
			b.writeVT(data[start:pos])
			b.writeEmulator(data[start:pos])
			start = pos
		}
	}
	if start < len(data) {
		b.writeVT(data[start:])
		b.writeEmulator(data[start:])
	}
}

func (b *Block) writeReply(data []byte) {
	select {
	case b.input <- append([]byte(nil), data...):
	default:
	}
}
func keyBytes(key string) string {
	keys := map[string]string{"enter": "\r", "return": "\r", "tab": "\t", "escape": "\x1b", "esc": "\x1b", "backspace": "\x7f", "space": " ", "up": "\x1b[A", "down": "\x1b[B", "left": "\x1b[D", "right": "\x1b[C", "home": "\x1b[H", "end": "\x1b[F", "delete": "\x1b[3~", "pageup": "\x1b[5~", "pagedown": "\x1b[6~"}
	if v, ok := keys[strings.ToLower(key)]; ok {
		return v
	}
	if strings.HasPrefix(key, "ctrl+") && len(key) == 6 {
		return string([]byte{key[5] & 31})
	}
	if strings.HasPrefix(key, "alt+") {
		return "\x1b" + keyBytes(key[4:])
	}
	return key
}
