package main

import (
	"fmt"
	"slices"
	"strings"
)

// All candidates come from the built-in command and API catalogs. Asking
// the shell for suggestions must never start a daemon or open a connection.
var completionWords = map[string]string{
	"":                 "new ls list run split do send send-key capture kill open cp forward fwd focus zoom move swap resize session window block client events wait api actions server config keymap home hosts skill terminfo whoami completion attach insert pair help version microphone speaker",
	"speaker":          "status record play",
	"microphone":       "status send listen install access",
	"session":          "new ls list inspect rename move kill",
	"window":           "new ls list inspect rename move close focus",
	"window focus":     "next prev",
	"block":            "ls list inspect focus close types call send send-key capture zoom move swap",
	"client":           "ls list inspect",
	"forward":          "new open share ssh-agent ls list close",
	"fwd":              "new open share ssh-agent ls list close",
	"api":              "list describe call",
	"server":           "run start status stop logs install uninstall pairing tailscale",
	"server pairing":   "open close confirm reject remove",
	"server tailscale": "on off login rename logout pair status enable disable",
	"home":             "set unset",
	"hosts":            "list add edit remove check",
	"config":           "path check reload",
	"skill":            "status setup remove show",
	"terminfo":         "status show setup remove host",
	"terminfo host":    "install forget ls list",
	"completion":       "bash zsh fish powershell nu",
}
var completionValues = map[string]string{
	"--agent":      strings.Join(agentIDs, " "),
	"--format":     "text html vt",
	"--origin":     "cli api key palette",
	"--split":      "left right above below",
	"--direction":  "left right up down",
	"--log-format": "text json",
	"--log-level":  "debug info warn error",
	"--shell":      "none",
}
var completionFlags = map[string]string{
	"keymap":                "--request --raw-config",
	"client ls":             "--all --quiet --short",
	"client list":           "--all --quiet --short",
	"new":                   "--cwd --env --shell --interactive --wait",
	"window new":            "--cwd --env --shell --interactive --focus",
	"session new":           "--cwd --env --shell --interactive",
	"run":                   "--wait --keep-open --split --ratio --cwd --env --shell --interactive",
	"split":                 "--split --ratio --cwd --env --shell --interactive",
	"capture":               "--format --trim --unwrap --active --vt",
	"send":                  "--submit --enter",
	"send-key":              "--action",
	"session move":          "--before --after --index",
	"window move":           "--before --after --index --to --focus",
	"window focus":          "--wrap",
	"zoom":                  "--on --off",
	"skill setup":           "--agent --session-naming --dry-run --project",
	"skill remove":          "--agent --dry-run --project",
	"skill status":          "--agent --project",
	"terminfo setup":        "--entry-only --dry-run --system",
	"terminfo remove":       "--dry-run --system",
	"home set":              "--label",
	"hosts check":           "--timeout",
	"hosts add":             "--icon",
	"hosts edit":            "--icon --label --endpoint",
	"server tailscale pair": "--json",
	"server tailscale on":   "--hostname --allow-tailnet-members --auth-key-file --advertise-tag --control-url --outbound --json",
	"server start":          "--block-dir --block-plugin-reload --websocket-origin-pattern --tailscale --state-dir --config --listen --log-format --log-level --exit-empty --no-fs",
	"server run":            "--block-dir --block-plugin-reload --websocket-origin-pattern --tailscale --tailscale-hostname --tailscale-control-url --tailscale-auth-key-file --tailscale-advertise-tag --tailscale-allow-tailnet-members --tailscale-outbound --state-dir --config --listen --log-format --log-level --exit-empty --no-fs --max-panes --max-windows --max-sessions --max-blocks",
	"server logs":           "--lines --all --follow --state-dir",
	"server install":        "--user --dry-run",
	"server uninstall":      "--user --dry-run",
	"cp":                    "--recursive",
	"forward open":          "--session --bind --port --url-only",
	"forward share":         "--session --bind --port",
	"forward new":           "--local --remote --session",
	"forward ssh-agent":     "--agent --session",
	"forward ls":            "--session --all --json --quiet --short",
	"forward list":          "--session --all --json --quiet --short",
	"forward close":         "--session --all --orphaned",
	"wait":                  "--for",
	"do":                    "--eval --action --args --origin --all --for --fail-fast --json --verbose",
}

