#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh
codesign --verify --strict --deep dist/Saurus.app
SAURUS_ACTIONS_REPORT="$PWD/dist/Saurus-actions.json" \
  SAURUS_CANVAS_RENDER="$PWD/dist/Saurus-canvas.png" \
  SAURUS_SIDEBAR_RENDER="$PWD/dist/Saurus-sidebar.png" \
  SAURUS_SETUP_RENDER="$PWD/dist/Saurus-setup.png" \
  SAURUS_HOST_RENDER="$PWD/dist/Saurus-hosts.png" scripts/test.sh
scripts/check_cli.sh
bash scripts/check_completion.sh
python3 scripts/check_server.py
SAURUS_TEST_DESKTOP_PLUGINS=1 python3 scripts/check_plugins.py
python3 scripts/check_prompts.py
python3 scripts/check_keymap.py
python3 scripts/check_terminal_actions.py
python3 scripts/check_bootstrap.py
python3 scripts/check_routes.py
python3 scripts/check_diagnostics.py
if command -v uv >/dev/null 2>&1; then
  SAURUS_TEST_DESKTOP_PASTE=1 uv run --script scripts/check_ssh.py
fi
if [[ -x "${REX_CLI:-/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex}" ]]; then
  scripts/interop.sh
  scripts/coverage.sh
  python3 scripts/compare.py
  python3 scripts/check_keymap_cli.py
  python3 scripts/check_split_cli.py
  python3 scripts/check_canvas.py
  python3 scripts/check_onboarding.py
  python3 scripts/check_undo.py
  python3 scripts/check_concurrent.py
  python3 scripts/check_capture.py
  python3 scripts/check_history.py
  python3 scripts/check_audio.py
  python3 scripts/check_tabs.py
  python3 scripts/check_last_tab.py
  python3 scripts/check_reopen_input.py
  python3 scripts/check_reconnect.py
  python3 scripts/check_terminal_launch.py
  if python3 -c 'import websocket' 2>/dev/null; then
    python3 scripts/check_terminal_stream.py
  elif command -v uv >/dev/null 2>&1; then
    uv run --script scripts/check_terminal_stream.py
  fi
  python3 scripts/check_activity.py
  python3 scripts/check_titles.py
  python3 scripts/check_floating.py
  python3 scripts/check_program_icons.py
  python3 scripts/check_reorder.py
  python3 scripts/check_swift_run.py
  python3 scripts/check_desktop_keys.py
  python3 scripts/check_shortcut_export.py
  python3 scripts/check_copy.py
  python3 scripts/check_mac_actions.py
  python3 scripts/check_rex_desktop.py
  if [[ -x /Applications/Rex.app/Contents/MacOS/Rex ]]; then
    python3 scripts/check_theme_palette.py --cross
  fi
  python3 scripts/check_image_paste.py
  python3 scripts/check_paths.py
  python3 scripts/check_shell_drops.py
  python3 scripts/check_previews.py
  dist/saurus microphone install --dry-run
  python3 scripts/check_identity.py
  python3 scripts/check_client_cli.py
  python3 scripts/check_tailscale.py
  python3 scripts/check_hosts.py
  python3 scripts/check_home.py
  python3 scripts/check_desktop_hosts.py
  python3 scripts/check_forward_recovery.py
  python3 scripts/check_reconnect.py
  python3 scripts/check_agent_forward.py
  SAURUS_TEST_DESKTOP_FORWARD=1 python3 scripts/check_forward_targets.py
  python3 scripts/check_responses.py
  python3 scripts/check_agents.py
  python3 scripts/check_terminfo.py
  python3 scripts/check_open.py
  python3 scripts/check_lua.py
  python3 scripts/check_lua_config.py
  python3 scripts/check_lua_blocks.py
  python3 scripts/check_lua_methods.py
  python3 scripts/check_events.py
  python3 scripts/check_reports.py
  python3 scripts/check_mouse_reports.py
  python3 scripts/check_port_events.py
  python3 scripts/check_lua_plugins.py
  python3 scripts/check_do.py
  python3 scripts/check_action_queue.py
  python3 scripts/check_resume.py
  python3 scripts/check_config_reload.py
  python3 scripts/check_jobs.py
  python3 scripts/check_job_callbacks.py
  python3 scripts/check_resources.py
  (cd server && CGO_ENABLED=0 go build -o ../.build/portable-cli .)
  SAURUS_PORTABLE="$PWD/.build/portable-cli" python3 scripts/check_terminal_modes.py
  SAURUS_PORTABLE="$PWD/.build/portable-cli" python3 scripts/check_input.py
  SAURUS_PORTABLE="$PWD/.build/portable-cli" python3 scripts/check_send_key.py
  SAURUS_PORTABLE="$PWD/.build/portable-cli" python3 scripts/check_mouse_desktop.py
  python3 scripts/reverse.py
  python3 scripts/check_remote_latency.py
  python3 scripts/check_cold_input.py --packaged --native
  python3 scripts/check_editor_replay.py
  python3 scripts/check_session_traffic.py --large
fi
scripts/linux.sh
scripts/package-source.sh
cd dist
ditto -c -k --keepParent Saurus.app Saurus.zip
unzip -tq Saurus.zip
python3 ../scripts/appcast.py Saurus.zip
shasum -a 256 appcast.xml Saurus.zip Saurus-source.zip saurus-linux-arm64 saurus-linux-amd64 Ghostty-LICENSE QR-LICENSE Saurus-actions.json Saurus-canvas.png Saurus-hosts.png Saurus-setup.png Saurus-sidebar.png > SHA256SUMS
shasum -a 256 -c SHA256SUMS
