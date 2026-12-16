package main

var blockDescriptions = map[string]string{
	audio + ".status":                    "Inspect the audio device's availability, activity and owner.",
	files + ".download_begin":            "Collect files and folders for download from this host.",
	files + ".upload_begin":              "Start a file or folder transfer to this host.",
	onboarding + ".set_step":             "Show a specific step in the setup guide.",
	onboarding + ".state":                "Read the current setup step.",
	terminal + ".blob_read":              "Read part of a stored terminal result by ID and offset.",
	terminal + ".clear":                  "Remove scrollback and bring the current line to the top of the terminal.",
	terminal + ".clipboard_read":         "Read a chunk of text copied by the terminal program.",
	terminal + ".download_begin":         "Open a download on the machine running this terminal.",
	terminal + ".format":                 "Capture text, escape sequences or HTML from the screen and scrollback.",
	terminal + ".input":                  "Send a sequence of keys, text and paste events to the terminal.",
	terminal + ".input_mode":             "Inspect how this terminal encodes keys and pasted text.",
	terminal + ".list_dir":               "Find folders and optionally files matching a name prefix.",
	terminal + ".modes":                  "Inspect active terminal modes, including mouse reporting and bracketed paste.",
	terminal + ".ports":                  "Find listening TCP ports associated with programs in this terminal.",
	terminal + ".process":                "Inspect the shell and foreground processes in this terminal.",
	terminal + ".program_resume_records": "List the resume commands reported by programs in this pane.",
	terminal + ".program_status":         "Read the latest task states reported by terminal programs.",
	terminal + ".pwd":                    "Read the last reported working directory and its source.",
	terminal + ".reset":                  "Restore initial terminal modes and erase the screen and scrollback.",
	terminal + ".resize":                 "Request a grid size and cell dimensions for this client.",
	terminal + ".set_theme":              "Set the default palette and colors for this client's terminal.",
	terminal + ".size":                   "Inspect the grid dimensions, size owner and outstanding client requests.",
	terminal + ".title":                  "Read the pane title and the program that supplied it.",
	terminal + ".upload_begin":           "Prepare to receive a file on this terminal's host.",
	terminal + ".write":                  "Write text directly to the terminal input stream.",
	tunnel + ".info":                     "Inspect the endpoints and connection count for this tunnel.",
}

// Keep the action and help catalogs on the same parameter definitions.
var readFields = map[string]string{
	"id": "ID returned with the stored result.", "offset": "Byte offset to start reading.",
	"max_bytes": "Maximum bytes to return in this chunk.",
}

var blockFields = map[string]map[string]string{
	files + ".download_begin": {
		"paths": "Source paths on this host.", "recursive": "Include the contents of directories.",
		"ref": "Reference identifying the download stream.",
	},
	files + ".upload_begin": {
		"ref": "Reference identifying the upload stream.", "path": "Destination directory on this host.",
		"roots": "Number of top-level items.", "entries": "Total number of archive entries.",
		"size": "Combined length of file data in bytes.",
	},
	onboarding + ".set_step":     {"step": "Identifier of the step to display."},
	terminal + ".blob_read":      readFields,
	terminal + ".clipboard_read": readFields,
	terminal + ".download_begin": {
		"path": "Source file on the terminal host.", "ref": "Reference identifying the download stream.",
		"if_none_match": "Skip the download if this version is still current.",
	},
	terminal + ".format": {
		"format": "Choose text, vt or html.", "area": "Range of cells to capture.",
		"trim": "Remove trailing blank cells.", "unwrap": "Join rows split by automatic wrapping.",
		"max_bytes":      "Maximum inline capture size in bytes.",
		"extra_charsets": "Include character set selections.", "extra_cursor": "Include cursor state.",
		"extra_hyperlink": "Include active hyperlinks.", "extra_keyboard": "Include keyboard state.",
		"extra_kitty_keyboard": "Include Kitty keyboard flags.", "extra_modes": "Include terminal modes.",
		"extra_palette": "Include palette changes.", "extra_protection": "Include cell protection.",
		"extra_pwd": "Include the working directory.", "extra_scrolling_region": "Include scroll margins.",
		"extra_style": "Include active styling.", "extra_tabstops": "Include tab stop positions.",
	},
	terminal + ".input": {"parts": "Ordered input events, each containing one of text, paste or key."},
	terminal + ".list_dir": {
		"path":   "Directory to search, relative to the terminal's working directory if needed.",
		"prefix": "Case-insensitive start of a name.", "limit": "Maximum number of matching entries.",
		"files": "Include files alongside subdirectories.",
	},
	terminal + ".resize": {
		"columns": "Number of cells per row.", "rows": "Number of visible rows.",
		"cell_width_px": "Width of a cell in pixels.", "cell_height_px": "Height of a cell in pixels.",
	},
	terminal + ".set_theme": {
		"foreground": "Default text color.", "background": "Default background color.",
		"cursor": "Color of the terminal cursor.", "palette": "Indexed terminal colors.",
		"scheme": "Light or dark appearance.",
	},
	terminal + ".upload_begin": {
		"name": "Name of the destination file.", "size": "Expected file length in bytes.",
		"ref": "Reference identifying the upload stream.", "batch": "Identifier shared by related uploads.",
		"index": "Zero-based position in the batch.", "count": "Number of files in this batch.",
	},
	terminal + ".write": {"data": "Text or terminal escape sequences to send to the running program."},
}

func describeFields(schema M, names map[string]string) {
	for name, text := range names {
		obj(obj(schema, "properties"), name)["description"] = text
	}
}
