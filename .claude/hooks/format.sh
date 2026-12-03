#!/usr/bin/env bash
# PostToolUse hook (Edit|Write): formats the file that was just written with the
# formatter this project already uses. It never blocks and never installs
# anything: no formatter for the file type means nothing happens. Installed by
# the project-setup skill.
set -uo pipefail

input=$(cat)
if command -v jq >/dev/null 2>&1; then
  file=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
else
  file=$(printf '%s' "$input" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("file_path",""))' 2>/dev/null)
fi
root="${CLAUDE_PROJECT_DIR:-$PWD}"
[ -n "${file:-}" ] && [ -f "$file" ] || exit 0
case "$file" in "$root"/*) ;; *) exit 0 ;; esac          # only files inside the project
case "$file" in */node_modules/*|*/.git/*|*/dist/*|*/build/*|*/.next/*) exit 0 ;; esac
cd "$root" || exit 0

have() { command -v "$1" >/dev/null 2>&1; }
bin() { [ -x "node_modules/.bin/$1" ] && printf '%s' "node_modules/.bin/$1"; }

case "$file" in
  *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.json|*.jsonc|*.css|*.scss|*.html|*.vue|*.svelte|*.md|*.mdx|*.yml|*.yaml)
    if { [ -f biome.json ] || [ -f biome.jsonc ]; } && b=$(bin biome); then "$b" format --write "$file"
    elif p=$(bin prettier); then "$p" --write --ignore-unknown --log-level warn "$file"
    fi ;;
  *.py)
    if [ -x .venv/bin/ruff ]; then .venv/bin/ruff format -q "$file"
    elif have ruff; then ruff format -q "$file"
    elif have black; then black -q "$file"
    fi ;;
  *.go) have gofmt && gofmt -w "$file" ;;
  *.rs) have rustfmt && rustfmt --edition 2021 "$file" ;;
  *.swift)
    if have swiftformat; then swiftformat --quiet "$file"
    elif have swift-format; then swift-format format -i "$file"
    fi ;;
  *.sh|*.bash) have shfmt && shfmt -w "$file" ;;
esac >/dev/null 2>&1
exit 0
