#!/usr/bin/env bash

set -euo pipefail

DOTFILES_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DOTFILES_DIR="$(cd "$DOTFILES_DIR" && pwd)"

# Standard git conflict markers (default + diff3/zdiff3).
CONFLICT_PATTERN='^(<{7}([[:space:]]|$)|\|{7}([[:space:]]|$)|={7}$|>{7}([[:space:]]|$))'

targets=()
failures=0

add_target() {
  local rel="$1"
  rel="${rel#./}"
  [[ -n "$rel" ]] || return 0
  if ((${#targets[@]} > 0)); then
    local existing
    for existing in "${targets[@]}"; do
      [[ "$existing" == "$rel" ]] && return 0
    done
  fi
  targets+=("$rel")
}

# Always validate the canonical shared instruction file plus any files under
# agents/, claude/agents/, and instruction targets declared in *.conf.yaml.
add_target "agents/AGENTS.md"

for dir in "agents" "claude/agents"; do
  if [[ -d "$DOTFILES_DIR/$dir" ]]; then
    while IFS= read -r -d '' file; do
      add_target "${file#"$DOTFILES_DIR/"}"
    done < <(find "$DOTFILES_DIR/$dir" -type f -print0 | LC_ALL=C sort -z)
  fi
done

for conf in "$DOTFILES_DIR"/*.conf.yaml; do
  [[ -f "$conf" ]] || continue
  while IFS= read -r rel_path; do
    add_target "$rel_path"
  done < <(
    awk '
      {
        line = $0
        sub(/[[:space:]]*#.*$/, "", line)
        if (line ~ /^[[:space:]]*path:[[:space:]]*/) {
          sub(/^[[:space:]]*path:[[:space:]]*/, "", line)
        } else if (line ~ /^[[:space:]]*[^:]+:[[:space:]]+[^[:space:]]/) {
          sub(/^[[:space:]]*[^:]+:[[:space:]]+/, "", line)
        } else {
          next
        }
        sub(/[[:space:]]+$/, "", line)
        gsub(/^["'\'']|["'\'']$/, "", line)
        sub(/^\.\//, "", line)
        if (line ~ /(^|\/)(AGENTS|CLAUDE|GEMINI)\.md$/) {
          print line
        }
      }
    ' "$conf"
  )
done

in_git_repo=false
if command -v git >/dev/null 2>&1 && git -C "$DOTFILES_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  in_git_repo=true
fi

if $in_git_repo; then
  # Include the managed directories so a conflicted file that is missing from the
  # working tree (modify/delete), and so not in targets, still fails.
  unmerged_paths="$(git -C "$DOTFILES_DIR" --literal-pathspecs -c core.quotepath=false \
    ls-files --unmerged -- agents claude/agents "${targets[@]}" | cut -f2- | LC_ALL=C sort -u)"
  if [[ -n "$unmerged_paths" ]]; then
    printf 'ERROR: unresolved git unmerged index entries for managed instruction files in %s:\n' "$DOTFILES_DIR" >&2
    while IFS= read -r path; do
      [[ -n "$path" ]] && printf '  - %s\n' "$path" >&2
    done <<< "$unmerged_paths"
    failures=$((failures + 1))
  fi
fi

if ((${#targets[@]} > 0)); then
  for rel in "${targets[@]}"; do
    abs="$DOTFILES_DIR/$rel"
    if [[ ! -f "$abs" || ! -r "$abs" ]]; then
      printf 'ERROR: missing or unreadable managed instruction file: %s\n' "$rel" >&2
      failures=$((failures + 1))
      continue
    fi

    if matches="$(tr -d '\r' < "$abs" | grep -nE "$CONFLICT_PATTERN")"; then
      printf 'ERROR: git conflict markers detected in %s:\n' "$rel" >&2
      while IFS= read -r match; do
        printf '  %s\n' "$match" >&2
      done <<< "$matches"
      failures=$((failures + 1))
    fi

    if $in_git_repo && git -C "$DOTFILES_DIR" cat-file -e ":./$rel" 2>/dev/null; then
      if staged_matches="$(git -C "$DOTFILES_DIR" show ":./$rel" | tr -d '\r' | grep -nE "$CONFLICT_PATTERN")"; then
        printf 'ERROR: git conflict markers detected in staged git index for %s:\n' "$rel" >&2
        while IFS= read -r match; do
          printf '  %s\n' "$match" >&2
        done <<< "$staged_matches"
        failures=$((failures + 1))
      fi
    fi
  done
fi

if ((failures > 0)); then
  cat >&2 <<'EOF'
Refusing to create or update dotfiles symlinks while instruction files are conflicted or unmerged.
Resolve conflicts cleanly (do not run `git stash pop` onto live symlinked instruction files;
reconcile local edits in a clean branch/worktree or inspect with `git stash show -p`), then retry.
EOF
  exit 1
fi
