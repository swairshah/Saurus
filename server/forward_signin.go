package main

import (
	"context"
	"net"
	"sync/atomic"
	"time"
)

// Relay callback traffic unchanged. Only the byte counts matter here. A
// browser preconnect or a failed dial must not end a pending sign-in.
type signInConn struct {
	net.Conn
	request atomic.Bool
	traffic chan<- struct{}
}

func (c *signInConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 {
		c.request.Store(true)
	}
	return n, err
}

func (c *signInConn) Write(p []byte) (int, error) {
	n, err := c.Conn.Write(p)
	if n > 0 && c.request.Load() {
		select {
		case c.traffic <- struct{}{}:
		default:
		}
	}
	return n, err
}

func (c *signInConn) CloseWrite() error {
	if h, ok := c.Conn.(interface{ CloseWrite() error }); ok {
		return h.CloseWrite()
	}
	return nil
}

// Leave a brief window for redirects and assets after the callback answers.
// An abandoned flow has a hard deadline even if the peer keeps writing.
func watchSignIn(ctx context.Context, stop context.CancelFunc, traffic <-chan struct{}, lifetime, idle time.Duration) {
	limit := time.NewTimer(lifetime)
	defer limit.Stop()
	var quiet *time.Timer
	var expired <-chan time.Time
	for {
		select {
		case <-ctx.Done():
			return
		case <-limit.C:
			stop()
			return
		case <-expired:
			stop()
			return
		case <-traffic:
			if quiet == nil {
				quiet = time.NewTimer(idle)
				defer quiet.Stop()
				expired = quiet.C
			} else {
				quiet.Reset(idle)
			}
		}
	}
}
