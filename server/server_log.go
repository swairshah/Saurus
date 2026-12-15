package main

import (
	"fmt"
	"io"
	"log/slog"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

func parseLogSize(value string) (int64, error) {
	text := strings.ToLower(strings.TrimSpace(value))
	scale := int64(1)
	for unit, m := range map[string]int64{"kib": 1 << 10, "mib": 1 << 20, "gib": 1 << 30, "kb": 1000, "mb": 1000000, "gb": 1000000000} {
		if strings.HasSuffix(text, unit) {
			scale = m
			text = strings.TrimSpace(strings.TrimSuffix(text, unit))
			break
		}
	}
	n, err := strconv.ParseInt(text, 10, 64)
	if err != nil || n < 0 || n > math.MaxInt64/scale {
		return 0, fmt.Errorf("invalid log size %q", value)
	}
	return n * scale, nil
}

func serverLogFile(dir string, flags int) (*os.File, error) {
	st, err := os.Lstat(dir)
	if err != nil {
		return nil, err
	}
	if !st.IsDir() || st.Mode().Perm()&0077 != 0 {
		return nil, fmt.Errorf("server directory must be private: %s", dir)
	}
	f, err := os.OpenFile(filepath.Join(dir, "server.log"), flags|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0600)
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 || info.Sys().(*syscall.Stat_t).Nlink != 1 {
		f.Close()
		return nil, fmt.Errorf("expected a private regular server log")
	}
	return f, nil
}

type detachedLog struct {
	mu       sync.Mutex
	file     *os.File
	maxBytes int64
}

func (l *detachedLog) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.maxBytes > 0 {
		st, e := l.file.Stat()
		if e != nil {
			return 0, e
		}
		if st.Size()+int64(len(p)) > l.maxBytes {
			if e = l.file.Truncate(0); e != nil {
				return 0, e
			}
		}
	}
	return l.file.Write(p)
}

func (l *detachedLog) reopen(dir string) error {
	next, e := serverLogFile(dir, os.O_CREATE|os.O_WRONLY|os.O_APPEND)
	if e != nil {
		return e
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	old := l.file
	l.file = next
	if old != nil {
		return old.Close()
	}
	return nil
}

func configureLogging(dir string, o serverOptions) (*detachedLog, error) {
	var dest io.Writer = os.Stderr
	var out *detachedLog
	if os.Getenv("SAURUS_DETACHED") == "1" {
		os.Unsetenv("SAURUS_DETACHED")
		out = &detachedLog{maxBytes: o.logSize}
		if err := out.reopen(dir); err != nil {
			return nil, err
		}
		dest = out
	}
	settings := &slog.HandlerOptions{Level: o.logLevel}
	var handler slog.Handler = slog.NewTextHandler(dest, settings)
	if o.logFormat == "json" {
		handler = slog.NewJSONHandler(dest, settings)
	}
	slog.SetDefault(slog.New(handler))
	return out, nil
}

// Scan backwards in fixed-size pages. Long lines and a large --all request
// don't need to fit in a scanner token or the client's memory.
func logOffset(f *os.File, size int64, lines int) (int64, error) {
	if lines == 0 {
		return size, nil
	}
	if lines < 0 {
		return 0, nil
	}
	buf := make([]byte, 8192)
	for end := size; end > 0; {
		start := max(0, end-int64(len(buf)))
		n, err := f.ReadAt(buf[:end-start], start)
		if err != nil && err != io.EOF {
			return 0, err
		}
		for i := n - 1; i >= 0; i-- {
			if buf[i] == '\n' && start+int64(i) < size-1 {
				lines--
				if lines == 0 {
					return start + int64(i) + 1, nil
				}
			}
		}
		end = start
	}
	return 0, nil
}

func serverRunning(dir string) bool {
	lock, err := os.OpenFile(filepath.Join(dir, "lock"), os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return false
	}
	defer lock.Close()
	err = syscall.Flock(int(lock.Fd()), syscall.LOCK_SH|syscall.LOCK_NB)
	return err == syscall.EWOULDBLOCK
}

func readLogs(options map[string]string, out io.Writer) error {
	dir := expand(first(options["--state-dir"], stateDir()))
	if host := first(options["-S"], options["--server"]); host != "" {
		if !strings.HasPrefix(host, "unix:///") {
			return fmt.Errorf("server logs are local only")
		}
		if options["--state-dir"] == "" {
			dir = filepath.Dir(strings.TrimPrefix(host, "unix://"))
		}
	}
	n, e := strconv.Atoi(first(options["--lines"], options["-n"], "200"))
	if e != nil || n < 0 {
		return fmt.Errorf("expected a nonnegative line count")
	}
	if options["--all"] == "true" {
		n = -1
	}
	f, e := serverLogFile(dir, os.O_RDONLY)
	if e != nil {
		return e
	}
	defer func() { f.Close() }()
	st, e := f.Stat()
	if e != nil {
		return e
	}
	offset, e := logOffset(f, st.Size(), n)
	if e != nil {
		return e
	}
	if _, e = f.Seek(offset, io.SeekStart); e != nil {
		return e
	}
	for {
		if _, e = io.Copy(out, f); e != nil {
			return e
		}
		if options["--follow"] != "true" {
			return nil
		}
		alive := serverRunning(dir)
		time.Sleep(125 * time.Millisecond)
		now, e := os.Lstat(filepath.Join(dir, "server.log"))
		if e == nil && !os.SameFile(st, now) {
			next, err := serverLogFile(dir, os.O_RDONLY)
			if err != nil {
				return err
			}
			f.Close()
			f = next
			st = now
		} else if e == nil {
			pos, err := f.Seek(0, io.SeekCurrent)
			if err != nil {
				return err
			}
			if pos > now.Size() {
				if _, err = f.Seek(0, io.SeekStart); err != nil {
					return err
				}
			}
		} else if !os.IsNotExist(e) {
			return e
		}
		if !alive {
			_, e = io.Copy(out, f)
			return e
		}
	}
}
