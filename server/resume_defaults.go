package main

import "strings"

// Each group specifies how many following words a flag consumes. Keep this
// data separate from matching so rex.set can replace a rule or edit one flag.
type flagGroup struct {
	action string
	values any
	names  string
}

func defaultResumeRule(name string) M {
	verb := "--resume"
	match := "uuid"
	var groups []flagGroup
	var except []any
	var env string
	switch name {
	case "claude":
		env = "CLAUDE_CONFIG_DIR"
		except = []any{"mcp", "ultrareview", "attach", "agents"}
		groups = []flagGroup{
			{"keep", nil, "--allow-dangerously-skip-permissions --ax-screen-reader --bare --brief --chrome --dangerously-skip-permissions --disable-slash-commands --exclude-dynamic-system-prompt-sections --ide --no-chrome --restricted --safe-mode --strict-mcp-config --verbose"},
			{"keep", 1.0, "--agent --agents --append-system-prompt --autocompact --debug-file --effort --fallback-model --model --name --permission-mode --plugin-dir --plugin-url --remote-control-session-name-prefix --setting-sources --settings --system-prompt --system-prompt-snapshot -n"},
			{"keep", "optional", "--debug --prompt-suggestions --remote-control -d"},
			{"keep", "many", "--add-dir --allowed-tools --allowedTools --betas --disallowed-tools --disallowedTools --mcp-config --tools"},
			{"drop", nil, "--continue --fork-session --tmux -c"},
			{"drop", 1.0, "--session-id"},
			{"drop", "optional", "--from-pr --resume --teleport --worktree -r -w"},
			{"drop", "many", "--file"},
		}
	case "codex":
		verb, env = "resume", "CODEX_HOME"
	case "copilot":
		except = []any{"init", "workflow"}
		groups = []flagGroup{
			{"keep", nil, "--allow-all --allow-all-mcp-server-instructions --allow-all-paths --allow-all-tools --allow-all-urls --assisted-approval --autopilot --banner --disable-builtin-mcps --disable-client-telemetry --disallow-temp-dir --enable-all-github-mcp-tools --experimental --no-ask-user --no-auto-update --no-bash-env --no-color --no-custom-instructions --no-eager-powershell-resolution --no-experimental --no-mouse --plan --sandbox --screen-reader --yolo"},
			{"keep", 1.0, "--add-dir --add-github-mcp-tool --add-github-mcp-toolset --additional-mcp-config --agent --auto-tier --context --disable-mcp-server --dynamic-retrieval --enable-mcp-server --extension-sdk-path --log-dir --log-level --max-ai-credits --max-autopilot-continues --mcp-github-auth --mode --model --plugin-dir --reasoning-effort --stream --usage-output-file"},
			{"keep", "optional", "--bash-env --mouse --sync-session"},
			{"keep", "many", "--allow-tool --allow-url --available-tools --deny-tool --deny-url --excluded-tools --secret-env-vars"},
			{"drop", nil, "--continue --fleet"},
			{"drop", 1.0, "--interactive --name --session-id -C -i -n"},
			{"drop", "optional", "--resume -r"},
		}
	case "crush":
		verb, env = "--session", "CRUSH_DATA_DIR"
		except = []any{"run", "server"}
		groups = []flagGroup{
			{"keep", nil, "--debug --yolo -d -y -yy"},
			{"keep", 1.0, "--data-dir --prompt -D"},
			{"drop", nil, "--continue -C"},
			{"drop", 1.0, "--cwd --session -c -s"},
		}
	case "gemini":
		env = "GEMINI_CLI_HOME"
		groups = []flagGroup{
			{"keep", nil, "--accept-raw-output-risk --debug --raw-output --sandbox --screen-reader --skip-trust --yolo -d -s -y"},
			{"keep", 1.0, "--admin-policy --allowed-mcp-server-names --allowed-tools --approval-mode --extensions --include-directories --model --policy -e -m"},
			{"drop", 1.0, "--prompt-interactive --session-file --session-id -i"},
			{"drop", "optional", "--resume --worktree -r -w"},
		}
	case "opencode":
		verb, match, env = "--session", "id", "OPENCODE_DB"
	case "pi":
		verb, env = "--session", "PI_CODING_AGENT_DIR"
	case "vibe":
		groups = []flagGroup{
			{"keep", nil, "--auto-approve --smart-approve --trust --yolo"},
			{"keep", 1.0, "--add-dir --agent --approval-policy --disabled-tools --enabled-tools"},
			{"drop", nil, "--continue -c"},
			{"drop", 1.0, "--model --thinking --workdir"},
			{"drop", "optional", "--resume --worktree"},
		}
	default:
		return nil
	}
	rule := M{"command": []any{name, verb, M{"match": match}}}
	if except != nil {
		rule["except"] = except
	}
	if env != "" {
		rule["env"] = M{env: "keep"}
	}
	if groups != nil {
		flags := M{}
		for _, group := range groups {
			for _, key := range strings.Fields(group.names) {
				if group.values == nil {
					flags[key] = group.action
				} else {
					flags[key] = M{"1": group.action, "values": group.values}
				}
			}
		}
		rule["flags"] = flags
	}
	return rule
}

var builtinPrograms = []string{"claude", "codex", "copilot", "crush", "gemini", "opencode", "pi", "vibe"}
