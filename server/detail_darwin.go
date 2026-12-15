package main

import (
	"golang.org/x/sys/unix"
)

func processDetails(pid int) (int, M) {
	if pid <= 0 {
		return 0, nil
	}
	k, e := unix.SysctlKinfoProc("kern.proc.pid", pid)
	if e != nil || k == nil || int(k.Proc.P_pid) != pid {
		return 0, nil
	}
	m := M{"pid": pid, "user_id": int(k.Eproc.Ucred.Uid), "name": unix.ByteSliceToString(k.Proc.P_comm[:])}
	processPaths(pid, m)
	return int(k.Eproc.Ppid), m
}