func suggestions(previous []string) []string {
	var path string
	for i := 0; i < len(previous); i++ {
		word := previous[i]
		if word == "--" {
			return nil
		}
		if strings.HasPrefix(word, "-") {
			if strings.Contains(word, "=") {
				continue
			}
			values, known := completionValues[word]
			if word == "--action" && (path == "send-key" || path == "block send-key") {
				values = "press repeat release"
			}
			if path == "forward ssh-agent" && word == "--agent" {
				values = ""
			}
			if known || slices.Contains(strings.Fields("-S --server -C --client -p --port --bind -b --block -w --window -s --session -c --cwd --config --listen --env --label --to --state-dir --index --before --after --ratio --lines -n --delta --for -e --eval -a --action --args --request"), word) {
				i++
				if i == len(previous) {
					return strings.Fields(values)
				}
			}
			continue
		}
		if path == "" && word == "fwd" {
			word = "forward"
		}
		path = strings.TrimSpace(path + " " + word)
	}
	if strings.HasPrefix(path, "block ") && slices.Contains([]string{"capture", "zoom", "send", "send-key", "move", "swap"}, path[6:]) {
		path = path[6:]
	}
	words := strings.Fields(completionWords[path])
	if path == "api describe" || path == "api call" || path == "block call" {
		catalog := interfaceSpec
		if path == "block call" {
			catalog = terminalSpec
		}
		for line := range strings.Lines(catalog) {
			if fields := strings.Fields(line); len(fields) > 0 {
				words = append(words, fields[0])
			}
		}
	}
	flags := completionFlags[path]
	if path == "server start" {
		flags = completionFlags["server run"]
	}
	if strings.HasPrefix(path, "terminfo") || strings.HasPrefix(path, "skill") || path == "completion" {
		return append(words, strings.Fields(flags+" --help --json")...)
	}
	return append(words, strings.Fields(flags+" --help --server --client --json --autostart --session --window --block")...)
}
func shellCompletion(name string) error {
	switch name {
	case "bash":
		fmt.Print(`_saurus() {
    local cur word
    cur="${COMP_WORDS[COMP_CWORD]}"
    COMPREPLY=()
    while IFS= read -r word; do
        [[ "$word" == "$cur"* ]] && COMPREPLY+=("$word")
    done < <(command saurus __complete "${COMP_WORDS[@]:1:COMP_CWORD-1}")
}
complete -o default -F _saurus saurus
`)
	case "zsh":
		fmt.Print(`#compdef saurus
_saurus_words() {
    local -a candidates
    if (( CURRENT <= 2 )); then
        candidates=("${(@f)$(command saurus __complete)}")
    else
        candidates=("${(@f)$(command saurus __complete "${(@)words[2,CURRENT-1]}")}")
    fi
    compadd -- "${candidates[@]}" || _files
}
if [[ -n "$compstate[context]" ]]; then
    _saurus_words "$@"
else
    compdef _saurus_words saurus
fi
`)
	case "fish":
		fmt.Print(`function __saurus_words
    set -l words (commandline -opc)
    command saurus __complete $words[2..-1]
end
complete -c saurus -a '(__saurus_words)'
`)
	case "powershell":
		fmt.Print(`Register-ArgumentCompleter -Native -CommandName saurus -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    $argsBefore = @($commandAst.CommandElements | Select-Object -Skip 1 |
      Where-Object { $_.Extent.EndOffset -le ($cursorPosition - $wordToComplete.Length) } |
      ForEach-Object { $_.Extent.Text })
    & saurus __complete @argsBefore | Where-Object { $_.StartsWith($wordToComplete) } |
      ForEach-Object { [System.Management.Automation.CompletionResult]::new($_,$_, 'ParameterValue', $_) }
}
`)
	case "nu":
		var paths []string
		for key := range completionWords {
			paths = append(paths, key)
		}
		slices.Sort(paths)
		for _, path := range paths {
			fn := "_saurus_" + strings.ReplaceAll(first(path, "root"), " ", "_")
			fmt.Printf("def %s [] { [", fn)
			for _, candidate := range strings.Fields(completionWords[path]) {
				fmt.Printf(" %q", candidate)
			}
			fmt.Println(" ] }")
			fmt.Printf("export extern %q [command?: string@%s ...rest: string]\n", strings.TrimSpace("saurus "+path), fn)
		}
	default:
		return fmt.Errorf("choose bash, zsh, fish, powershell or nu")
	}
	return nil
}
