#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

passed=0
failed=0

pass() {
  printf 'PASS %s\n' "$1"
  passed=$((passed + 1))
}

fail() {
  printf 'FAIL %s: %s\n' "$1" "$2" >&2
  failed=$((failed + 1))
}

setup_isolated_env() {
  local name="$1"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_origin="$case_dir/dotbot-origin"
  local dotbot_log="$case_dir/dotbot-invocations.log"

  mkdir -p "$home_dir" "$repo_dir/scripts/bootstrap" "$repo_dir/agents" "$repo_dir/claude/agents" "$dotbot_origin/bin"
  : > "$dotbot_log"

  cat > "$dotbot_origin/bin/dotbot" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
basedir=""
config=""
while (($#)); do
  case "$1" in
    -d) shift; basedir="$1" ;;
    -c) shift; config="$1" ;;
  esac
  shift
done
if [[ -n "${DOTBOT_LOG:-}" ]]; then
  printf 'dotbot -d %s -c %s\n' "$basedir" "$config" >> "$DOTBOT_LOG"
fi
if [[ "$config" == "default.conf.yaml" ]]; then
  mkdir -p "$HOME/.codex" "$HOME/.claude" "$HOME/.gemini"
  ln -sfn "$basedir/agents/AGENTS.md" "$HOME/.codex/AGENTS.md"
  ln -sfn "$basedir/agents/AGENTS.md" "$HOME/.claude/CLAUDE.md"
  ln -sfn "$basedir/agents/AGENTS.md" "$HOME/.gemini/GEMINI.md"
  ln -sfn "$basedir/claude/agents" "$HOME/.claude/agents"
fi
EOF
  chmod +x "$dotbot_origin/bin/dotbot"

  git -C "$dotbot_origin" init -q
  git -C "$dotbot_origin" config user.name "Test User"
  git -C "$dotbot_origin" config user.email "test@example.com"
  git -C "$dotbot_origin" add bin/dotbot
  git -C "$dotbot_origin" commit -q -m "init stub dotbot"

  cp "$REPO_ROOT/install" "$repo_dir/install"
  cp "$REPO_ROOT/bootstrap.sh" "$repo_dir/bootstrap.sh"
  cp "$REPO_ROOT/scripts/bootstrap/link-dotfiles.sh" "$repo_dir/scripts/bootstrap/link-dotfiles.sh"
  if [[ -f "$REPO_ROOT/scripts/validate-instructions.sh" ]]; then
    cp "$REPO_ROOT/scripts/validate-instructions.sh" "$repo_dir/scripts/validate-instructions.sh"
  fi
  cp "$REPO_ROOT/agents/AGENTS.md" "$repo_dir/agents/AGENTS.md"
  : > "$repo_dir/claude/agents/.gitkeep"

  cat > "$repo_dir/default.conf.yaml" <<'EOF'
- link:
    ~/.codex/AGENTS.md:
      path: agents/AGENTS.md
      create: true
      relink: true
      force: true
    ~/.claude/CLAUDE.md:
      path: agents/AGENTS.md
      create: true
      relink: true
      force: true
    ~/.gemini/GEMINI.md:
      path: agents/AGENTS.md
      create: true
      relink: true
      force: true
    ~/.claude/agents:
      path: claude/agents
      create: true
      relink: true
      force: true
EOF

  cat > "$repo_dir/mac.conf.yaml" <<'EOF'
- link: {}
EOF

  git -C "$repo_dir" init -q
  git -C "$repo_dir" config user.name "Test User"
  git -C "$repo_dir" config user.email "test@example.com"
  git -C "$repo_dir" -c protocol.file.allow=always submodule add -q "$dotbot_origin" dotbot
  git -C "$repo_dir" add .
  git -C "$repo_dir" commit -q -m "initial isolated dotfiles"
}

assert_symlink_target() {
  local test_name="$1"
  local link_path="$2"
  local expected_target="$3"
  if [[ ! -L "$link_path" ]]; then
    fail "$test_name" "expected symlink at $link_path"
    return 1
  fi
  local actual_target
  actual_target="$(readlink "$link_path")"
  if [[ "$actual_target" != "$expected_target" ]]; then
    fail "$test_name" "$link_path points to $actual_target, expected $expected_target"
    return 1
  fi
  return 0
}

