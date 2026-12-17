package main

import (
	"os"
	"path/filepath"
	"slices"
)

// The managed Pi launcher execs Node, then Pi sets process.title = "pi".
// On macOS this erases the script argument. Only accept its signed, fixed
// session command and the launcher belonging to that installation. Neither
// the process title alone nor a PATH match is a program identity.
func (live *liveCommand) managedPiLauncher(path string) (string, string) {
	const mismatch = "program_mismatch"
	if live.report == nil || live.report.PID != live.pid || len(live.report.Argv) != 3 ||
		live.report.Argv[0] != "pi" || live.report.Argv[1] != "--session" ||
		!identifiers["uuid"].MatchString(live.report.Argv[2]) ||
		filepath.Base(str(live.owner, "path")) != "node" || len(live.argv) == 0 ||
		live.argv[0] != "pi" || slices.ContainsFunc(live.argv[1:], func(s string) bool { return s != "" }) {
		return "", mismatch
	}
	root := live.env["PI_MANAGED_INSTALL_ROOT"]
	if !filepath.IsAbs(root) || filepath.Base(root) != "install" ||
		!sameProgram(path, filepath.Join(filepath.Dir(root), "bin", "pi")) {
		return "", mismatch
	}
	marker, err := os.Lstat(filepath.Join(root, "current-version"))
	if err != nil || !marker.Mode().IsRegular() {
		return "", mismatch
	}
	// Pin the launcher behind the symlink. Do not pick up a project-local
	// wrapper now, or a different target of the PATH alias on restart.
	launcher, err := filepath.EvalSymlinks(path)
	if err != nil || filepath.Base(launcher) != "pi" || !sameProgram(filepath.Dir(launcher), filepath.Join(filepath.Dir(root), "bin")) {
		return "", mismatch
	}
	cwd, err := filepath.EvalSymlinks(live.cwd)
	if err != nil || beneath(live.cwd, path, true) || beneath(cwd, launcher, true) {
		return "", "program_in_dir"
	}
	return launcher, ""
}
