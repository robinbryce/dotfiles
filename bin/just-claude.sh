#!/usr/bin/env bash
# just-claude — claude cli wrapper that turns $SKILLS_PATH (a colon-separated
# list of absolute plugin-dir paths, set by herdr-task's generated .envrc)
# into --plugin-dir flags, so each repo's just-agents skills auto-load for
# the whole herdr-task workspace instead of only the repo you're editing.
set -euo pipefail

plugin_args=()
if [ -n "${SKILLS_PATH:-}" ]; then
  IFS=':' read -ra _just_claude_skills_path <<<"$SKILLS_PATH"
  for p in "${_just_claude_skills_path[@]}"; do
    [ -n "$p" ] && plugin_args+=(--plugin-dir "$p")
  done
fi

exec claude "${plugin_args[@]}" "$@"
