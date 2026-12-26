# Minimal environment for every zsh invocation, including non-interactive
# scripts and GUI-spawned shells. Everything here reaches agents, so no secrets.
typeset -U path PATH
source "${${(%):-%N}:A:h}/shell/env.sh"
