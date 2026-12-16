package main

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

type sshAddress struct{ user, host, port string }

func parseSSH(value string) (sshAddress, error) {
	addr := strings.TrimPrefix(value, "ssh://")
	var dest sshAddress
	bad := fmt.Errorf("expected an SSH alias or [user@]host[:port]")
	if prefix, suffix, ok := strings.Cut(addr, "@"); ok {
		if prefix == "" || strings.HasPrefix(prefix, "-") || strings.ContainsAny(prefix, ":[]") {
			return dest, bad
		}
		dest.user = prefix + "@"
		addr = suffix
	}
	if strings.HasPrefix(addr, "[") {
		ip, rest, ok := strings.Cut(addr[1:], "]")
		if !ok || net.ParseIP(ip) == nil || (rest != "" && !strings.HasPrefix(rest, ":")) {
			return dest, bad
		}
		dest.host = ip
		if rest != "" {
			dest.port = rest[1:]
			if dest.port == "" {
				return dest, bad
			}
		}
	} else if net.ParseIP(addr) != nil {
		dest.host = addr
	} else {
		name, port, ok := strings.Cut(addr, ":")
		if ok && port == "" || strings.ContainsAny(name, "[]") {
			return dest, bad
		}
		dest.host = name
		dest.port = port
	}
	if dest.host == "" || strings.HasPrefix(dest.host, "-") || strings.ContainsAny(dest.host, "@") {
		return dest, bad
	}
	for _, c := range dest.user + dest.host {
		if c <= ' ' || c == 127 || strings.ContainsRune("/\\\"'`$;|&<>(){}!?#", c) {
			return dest, bad
		}
	}
	if dest.port != "" {
		n, e := strconv.ParseUint(dest.port, 10, 16)
		if e != nil || n == 0 {
			return dest, bad
		}
	}
	return dest, nil
}
func remoteCommand(args []string) string {
	var cmd strings.Builder
	cmd.WriteString("saurus")
	for _, arg := range args {
		cmd.WriteString(" '")
		cmd.WriteString(strings.ReplaceAll(arg, "'", "'\\''"))
		cmd.WriteByte('\'')
	}
	return cmd.String()
}
func sshConnection(host string, batch bool) (sshAddress, []string, error) {
	target, e := parseSSH(host)
	if e != nil {
		return target, nil, e
	}
	opts, e := tailSSHOptions(target.host, target.port)
	if e != nil {
		return target, nil, e
	}
	if path := os.Getenv("SAURUS_SSH_AGENT_SOCKET"); path != "" {
		if !filepath.IsAbs(path) || strings.ContainsAny(path, "\r\n") {
			return target, nil, fmt.Errorf("invalid SSH agent socket path")
		}
		if e := os.Setenv("SSH_AUTH_SOCK", path); e != nil {
			return target, nil, e
		}
		opts = append(opts, "-o", "IdentityAgent=SSH_AUTH_SOCK")
	}
	if batch || os.Getenv("SAURUS_SSH_BATCH") == "1" {
		opts = append(opts, "-o", "BatchMode=yes")
	}
	if target.port != "" {
		opts = append(opts, "-o", "Port="+target.port)
	}
	return target, opts, nil
}
func sshRun(host, verb, sub string, argv, paths []string, recursive, upload bool, forwards []forwardSpec) error {
	target, opts, err := sshConnection(host, verb == "bridge")
	if err != nil {
		return err
	}
	dest := target.user + target.host
	switch verb {
	case "cp":
		if strings.Contains(target.host, ":") {
			dest = target.user + "[" + target.host + "]"
		}
		opts = append(opts, "-p")
		if recursive {
			opts = append(opts, "-r")
		}
		opts = append(opts, "--")
		for i, path := range paths {
			if upload == (i == len(paths)-1) {
				path = dest + ":" + path
			}
			opts = append(opts, path)
		}
		return external("scp", opts...)
	case "forward", "fwd":
		if sub == "ls" || sub == "list" || sub == "close" {
			return external("ssh", append(opts, "-T", "--", dest, remoteCommand(argv))...)
		}
		opts = append(opts, "-o", "ExitOnForwardFailure=yes", "-N")
		if len(forwards) == 0 && strings.Contains(sub, ":") {
			forwards = append(forwards, forwardSpec{false, sub})
		}
		if len(forwards) == 0 {
			return fmt.Errorf("use -L or -R for SSH forwarding")
		}
		for _, item := range forwards {
			k := "-L"
			if item.reverse {
				k = "-R"
			}
			opts = append(opts, k, item.spec)
		}
		return external("ssh", append(opts, "--", dest)...)
	case "bridge":
		command := "saurus bridge"
		if slices.Contains(argv, "--raw") {
			command += " --raw --autostart=false"
		} else if slices.Contains(argv, "--desktop-recovery") {
			command += " --desktop-recovery"
		}
		return external("ssh", append(opts, "-T", "--", dest, command)...)
	case "attach":
		return external("ssh", append(opts, "-t", "--", dest, remoteCommand(argv))...)
	default:
		return external("ssh", append(opts, "-T", "--", dest, remoteCommand(argv))...)
	}
}
