package main

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// Cleanup must not unlink a replacement socket or file at the same path.
type forwardSocket struct {
	*net.UnixListener
	path string
	file os.FileInfo
}

func (l *forwardSocket) Close() error {
	err := l.UnixListener.Close()
	if err != nil {
		return err
	}
	if fi, e := os.Lstat(l.path); e == nil && os.SameFile(fi, l.file) {
		return os.Remove(l.path)
	}
	return nil
}

func listenForward(network, addr string) (net.Listener, error) {
	if network != "unix" {
		return net.Listen(network, addr)
	}
	if err := os.MkdirAll(filepath.Dir(addr), 0700); err != nil {
		return nil, err
	}
	fi, err := os.Lstat(addr)
	if err == nil {
		stat, ok := fi.Sys().(*syscall.Stat_t)
		if !ok || int(stat.Uid) != os.Geteuid() || fi.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("refusing to replace existing path %s", addr)
		}
		conn, dialErr := net.DialTimeout("unix", addr, time.Second)
		if dialErr == nil {
			conn.Close()
			return nil, fmt.Errorf("socket in use: %s", addr)
		}
		next, e := os.Lstat(addr)
		if !errors.Is(dialErr, syscall.ECONNREFUSED) || e != nil || !os.SameFile(fi, next) {
			return nil, fmt.Errorf("could not verify stale socket %s: %w", addr, dialErr)
		}
		if err := os.Remove(addr); err != nil {
			return nil, err
		}
	} else if !os.IsNotExist(err) {
		return nil, err
	}
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: addr, Net: "unix"})
	if err != nil {
		return nil, err
	}
	l.SetUnlinkOnClose(false)
	fi, err = os.Lstat(addr)
	if err != nil || fi.Mode()&os.ModeSocket == 0 {
		l.Close()
		return nil, fmt.Errorf("forward socket disappeared: %s", addr)
	}
	listener := &forwardSocket{l, addr, fi}
	if err := unix.Fchmodat(unix.AT_FDCWD, addr, 0600, unix.AT_SYMLINK_NOFOLLOW); err != nil {
		listener.Close()
		return nil, err
	}
	return listener, nil
}
