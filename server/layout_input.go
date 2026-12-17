package main

import (
	"encoding/json"
	"fmt"
	"regexp"
	"strings"

	terminalopts "saurus.local/server/internal/terminal"
)

// The desktop and CLI can fill in a default shell for their own commands.
// Public requests and Lua plugins must describe the layout they want. Check
// the original input before any of those defaults can mask a missing child.
func validateLayoutInput(method string, p M) error {
	const prefix = "input: validating: "
	switch method {
	case "session.create":
		if p["layout"] != nil && p["initial_windows"] == nil {
			return checkLayoutNode(p["layout"], prefix, 0)
		}
		if _, ok := p["initial_windows"].([]any); !ok && p["initial_windows"] != nil {
			return badRequest("initial_windows must be an array")
		}
		for i, raw := range list(p, "initial_windows") {
			window, _ := raw.(M)
			if err := checkLayoutNode(window["layout"], fmt.Sprintf("initial_windows[%d]: ", i), 0); err != nil {
				return err
			}
		}
		return nil
	case "session.new_block":
		if err := requiredLayoutFields(p, "flavor"); err != nil {
			return err
		}
		return checkLayoutBlock(p, prefix)
	case "session.new_split":
		if err := requiredLayoutFields(p, "direction", "side", "layout"); err != nil {
			return err
		}
		if err := checkSplitInput(p, prefix); err != nil {
			return err
		}
		if side := str(p, "side"); side != "before" && side != "after" {
			return badRequest(fmt.Sprintf("decoding input: unknown side %q", side))
		}
	case "session.new_layer":
		if err := requiredLayoutFields(p, "bounds", "layout"); err != nil {
			return err
		}
	case "session.new_window":
	default:
		return nil
	}
	return checkLayoutNode(p["layout"], prefix, 0)
}

func requiredLayoutFields(p M, names ...string) error {
	var missing []string
	for _, key := range names {
		if _, present := p[key]; !present {
			missing = append(missing, key)
		}
	}
	if len(missing) > 0 {
		return badRequest(fmt.Sprintf("validating input: validating root: required: missing properties: %q", missing))
	}
	return nil
}

func checkSplitInput(split M, prefix string) error {
	if _, ok := split["direction"]; ok {
		if dir := str(split, "direction"); dir != "horizontal" && dir != "vertical" {
			return badRequest(fmt.Sprintf("decoding input: unknown split direction %q", dir))
		}
	}
	if err := validateSplitRatio(split); err != nil {
		return badRequest(prefix + "split ratio must be greater than 0 and less than 1")
	}
	return nil
}

func checkLayoutNode(raw any, prefix string, depth int) error {
	if depth > 16 {
		return badRequest(prefix + "layout is too deep")
	}
	if raw == nil {
		return badRequest(prefix + "layout is required")
	}
	node, _ := raw.(M)
	block, split := node["block"], node["split"]
	if (block == nil) == (split == nil) {
		return badRequest(prefix + "layout must contain exactly one of block or split")
	}
	if block != nil {
		spec, _ := block.(M)
		return checkLayoutBlock(spec, prefix)
	}
	fields, _ := split.(M)
	if err := checkSplitInput(fields, prefix); err != nil {
		return err
	}
	for _, child := range []string{"before", "after"} {
		where := prefix + "layout split " + child
		if fields[child] == nil {
			return badRequest(where + " child is required")
		}
		if err := checkLayoutNode(fields[child], where+": ", depth+1); err != nil {
			return err
		}
	}
	return nil
}

var blockFlavor = regexp.MustCompile(`^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[A-Za-z_][A-Za-z0-9_-]*$`)

func checkLayoutBlock(spec M, prefix string) error {
	flavor := str(spec, "flavor")
	if flavor == "" {
		return badRequest(prefix + "invalid block flavor: flavor is required")
	}
	if !blockFlavor.MatchString(flavor) {
		return badRequest(fmt.Sprintf("%sinvalid block flavor: %q", prefix, flavor))
	}
	if _, err := normalizedLabel(spec, "label"); err != nil {
		return badRequest(prefix + err.Error())
	}
	if flavor == terminal+".shell" && spec["options"] != nil {
		return checkShellOptions(spec["options"])
	}
	return nil
}

// Validate the public option types before the permissive internal getters
// can turn a malformed command or screen measurement into a default shell.
func checkShellOptions(raw any) error {
	const creating = "creating \"" + terminal + ".shell\": "
	const invalid = creating + "validating shell options: "
	var opts terminalopts.ShellOptions
	if err := json.Unmarshal(encoded(raw), &opts); err != nil {
		// Preserve the public type name used by clients in diagnostics.
		message := strings.Replace(err.Error(), "of type terminal.DefaultColors", "of type term.DefaultColors", 1)
		return badRequest(creating + "decoding flavor options: " + message)
	}
	if err := opts.Validate(); err != nil {
		return badRequest(invalid + err.Error())
	}
	return nil
}

func missingBlockFlavor(flavor string) error {
	return &requestError{"not_found", fmt.Sprintf("block flavor not found: %q", flavor), 404}
}

// Check the server's available creators and local resource limits under
// its lock, including every leaf of every initial window, before spawning.
func (d *Server) checkPaneOptions(spec M) error {
	options := obj(spec, "options")
	flavor := str(spec, "flavor")
	if creator := serviceCreator(flavor); creator != "" {
		return d.checkServiceOptions(creator, spec)
	}
	switch flavor {
	case "", terminal + ".shell":
		if _, err := launchTheme(options); err != nil {
			return err
		}
		_, _, err := paneGrid(options)
		return err
	case onboarding + ".onboarding":
		if _, ok := options["step"].(string); !ok && options["step"] != nil {
			return badRequest("step must be a string")
		}
	default:
		if host, _ := d.pluginFlavor(flavor); host == nil {
			return missingBlockFlavor(flavor)
		}
	}
	return nil
}

func paneGrid(options M) (int, int, error) {
	size := obj(options, "size")
	cols, rows := num(size, "columns", 80), num(size, "rows", 24)
	if cols < 1 || cols > 1024 || rows < 1 || rows > 512 || cols != float64(int(cols)) || rows != float64(int(rows)) {
		return 0, 0, badRequest("invalid terminal size")
	}
	return int(cols), int(rows), nil
}
