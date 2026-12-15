package main

import "golang.org/x/sys/unix"

func localIdentity(fd int) (uid, gid, pid int, err error) {
	cred, e := unix.GetsockoptUcred(fd, unix.SOL_SOCKET, unix.SO_PEERCRED)
	if e != nil {
		return 0, 0, 0, e
	}
	return int(cred.Uid), int(cred.Gid), int(cred.Pid), nil
}