test_real_repo_passes() {
  local name="real_repo_passes"
  if [[ ! -x "$REPO_ROOT/scripts/validate-instructions.sh" ]]; then
    fail "$name" "scripts/validate-instructions.sh is missing or not executable"
    return
  fi
  if "$REPO_ROOT/scripts/validate-instructions.sh" "$REPO_ROOT"; then
    pass "$name"
  else
    fail "$name" "validate-instructions.sh rejected clean repository"
  fi
}

test_clean_install_and_bootstrap() {
  local name="clean_install_and_bootstrap"
  setup_isolated_env "$name"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_log="$case_dir/dotbot-invocations.log"

  if ! HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>&1; then
    fail "$name" "./install failed on clean repo"
    return
  fi

  assert_symlink_target "$name" "$home_dir/.codex/AGENTS.md" "$repo_dir/agents/AGENTS.md" || return
  assert_symlink_target "$name" "$home_dir/.claude/CLAUDE.md" "$repo_dir/agents/AGENTS.md" || return
  assert_symlink_target "$name" "$home_dir/.gemini/GEMINI.md" "$repo_dir/agents/AGENTS.md" || return

  # Clean local uncommitted edit should be preserved and allowed.
  printf '\n- Local clean note.\n' >> "$repo_dir/agents/AGENTS.md"
  if ! HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>&1; then
    fail "$name" "./install failed on clean local edit"
    return
  fi
  if ! grep -F -- "- Local clean note." "$home_dir/.claude/CLAUDE.md" >/dev/null; then
    fail "$name" "clean local edit was not preserved"
    return
  fi

  if [[ "$OSTYPE" == "darwin"* ]]; then
    if ! HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/bootstrap.sh" --only link >/dev/null 2>&1; then
      fail "$name" "./bootstrap.sh --only link failed on clean repo"
      return
    fi
    assert_symlink_target "$name" "$home_dir/.gemini/GEMINI.md" "$repo_dir/agents/AGENTS.md" || return
  fi

  pass "$name"
}

test_conflict_markers_block_fresh_install() {
  local name="conflict_markers_block_fresh_install"
  setup_isolated_env "$name"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_log="$case_dir/dotbot-invocations.log"
  local stderr_file="$case_dir/stderr.log"

  cat >> "$repo_dir/agents/AGENTS.md" <<'EOF'
<<<<<<< Updated upstream
upstream line
=======
stashed line
>>>>>>> Stashed changes
EOF

  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>"$stderr_file"; then
    fail "$name" "./install succeeded despite conflict markers in agents/AGENTS.md"
    return
  fi

  if [[ -s "$dotbot_log" ]]; then
    fail "$name" "dotbot was invoked despite conflict markers"
    return
  fi

  for rel in ".codex/AGENTS.md" ".claude/CLAUDE.md" ".gemini/GEMINI.md"; do
    if [[ -e "$home_dir/$rel" || -L "$home_dir/$rel" ]]; then
      fail "$name" "symlink $rel was created despite conflict markers"
      return
    fi
  done

  if ! grep -F "agents/AGENTS.md" "$stderr_file" >/dev/null; then
    fail "$name" "stderr did not name agents/AGENTS.md"
    return
  fi

  if [[ "$OSTYPE" == "darwin"* ]]; then
    if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/bootstrap.sh" --only link >/dev/null 2>"$stderr_file"; then
      fail "$name" "./bootstrap.sh --only link succeeded despite conflict markers"
      return
    fi
    if [[ -s "$dotbot_log" ]]; then
      fail "$name" "bootstrap.sh invoked dotbot despite conflict markers"
      return
    fi
  fi

  pass "$name"
}

