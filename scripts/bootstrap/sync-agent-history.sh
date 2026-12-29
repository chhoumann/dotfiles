#!/usr/bin/env bash
# Keep Claude Code, Codex and Gemini CLI history on every platform. The live
# files also hold machine-local settings, so change only the history keys.
set -euo pipefail
umask 077

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
days="$(jq -e '.cleanupPeriodDays' "$DOTFILES_DIR/claude/settings.json")"

set_json() {
  local settings="$1" filter="$2" merged
  mkdir -p "$(dirname "$settings")"
  grep -qs '[^[:space:]]' "$settings" || echo '{}' > "$settings"
  # `./install mac apps` links the Claude settings into this repo, so leave a
  # file that is already right alone instead of reformatting it.
  if ! jq -e "($filter) == ." "$settings" >/dev/null; then
    merged="$(jq "$filter" "$settings")"
    printf '%s\n' "$merged" > "$settings"
  fi
  echo "history kept for $days days in $settings"
}

set_json "$HOME/.claude/settings.json" ".cleanupPeriodDays = $days"
set_json "$HOME/.gemini/settings.json" ".general.sessionRetention += {enabled: true, maxAge: \"${days}d\"}"

# Without a config file Codex saves everything, and sync-agent-settings.sh
# installs the whole baseline only when there is no file yet.
codex_config="$HOME/.codex/config.toml"
[[ -f "$codex_config" ]] || exit 0
python3 - "$DOTFILES_DIR/codex/config.linux.toml" "$codex_config" <<'PY'
import re
import sys
from pathlib import Path

baseline_path, live_path = map(Path, sys.argv[1:])


# Split into the top-level keys followed by one block per table header.
def tables(text: str) -> list[str]:
    return re.split(r"(?m)^(?=[ \t]*\[)", text)


is_history = re.compile(r"[ \t]*\[[ \t]*history[ \t]*\]")
persistence = re.search(
    r"(?m)^persistence\s*=.*$",
    next(filter(is_history.match, tables(baseline_path.read_text())), ""),
)
if persistence is None:
    raise SystemExit("missing history.persistence in Codex baseline")

blocks = tables(live_path.read_text())
if re.search(r"(?m)^[ \t]*history[ \t]*[.=]", blocks[0]):
    raise SystemExit(f"{live_path}: move the inline history settings into a [history] table")
for index, block in enumerate(blocks):
    if is_history.match(block):
        header, _, rest = block.partition("\n")
        rest = re.sub(r"(?m)^[ \t]*(persistence|max_bytes)[ \t]*=.*\n?", "", rest)
        blocks[index] = f"{header}\n{persistence.group(0)}\n{rest}"
        break
else:
    blocks[-1] = blocks[-1].rstrip() + f"\n\n[history]\n{persistence.group(0)}\n"

live_path.write_text("".join(blocks))
PY
echo "all history kept in $codex_config"
