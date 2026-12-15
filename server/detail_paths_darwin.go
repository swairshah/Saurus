//go:build darwin && cgo

package main

/*
#include <libproc.h>
#include <string.h>
static int saurus_proc_cwd(int pid, char *path, int size) {
    struct proc_vnodepathinfo v = {0};
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof(v)) != sizeof(v)) return 0;
    return strlcpy(path, v.pvi_cdir.vip_path, size);
}
*/
import "C"
import "unsafe"

func processPaths(pid int, m M) {
	var buffer [C.PROC_PIDPATHINFO_MAXSIZE]byte
	path := (*C.char)(unsafe.Pointer(&buffer[0]))
	if C.proc_pidpath(C.int(pid), unsafe.Pointer(path), C.uint32_t(len(buffer))) > 0 {
		m["path"] = C.GoString(path)
	}
	if C.saurus_proc_cwd(C.int(pid), path, C.int(len(buffer))) > 0 {
		m["cwd"] = C.GoString(path)
	}
}
