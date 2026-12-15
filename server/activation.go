package main

import (
	"fmt"
	"net"
	"os"
	"strconv"
	"syscall"
)

// Accept a single systemd socket. An inherited listener belongs to its
// manager, including its pathname, across service restarts.
func inheritedListener(path string) (net.Listener, error) {
	if os.Getenv("LISTEN_PID") != strconv.Itoa(os.Getpid()) {
		return nil, nil
	}
	count := os.Getenv("LISTEN_FDS")
	for _, key := range []string{"LISTEN_PID", "LISTEN_FDS", "LISTEN_FDNAMES"} {
		os.Unsetenv(key)
	}
	if count != "1" {
		return nil, fmt.Errorf("expected exactly one socket from the service manager")
	}
	file := os.NewFile(3, "saurus.socket")
	if file == nil {
		return nil, fmt.Errorf("missing service socket")
	}
	defer file.Close()
	listener, e := net.FileListener(file)
	if e != nil {
		return nil, e
	}
	unix, ok := listener.(*net.UnixListener)
	if !ok || unix.Addr().Network() != "unix" || unix.Addr().String() != path {
		listener.Close()
		return nil, fmt.Errorf("expected a Unix stream listener at %s", path)
	}
	unix.SetUnlinkOnClose(false)
	return unix, nil
}

func controlListener(sock string) (net.Listener, error) {
	if listener, err := inheritedListener(sock); listener != nil || err != nil {
		return listener, err
	}
	if st, e := os.Lstat(sock); e == nil {
		if st.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("refusing to replace non-socket path")
		}
		if c, e := net.Dial("unix", sock); e == nil {
			c.Close()
			return nil, fmt.Errorf("socket in use")
		}
		if e = os.Remove(sock); e != nil {
			return nil, e
		}
	}
	mask := syscall.Umask(0077)
	defer syscall.Umask(mask)
	return net.Listen("unix", sock)
}
