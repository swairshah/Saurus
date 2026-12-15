package main

import (
	"fmt"
	"golang.org/x/sys/unix"
	"path/filepath"
)

func readableFiles(peer *Peer, p M) (M, error) {
	if peer.remote != nil {
		return nil, fmt.Errorf("file access requests are local only")
	}
	if len(list(p, "files")) > 256 {
		return nil, fmt.Errorf("too many files")
	}
	results := []M{}
	for _, v := range list(p, "files") {
		spec, _ := v.(M)
		path := str(spec, "path")
		if !filepath.IsAbs(path) {
			return nil, fmt.Errorf("expected an absolute path")
		}
		r := M{"path": path, "access": "readable"}
		if e := unix.Access(path, unix.R_OK); e != nil {
			r["access"] = "denied"
			r["message"] = e.Error()
			if str(spec, "token") != "" {
				r["message"] = "sandbox extension tokens are unsupported"
			}
		}
		results = append(results, r)
	}
	return M{"files": results}, nil
}