test_conflict_markers_preserve_existing_symlinks() {
  local name="conflict_markers_preserve_existing_symlinks"
  setup_isolated_env "$name"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_log="$case_dir/dotbot-invocations.log"
  local prior_file="$case_dir/prior-clean-agents.md"

  printf '# Prior clean instructions\n' > "$prior_file"
  mkdir -p "$home_dir/.codex" "$home_dir/.claude" "$home_dir/.gemini"
  ln -s "$prior_file" "$home_dir/.codex/AGENTS.md"
  ln -s "$prior_file" "$home_dir/.claude/CLAUDE.md"
  ln -s "$prior_file" "$home_dir/.gemini/GEMINI.md"

  cat >> "$repo_dir/agents/AGENTS.md" <<'EOF'
<<<<<<< HEAD
ours
=======
theirs
>>>>>>> origin/master
EOF

  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>&1; then
    fail "$name" "./install succeeded on conflicted repo"
    return
  fi

  if [[ -s "$dotbot_log" ]]; then
    fail "$name" "dotbot ran on conflicted repo"
    return
  fi

  for rel in ".codex/AGENTS.md" ".claude/CLAUDE.md" ".gemini/GEMINI.md"; do
    assert_symlink_target "$name" "$home_dir/$rel" "$prior_file" || return
  done

  if [[ "$(cat "$home_dir/.claude/CLAUDE.md")" != "# Prior clean instructions" ]]; then
    fail "$name" "prior instruction content was altered"
    return
  fi

  if [[ "$OSTYPE" == "darwin"* ]]; then
    if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/bootstrap.sh" --only link >/dev/null 2>&1; then
      fail "$name" "./bootstrap.sh --only link succeeded on conflicted repo"
      return
    fi
    for rel in ".codex/AGENTS.md" ".claude/CLAUDE.md" ".gemini/GEMINI.md"; do
      assert_symlink_target "$name" "$home_dir/$rel" "$prior_file" || return
    done
  fi

  pass "$name"
}

test_git_stash_pop_unmerged_index_blocked() {
  local name="git_stash_pop_unmerged_index_blocked"
  setup_isolated_env "$name"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_log="$case_dir/dotbot-invocations.log"
  local stderr_file="$case_dir/stderr.log"

  # Reproduce a stash-pop conflict on agents/AGENTS.md.
  printf '# Local edit version\n' > "$repo_dir/agents/AGENTS.md"
  git -C "$repo_dir" stash push -q -m "local edit" -- agents/AGENTS.md
  printf '# Upstream version\n' > "$repo_dir/agents/AGENTS.md"
  git -C "$repo_dir" add agents/AGENTS.md
  git -C "$repo_dir" commit -q -m "upstream edit"
  git -C "$repo_dir" stash pop -q >/dev/null 2>&1 || true

  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>"$stderr_file"; then
    fail "$name" "./install succeeded during stash pop conflict"
    return
  fi
  if [[ -s "$dotbot_log" ]]; then
    fail "$name" "dotbot ran during stash pop conflict"
    return
  fi

  # Even if markers are cleared from working tree, an unmerged git index entry must still fail closed.
  printf '# Clean text without git add\n' > "$repo_dir/agents/AGENTS.md"
  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>"$stderr_file"; then
    fail "$name" "./install succeeded with unresolved unmerged git index entry"
    return
  fi
  if [[ -s "$dotbot_log" ]]; then
    fail "$name" "dotbot ran with unmerged git index entry"
    return
  fi
  if ! grep -F "unmerged" "$stderr_file" >/dev/null; then
    fail "$name" "stderr did not report unmerged git index entry"
    return
  fi

  pass "$name"
}

# Leave <path> unmerged in the index through a real merge conflict; "delete"
# makes our side remove it, so it is also absent from the working tree.
make_merge_conflict() {
  local repo_dir="$1" path="$2" ours="$3"
  mkdir -p "$(dirname "$repo_dir/$path")"
  printf 'base\n' > "$repo_dir/$path"
  git -C "$repo_dir" add "$path"
  git -C "$repo_dir" commit -q -m "base"
  git -C "$repo_dir" checkout -q -b theirs
  printf 'theirs\n' > "$repo_dir/$path"
  git -C "$repo_dir" commit -q -am "theirs"
  git -C "$repo_dir" checkout -q -
  if [[ "$ours" == "delete" ]]; then
    git -C "$repo_dir" rm -q "$path"
  else
    printf 'ours\n' > "$repo_dir/$path"
  fi
  git -C "$repo_dir" commit -q -am "ours"
  git -C "$repo_dir" merge theirs >/dev/null 2>&1 || true
  rm -f "$repo_dir/$path"
  [[ -n "$(git -C "$repo_dir" ls-files --unmerged -- "$path")" ]]
}

test_unrelated_unmerged_file_allowed() {
  local name="unrelated_unmerged_file_allowed"
  setup_isolated_env "$name"
  local repo_dir="$TMP_ROOT/$name/repo"

  if ! make_merge_conflict "$repo_dir" "notes.txt" edit; then
    fail "$name" "fixture did not leave notes.txt unmerged"
    return
  fi
  if ! "$repo_dir/scripts/validate-instructions.sh" "$repo_dir" >/dev/null 2>&1; then
    fail "$name" "validation failed on an unmerged file that is not a managed instruction file"
    return
  fi

  pass "$name"
}

