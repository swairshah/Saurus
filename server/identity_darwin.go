package main

import "golang.org/x/sys/unix"

func localIdentity(fd int) (uid, gid, pid int, err error) {
	cred, e := unix.GetsockoptXucred(fd, unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
	if e != nil {
		return 0, 0, 0, e
	}
	pid, _ = unix.GetsockoptInt(fd, unix.SOL_LOCAL, unix.LOCAL_PEERPID)
	return int(cred.Uid), int(cred.Groups[0]), pid, nil
}
