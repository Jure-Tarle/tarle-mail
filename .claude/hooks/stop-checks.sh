#!/usr/bin/env bash
# Stop hook: runs the commands in .claude/checks (one per line) before the agent
# stops, and sends it back to work once when one fails. Installed by the
# project-setup skill; edit .claude/checks, not this file.
#
# - Runs only when the working tree differs from the state that last passed, so
#   turns that changed nothing cost one git call.
# - Blocks at most once per stop: when Claude Code reports stop_hook_active, the
#   agent has already been sent back and may stop, reporting what still fails.
set -uo pipefail

input=$(cat)
case "$input" in *'"stop_hook_active":true'*|*'"stop_hook_active": true'*) exit 0 ;; esac

root="${CLAUDE_PROJECT_DIR:-$PWD}"
checks="$root/.claude/checks"
[ -f "$checks" ] || exit 0
cd "$root" || exit 0

stamp=""
if gitdir=$(git rev-parse --absolute-git-dir 2>/dev/null); then
  stamp="$gitdir/claude-checks-passed"
  state=$( { git rev-parse HEAD 2>/dev/null; git diff HEAD 2>/dev/null; git ls-files --others --exclude-standard 2>/dev/null; cat "$checks"; } | shasum -a 256 | cut -d' ' -f1)
  [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$state" ] && exit 0
fi

failed=""; output=""
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in ''|'#'*) continue ;; esac
  if ! out=$(bash -c "$line" 2>&1 </dev/null); then
    failed="$line"; output="$out"; break
  fi
done < "$checks"

if [ -z "$failed" ]; then
  [ -n "$stamp" ] && printf '%s\n' "$state" > "$stamp"
  exit 0
fi

reason="The project check \`$failed\` fails. Fix the cause (never weaken or skip the check). If you cannot, stop and tell the user exactly which check fails and why. Output (tail):
$(printf '%s' "$output" | tail -c 3000)"
if command -v jq >/dev/null 2>&1; then
  jq -n --arg r "$reason" '{decision: "block", reason: $r}'
else
  printf '%s\n' "$reason" >&2
  exit 2
fi
exit 0
