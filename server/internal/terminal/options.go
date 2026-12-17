// Package terminal describes public shell launch options. These are distinct
// from the server's internal options for resuming a saved program.
package terminal

import (
	"fmt"
	"strings"
)

type ShellOptions struct {
	Command     []string       `json:"command"`
	Shell       string         `json:"shell"`
	Cwd         string         `json:"cwd"`
	Interactive bool           `json:"interactive"`
	Login       bool           `json:"login"`
	Env         map[string]any `json:"env"`
	Size        *ResizeReq     `json:"size"`
	Theme       *DefaultColors `json:"theme"`
	Exit        *ExitPolicy    `json:"exit"`
}

type DefaultColors struct {
	Foreground string   `json:"foreground,omitempty"`
	Background string   `json:"background,omitempty"`
	Cursor     string   `json:"cursor,omitempty"`
	Palette    []string `json:"palette,omitempty"`
	Scheme     string   `json:"scheme,omitempty"`
}

type ExitPolicy struct {
	QuickExitThreshold uint32 `json:"quick_exit_threshold_ms"`
	OnCompletion       bool   `json:"on_completion"`
}

type ResizeReq struct {
	Columns    uint32  `json:"columns"`
	Rows       uint32  `json:"rows"`
	CellWidth  *uint32 `json:"cell_width_px"`
	CellHeight *uint32 `json:"cell_height_px"`
}

func (o ShellOptions) Validate() error {
	if s := o.Size; s != nil {
		if s.Columns == 0 || s.Columns > 65535 {
			return fmt.Errorf("columns must be between 1 and 65535")
		}
		if s.Rows == 0 || s.Rows > 65535 {
			return fmt.Errorf("rows must be between 1 and 65535")
		}
		if (s.CellWidth == nil) != (s.CellHeight == nil) {
			return fmt.Errorf("cell_width_px and cell_height_px must be provided together")
		}
		if s.CellWidth != nil {
			if *s.CellWidth == 0 || *s.CellHeight == 0 {
				return fmt.Errorf("cell pixel metrics must be nonzero")
			}
			if *s.CellWidth > 65535 || *s.CellHeight > 65535 {
				return fmt.Errorf("cell pixel metrics must be at most 65535")
			}
		}
	}
	if o.Interactive && (o.Shell == "none" || len(o.Command) == 0) {
		return fmt.Errorf("interactive applies only to a command run through a shell")
	}
	if len(o.Command) == 0 && o.Shell == "none" {
		return fmt.Errorf("a command is required when shell is none")
	}
	if len(o.Command) > 0 && o.Command[0] == "" {
		return fmt.Errorf("empty executable")
	}
	for _, arg := range o.Command {
		if strings.ContainsRune(arg, 0) {
			return fmt.Errorf("command contains NUL")
		}
	}
	for k, v := range o.Env {
		switch {
		case k == "":
			return fmt.Errorf("env has a variable with an empty name")
		case strings.Contains(k, "="):
			return fmt.Errorf("env variable name %q must not contain =", k)
		case strings.ContainsRune(k, 0):
			return fmt.Errorf("env variable name %q must not contain a NUL byte", k)
		}
		switch value := v.(type) {
		case nil, float64:
		case string:
			if strings.ContainsRune(value, 0) {
				return fmt.Errorf("env %s value must not contain a NUL byte", k)
			}
		default:
			if value == false {
				continue
			}
			kind := "true"
			switch v.(type) {
			case []any:
				kind = "an array"
			case map[string]any:
				kind = "an object"
			}
			return fmt.Errorf("env %s must be a string, a number, or null or false to remove it, got %s", k, kind)
		}
	}
	return nil
}
