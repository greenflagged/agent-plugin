#!/bin/sh
# PreToolUse hook for the Greenflagged plugin. Two harnesses run it:
# Claude Code (hooks/hooks.json, matcher Bash) with no argument, and Google
# Antigravity (hooks.json at the plugin root, matcher run_command) with the
# argument "antigravity".
#
# This wrapper finds node and hands the hook input to pre-install-check.js,
# which decides whether to pause the command. The wrapper exists so the
# common case stays cheap: most shell commands never mention a package
# manager, and those exit here without starting node.
#
# The hook fails open. It always exits 0, and any error means no output,
# which the harness treats as "allow". A broken hook must never block a
# user's shell. Exit 2 would block, so it is never used.

input=$(cat) || exit 0

# Cheap prefilter. Only input that mentions a package manager goes on to node.
# It matches the whole hook JSON, not just the command, so a working directory
# whose path contains "npm", "bun" or "yarn" sends every shell command to node.
# "*bun*" also matches words like "bundle". A false hit costs one node spawn.
case "$input" in
  *npm*|*npx*|*pnpm*|*yarn*|*bun*|*dlx*) ;;
  *) exit 0 ;;
esac

# The script sits beside this wrapper, so no harness's root variable is needed.
script=$(dirname "$0")/pre-install-check.js

# Hook processes may not inherit an interactive shell's PATH, so fall back to
# an nvm-installed node (the last one the glob lists). With no node we allow:
# a standalone pnpm or bun install without node gets no pause.
node=$(command -v node 2>/dev/null)
if [ -z "$node" ]; then
  for candidate in "${NVM_DIR:-$HOME/.nvm}"/versions/node/*/bin/node; do
    [ -x "$candidate" ] && node=$candidate
  done
fi
[ -n "$node" ] || exit 0

printf '%s' "$input" | "$node" "$script" "$@" 2>/dev/null || true
exit 0
