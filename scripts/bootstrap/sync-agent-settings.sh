#!/usr/bin/env bash
# Install or converge the live Claude Code and Codex settings on a Linux agent
# box from the repo baselines. bootstrap-linux.sh runs this on every sync.
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# The repo file is a baseline, not the live file: Claude Code and hook
# installers also write to ~/.claude/settings.json, so we merge: baseline
# wins for the keys it defines, while machine-local keys not in the baseline
# (such as `hooks`, or a plugin whose language server only some hosts have)
# and a longer transcript retention survive. `permissions.allow` is
# intentionally reset to the repo baseline on every run so dotfiles stays the
# single source of truth across Linux hosts without silent per-machine drift.
mkdir -p "$HOME/.claude"
claude_settings="$HOME/.claude/settings.json"
if [[ -s "$claude_settings" ]]; then
  merged="$(
    jq -s '
      .[0] as $local | .[1] as $baseline |
      ($local * $baseline)
      | .attribution = $baseline.attribution
      | .cleanupPeriodDays = ([$local, $baseline] | map(.cleanupPeriodDays | numbers) | max)
      | if ($baseline.permissions | type == "object") and ($baseline.permissions | has("allow")) then
          .permissions.allow = $baseline.permissions.allow
        elif (.permissions | type == "object") then
          del(.permissions.allow)
        else
          .
        end
    ' "$claude_settings" "$DOTFILES_DIR/claude/settings.json"
  )"
  printf '%s\n' "$merged" > "$claude_settings"
else
  cp "$DOTFILES_DIR/claude/settings.json" "$claude_settings"
fi
echo "merged claude baseline into $claude_settings"

# claude/hooks/dedupe-session-env.sh needs a hook entry. It is added to the
# live list here and kept out of the baseline, because the merge above
# replaces whole arrays and would drop the entries other installers put in
# the same list.
# shellcheck disable=SC2016  # $HOME must stay literal; the hook's shell expands it.
guard_hook='"$HOME/.claude/hooks/dedupe-session-env.sh"'
with_guard="$(jq --arg cmd "$guard_hook" '
  if any(.hooks.UserPromptSubmit[]?.hooks[]?; .command == $cmd) then .
  else .hooks.UserPromptSubmit += [{hooks: [{type: "command", command: $cmd}]}] end
' "$claude_settings")"
printf '%s\n' "$with_guard" > "$claude_settings"

mkdir -p "$HOME/.codex"
codex_config="$HOME/.codex/config.toml"
if [[ ! -f "$codex_config" ]]; then
  cp "$DOTFILES_DIR/codex/config.linux.toml" "$HOME/.codex/config.toml"
  echo "installed codex config baseline"
else
  # Codex may add runtime-owned settings to this file. Converge only the
  # policy keys that define the safe automatic mode and preserve the rest.
  python3 - "$DOTFILES_DIR/codex/config.linux.toml" "$codex_config" <<'PY'
import re
import sys
from pathlib import Path

baseline_path, live_path = map(Path, sys.argv[1:])
managed = ("approval_policy", "sandbox_mode", "approvals_reviewer")
baseline = baseline_path.read_text()
live = live_path.read_text()

for key in managed:
    match = re.search(rf"(?m)^{re.escape(key)}\s*=\s*(.+)$", baseline)
    if match is None:
        raise SystemExit(f"missing managed Codex key in baseline: {key}")
    replacement = f"{key} = {match.group(1)}"
    pattern = rf"(?m)^{re.escape(key)}\s*=.*$"
    if re.search(pattern, live):
        live = re.sub(pattern, replacement, live, count=1)
    else:
        section = re.search(r"(?m)^\[", live)
        offset = section.start() if section else len(live)
        live = live[:offset].rstrip() + "\n" + replacement + "\n\n" + live[offset:].lstrip()

live_path.write_text(live)
PY
  echo "converged managed Codex policy keys"
fi
