package main

import (
	"testing"
	"time"
)

func TestClientDirectoryText(t *testing.T) {
	now := time.Now()
	for seconds, want := range map[int]string{
		-2: "0s ago", 59: "59s ago", 60: "1m ago", 3599: "59m ago", 3600: "1h ago",
		86399: "23h ago", 86400: "1d ago", 370 * 86400: "370d ago",
	} {
		row := M{"connected_at": now.Add(-time.Duration(seconds) * time.Second).Format(time.RFC3339Nano)}
		if got := clientAge(row, now); got != want {
			t.Errorf("age at %d seconds: %q, want %q", seconds, got, want)
		}
	}
	app := M{"name": "Studio\nMac", "version": "1.2"}
	if got := clientDescription(app); got != "Studio Mac 1.2" {
		t.Error(got)
	}
	row := M{"principal": M{"display": "Lab", "transport": "https"}, "connection_state": "lost"}
	if got := clientPrincipal(row, false); got != "Lab over https (connection lost)" {
		t.Error(got)
	}
}
