package main

import (
	"os"
	"strconv"
	"strings"
)

func resumeProcessArgs(pid int, keep map[string]bool) ([]string, map[string]string) {
	root := "/proc/" + strconv.Itoa(pid) + "/"
	data, err := os.ReadFile(root + "cmdline")
	if err != nil || len(data) == 0 || len(data) > 128<<10 {
		return nil, nil
	}
	defer clear(data)
	if len(keep) == 0 {
		args := strings.SplitN(strings.TrimSuffix(string(data), "\x00"), "\x00", displayArgLimit+1)
		return args[:min(displayArgLimit, len(args))], nil
	}
	argv := strings.Split(strings.TrimSuffix(string(data), "\x00"), "\x00")
	raw, _ := os.ReadFile(root + "environ")
	defer clear(raw)
	return argv, resumeEnvironment(raw, keep)
}
