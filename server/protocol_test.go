package main

import (
	"fmt"
	"io"
	"log"
	"maps"
	"os"
	"strings"
	"testing"
)

func TestWrappedRequestErrorKeepsItsCode(t *testing.T) {
	wrapped := fmt.Errorf("while closing: %w", &requestError{"conflict", "busy", 409})
	failure, ok := asRequestError(wrapped)
	if !ok || failure.code != "conflict" || failure.status != 409 {
		t.Fatalf("wrapped request error was not found: %v %v", failure, ok)
	}
	if _, ok := asRequestError(fmt.Errorf("plain")); ok {
		t.Fatal("a plain error matched as a request error")
	}
	if status, ok := asExitStatus(fmt.Errorf("run: %w", exitStatus(3))); !ok || status != 3 {
		t.Fatalf("wrapped exit status was not found: %v %v", status, ok)
	}
}

func TestSurviveStopsAPanic(t *testing.T) {
	log.SetOutput(io.Discard)
	defer log.SetOutput(os.Stderr)
	func() {
		defer survive("test")
		panic("expected")
	}()
}

// The API guide shows a hello frame as text, so the revision there cannot
// use the constant. Keep it in step.
func TestGuideShowsCurrentRevision(t *testing.T) {
	var guide strings.Builder
	catalog := maps.Clone(newServer().help())
	catalog["http"] = helpPaths
	writeGuide(&guide, catalog)
	if want := fmt.Sprintf(`"api_revision":%d`, apiRevision); !strings.Contains(guide.String(), want) {
		t.Fatalf("the API guide does not show %s", want)
	}
	if !strings.Contains(guide.String(), controlProtocol) {
		t.Fatalf("the API guide does not name %s", controlProtocol)
	}
}

// The app and the server are released together under one version. The app's
// lives in scripts/Info.plist and the server's in the version constant.
func TestServerVersionMatchesApp(t *testing.T) {
	plist, err := os.ReadFile("../scripts/Info.plist")
	if err != nil {
		t.Skip("the app's Info.plist is not next to this source tree")
	}
	_, rest, found := strings.Cut(string(plist), "<key>CFBundleShortVersionString</key>")
	if !found {
		t.Fatal("Info.plist has no CFBundleShortVersionString")
	}
	_, rest, _ = strings.Cut(rest, "<string>")
	app, _, _ := strings.Cut(rest, "</string>")
	if app != version {
		t.Fatalf("app version %q differs from server version %q", app, version)
	}
}
