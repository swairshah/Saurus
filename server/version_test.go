package main

import (
	"runtime/debug"
	"testing"
)

func TestServerBuild(t *testing.T) {
	const stamp = "2026-12-16T00:15:12Z"
	info := &debug.BuildInfo{Settings: []debug.BuildSetting{
		{Key: "vcs.revision", Value: "fa93c12"},
		{Key: "vcs.time", Value: "2026-10-02T12:34:56Z"},
		{Key: "vcs.modified", Value: "true"},
	}}
	if v := serverBuild(info, stamp); v["built_at"] != stamp || v["dirty"] != true || v["commit"] != "fa93c12" {
		t.Fatal(v)
	}
	if v := serverBuild(info, ""); v["built_at"] != nil {
		t.Fatal(v)
	}
	if v := serverBuild(nil, "invalid"); v["commit"] != nil || v["built_at"] != nil || v["dirty"] != false {
		t.Fatal(v)
	}
}
