#!/usr/bin/env bash
# Keep Gemini CLI sessions for a year. The live file also holds machine-local
# settings (login type, MCP servers), so change only the retention keys.
set -euo pipefail

settings="$HOME/.gemini/settings.json"
mkdir -p "$HOME/.gemini"
grep -qs '[^[:space:]]' "$settings" || echo '{}' > "$settings"
merged="$(jq '.general.sessionRetention += {enabled: true, maxAge: "365d"}' "$settings")"
printf '%s\n' "$merged" > "$settings"
echo "set Gemini session retention in $settings"
