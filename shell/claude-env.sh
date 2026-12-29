# shellcheck shell=bash
# Claude Code pastes this file into every Bash call, in zsh and bash, after its own shell
# snapshot and before the command. shell/env.sh names it in CLAUDE_ENV_FILE.

# `$SHA:scripts/x` is `$SHA` with a modifier in zsh. This also starts arrays at 0, as in bash.
[ -z "${ZSH_VERSION-}" ] || setopt ksh_arrays

# Claude Code runs `eval '<command>' && pwd`, and shells ignore `set -e` on the left of `&&`.
# The two quotes after eval keep this text, which is in the same string, from matching itself.
case "${ZSH_EXECUTION_STRING-}${BASH_EXECUTION_STRING-}" in
  *"&& eval"" 'set -e"*)
    echo "Not run: set -e does nothing here, so a failed step would not stop the next one. Use bash -euo pipefail -c '...' or a script file." >&2
    exit 2
    ;;
esac

cd() {
  builtin cd "$@" && return
  case "$PWD/" in
    */"${1%/}"/) echo "cd: the shell is already in $PWD, from an earlier call" ;;
    *) echo "cd: the shell is in $PWD" ;;
  esac >&2
  return 1
}

# Claude Code's grep function runs ugrep, which rejects patterns such as `.{0,160}x.{0,160}`.
# Use it only to search folders, where the real grep would also read node_modules and .git.
# Not on macOS, whose own grep has no -P.
claude_grep() {
  local arg
  for arg do
    case "$arg" in
      -[rR]* | -[!-]*[rR]* | --recursive | --dereference-recursive)
        \grep "$@" && return
        set -- "$?"
        echo "grep -r skips files that .gitignore lists, and complex patterns fail. To use the real grep: command grep -r" >&2
        return "$1"
        ;;
    esac
  done
  command grep "$@"
}
case "$OSTYPE" in darwin*) ;; *) alias grep=claude_grep ;; esac
