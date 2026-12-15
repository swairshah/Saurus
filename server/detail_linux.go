package main

import (
	"os"
	"strconv"
	"strings"
)

func processDetails(pid int) (int, M) {
	if pid <= 0 {
		return 0, nil
	}
	root := "/proc/" + strconv.Itoa(pid) + "/"
	data, err := os.ReadFile(root + "status")
	if err != nil {
		return 0, nil
	}
	parent, uid, name := 0, -1, ""
	for line := range strings.Lines(string(data)) {
		key, value, _ := strings.Cut(line, ":")
		switch key {
		case "Name":
			name = strings.TrimSpace(value)
		case "PPid":
			parent, _ = strconv.Atoi(strings.TrimSpace(value))
		case "Uid":
			ids := strings.Fields(value)
			if len(ids) > 1 {
				if n, e := strconv.Atoi(ids[1]); e == nil {
					uid = n
				}
			}
		}
	}
	if uid < 0 || name == "" {
		return 0, nil
	}
	m := M{"pid": pid, "user_id": uid, "name": name}
	if s, e := os.Readlink(root + "exe"); e == nil {
		m["path"] = s
	}
	if s, e := os.Readlink(root + "cwd"); e == nil {
		m["cwd"] = s
	}
	return parent, m
}
