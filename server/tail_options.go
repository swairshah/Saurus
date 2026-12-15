package main

import (
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"

	"github.com/skip2/go-qrcode"
)

// Keep key material out of process arguments, command logs and startup
// metadata. Only the process that requests enrollment reads the file.
type tailOptions struct {
	start, allow, outbound            bool
	hostname, control, tags, authFile string
}

func (t *tailOptions) option(key, value string) error {
	key = strings.TrimPrefix(key, "--")
	if key != "tailscale" {
		key = strings.TrimPrefix(key, "tailscale-")
	}
	switch key {
	case "tailscale", "allow-tailnet-members", "outbound":
		flag, e := strconv.ParseBool(value)
		if e != nil {
			return fmt.Errorf("%s requires a boolean", key)
		}
		switch key {
		case "tailscale":
			t.start = flag
		case "outbound":
			t.outbound = flag
		default:
			t.allow = flag
		}
	case "hostname":
		t.hostname = value
	case "control-url":
		t.control = value
	case "advertise-tag", "advertise-tags":
		if t.tags != "" {
			t.tags += ","
		}
		t.tags += value
	case "auth-key-file":
		if value == "" {
			return fmt.Errorf("missing auth key file path")
		}
		t.authFile = value
	default:
		return fmt.Errorf("unexpected Tailscale option %s", key)
	}
	return nil
}

func (t tailOptions) validate() error {
	if t.hostname != "" && !hostPattern.MatchString(t.hostname) {
		return fmt.Errorf("expected a single DNS label")
	}
	if t.control != "" {
		if _, e := validateEndpoint(t.control); e != nil {
			return e
		}
	}
	if t.tags != "" {
		if !t.allow {
			return fmt.Errorf("advertised tags need --allow-tailnet-members")
		}
		for _, tag := range strings.Split(t.tags, ",") {
			if !strings.HasPrefix(tag, "tag:") || !hostPattern.MatchString(strings.TrimPrefix(tag, "tag:")) {
				return fmt.Errorf("expected tag:NAME")
			}
		}
	}
	return nil
}

func (t tailOptions) parameters() (M, error) {
	if e := t.validate(); e != nil {
		return nil, e
	}
	args := M{"allow_tailnet_members": t.allow}
	if t.outbound {
		args["outbound"] = true
	}
	if t.hostname != "" {
		args["hostname"] = t.hostname
	}
	if t.control != "" {
		args["control_url"] = t.control
	}
	if t.tags != "" {
		var tags []any
		for _, tag := range strings.Split(t.tags, ",") {
			tags = append(tags, tag)
		}
		args["advertise_tags"] = tags
	}
	if t.authFile != "" {
		file := os.Stdin
		if t.authFile != "-" {
			f, e := os.Open(expand(t.authFile))
			if e != nil {
				return nil, e
			}
			defer f.Close()
			file = f
		}
		data, e := io.ReadAll(io.LimitReader(file, 8193))
		if e != nil {
			return nil, e
		}
		value := strings.TrimSpace(string(data))
		if len(data) > 8192 || value == "" || strings.ContainsAny(value, " \t\r\n\x00") {
			return nil, fmt.Errorf("expected one Tailscale auth key")
		}
		args["auth_key"] = value
	}
	return args, nil
}

func tailRequest(action, name string, opts map[string]string) (string, M, error) {
	switch action {
	case "", "status", "pair":
		return "server.status", M{}, nil
	case "enable", "on":
		var config tailOptions
		for _, key := range []string{"--hostname", "--allow-tailnet-members", "--outbound", "--advertise-tag", "--advertise-tags", "--auth-key-file", "--control-url"} {
			if value, ok := opts[key]; ok {
				if err := config.option(key, value); err != nil {
					return "", nil, err
				}
			}
		}
		p, e := config.parameters()
		return "server.tailscale.enable", p, e
	case "disable", "off":
		return "server.tailscale.disable", M{}, nil
	case "login", "logout":
		return "server.tailscale." + action, M{}, nil
	case "rename":
		if !hostPattern.MatchString(name) {
			return "", nil, fmt.Errorf("expected a single DNS label")
		}
		return "server.tailscale.rename", M{"hostname": name}, nil
	}
	return "", nil, fmt.Errorf("unknown Tailscale command %q", action)
}

const tailHelp = `Manage the server's Tailscale device

Usage:
  saurus server tailscale on [--hostname NAME] [--outbound]
      [--allow-tailnet-members] [--auth-key-file FILE|-]
      [--advertise-tag tag:NAME] [--control-url URL]
  saurus server tailscale off | login | logout | rename NAME | pair | status

Use --json for machine-readable output. The pair command shows an address
QR code for devices already on this tailnet. It grants no permissions.

Turning Tailscale on starts a private node until the server stops. Run on
again to change outgoing connections and incoming access. Both settings
default to off on each call. Turning on --allow-tailnet-members gives
other admitted devices shell access as your user. Only do this on a
trusted network. To enroll once, provide a key file or use - for stdin.`

func tailAddress(v M) (string, error) {
	if str(v, "state") == "disabled" {
		return "", fmt.Errorf("tailscale is off (turn it on with 'saurus server tailscale on')")
	}
	https := obj(v, "https")
	if str(https, "state") != "available" || str(https, "url") == "" {
		return "", fmt.Errorf("tailscale HTTPS is not ready yet (try again in a few seconds)")
	}
	return validateEndpoint(str(https, "url"))
}

func printTailAddress(v M, asJSON bool) error {
	addr, err := tailAddress(v)
	if err != nil {
		return err
	}
	if asJSON {
		fmt.Println(string(encoded(M{"url": addr})))
		return nil
	}
	qr, err := qrcode.New(addr, qrcode.Medium)
	if err != nil {
		return err
	}
	fmt.Printf("Scan this address on your other device.\n\n%s\n%s\nBoth devices need access to the same tailnet.\n", qr.ToSmallString(true), addr)
	return nil
}

func printTailStatus(v M) {
	fmt.Println("tailscale:", str(v, "state"))
	for _, field := range []string{"dns_name", "auth_url", "error"} {
		if value := str(v, field); value != "" {
			fmt.Println(field+":", value)
		}
	}
	if u := str(obj(v, "https"), "url"); u != "" {
		fmt.Println("https:", u)
	}
	if flag(v, "outbound", false) {
		fmt.Println("outbound: enabled")
	}
}
