package main

import (
	"crypto/rand"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"
)

// Sparkle requires HTTP(S) enclosures. The development build can also use a
// signed feed alongside the app, without a permanent listener or an account.
// The parent holds stdin open only for the lifetime of the update operation.
var updateArchive = regexp.MustCompile(`^Saurus(-[a-zA-Z0-9_.-]+)?\.zip$`)

func updateSource(dir string, lifetime io.Reader, out io.Writer) error {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer ln.Close()
	host := ln.Addr().String()
	prefix := "/" + rand.Text() + "/"
	httpd := &http.Server{
		ReadHeaderTimeout: 3 * time.Second,
		IdleTimeout:       15 * time.Second,
		MaxHeaderBytes:    8192,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			name, ok := strings.CutPrefix(r.URL.Path, prefix)
			if !ok || r.Host != host || (r.Method != "GET" && r.Method != "HEAD") ||
				(name != "appcast.xml" && !updateArchive.MatchString(name)) {
				http.NotFound(w, r)
				return
			}
			info, err := root.Lstat(name)
			if err != nil || !info.Mode().IsRegular() {
				http.NotFound(w, r)
				return
			}
			f, err := root.Open(name)
			if err != nil {
				http.NotFound(w, r)
				return
			}
			defer f.Close()
			if opened, err := f.Stat(); err != nil || !os.SameFile(info, opened) {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Cache-Control", "no-store")
			if name == "appcast.xml" {
				w.Header().Set("Content-Type", "application/xml")
			} else {
				w.Header().Set("Content-Type", "application/zip")
			}
			http.ServeContent(w, r, name, info.ModTime(), f)
		}),
	}
	if _, err := fmt.Fprintf(out, "http://%s%sappcast.xml\n", host, prefix); err != nil {
		return err
	}
	go func() {
		_, _ = io.Copy(io.Discard, lifetime)
		httpd.Close()
	}()
	err = httpd.Serve(ln)
	if err == http.ErrServerClosed {
		return nil
	}
	return err
}