test_deleted_managed_unmerged_file_blocked() {
  local name="deleted_managed_unmerged_file_blocked"
  setup_isolated_env "$name"
  local repo_dir="$TMP_ROOT/$name/repo"

  if ! make_merge_conflict "$repo_dir" "claude/agents/reviewer.md" delete; then
    fail "$name" "fixture did not leave reviewer.md unmerged"
    return
  fi
  if "$repo_dir/scripts/validate-instructions.sh" "$repo_dir" >/dev/null 2>&1; then
    fail "$name" "validation passed with an unmerged managed file missing from the working tree"
    return
  fi

  pass "$name"
}

test_staged_conflict_markers_blocked() {
  local name="staged_conflict_markers_blocked"
  setup_isolated_env "$name"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_log="$case_dir/dotbot-invocations.log"
  local stderr_file="$case_dir/stderr.log"

  cat >> "$repo_dir/agents/AGENTS.md" <<'EOF'
||||||| base
base line
=======
theirs
>>>>>>> branch
EOF
  git -C "$repo_dir" add agents/AGENTS.md
  # Restore clean content in working tree while staged index still holds conflict markers.
  cp "$REPO_ROOT/agents/AGENTS.md" "$repo_dir/agents/AGENTS.md"

  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>"$stderr_file"; then
    fail "$name" "./install succeeded when staged git index had conflict markers"
    return
  fi
  if [[ -s "$dotbot_log" ]]; then
    fail "$name" "dotbot ran when staged git index had conflict markers"
    return
  fi
  if ! grep -F "staged" "$stderr_file" >/dev/null; then
    fail "$name" "stderr did not mention staged conflict markers"
    return
  fi

  pass "$name"
}

test_secondary_instruction_files_checked() {
  local name="secondary_instruction_files_checked"
  setup_isolated_env "$name"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_log="$case_dir/dotbot-invocations.log"

  # 1) Conflicted file inside claude/agents/ with CRLF separator.
  printf 'line 1\r\n=======\r\nline 2\r\n' > "$repo_dir/claude/agents/reviewer.md"
  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>&1; then
    fail "$name" "./install succeeded with conflict marker in claude/agents/reviewer.md"
    return
  fi
  rm -f "$repo_dir/claude/agents/reviewer.md"

  # 2) Additional instruction target referenced in *.conf.yaml.
  mkdir -p "$repo_dir/extra"
  printf '>>>>>>> feature\n' > "$repo_dir/extra/GEMINI.md"
  cat >> "$repo_dir/mac.conf.yaml" <<'EOF'
- link:
    ~/.gemini/extra/GEMINI.md:
      path: extra/GEMINI.md
EOF
  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" >/dev/null 2>&1; then
    fail "$name" "./install succeeded with conflict marker in extra/GEMINI.md"
    return
  fi

  if [[ -s "$dotbot_log" ]]; then
    fail "$name" "dotbot ran despite secondary instruction conflict"
    return
  fi

  pass "$name"
}

test_dry_run_behavior() {
  local name="dry_run_behavior"
  setup_isolated_env "$name"
  local case_dir="$TMP_ROOT/$name"
  local home_dir="$case_dir/home"
  local repo_dir="$case_dir/repo"
  local dotbot_log="$case_dir/dotbot-invocations.log"

  if ! HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" --dry-run mac >/dev/null 2>&1; then
    fail "$name" "./install --dry-run mac failed on clean repo"
    return
  fi
  if [[ -s "$dotbot_log" ]]; then
    fail "$name" "./install --dry-run ran dotbot"
    return
  fi

  printf '<<<<<<< HEAD\n' >> "$repo_dir/agents/AGENTS.md"
  if HOME="$home_dir" DOTBOT_LOG="$dotbot_log" "$repo_dir/install" --dry-run mac >/dev/null 2>&1; then
    fail "$name" "./install --dry-run mac succeeded on conflicted repo"
    return
  fi

  pass "$name"
}

test_real_repo_passes
test_clean_install_and_bootstrap
test_conflict_markers_block_fresh_install
test_conflict_markers_preserve_existing_symlinks
test_git_stash_pop_unmerged_index_blocked
test_unrelated_unmerged_file_allowed
test_deleted_managed_unmerged_file_blocked
test_staged_conflict_markers_blocked
test_secondary_instruction_files_checked
test_dry_run_behavior

printf '\nResults: %d passed, %d failed\n' "$passed" "$failed"
if [[ $failed -gt 0 ]]; then
  exit 1
fi
