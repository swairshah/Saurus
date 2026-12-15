//go:build !linux && !darwin

package main

func resumeProcessArgs(int, map[string]bool) ([]string, map[string]string) { return nil, nil }
