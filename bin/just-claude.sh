#!/usr/bin/env bash
# just-claude — compatibility shim. Prefer the profile launchers
# (claude-justgames / claude-personal / claude-forestrie / claude-home, or the
# bare `claude` router) from ~/.config/agentfiles/wrappers.sh: they do exactly
# this AND select the profile whose settings.json carries the wif hooks and
# statusline. A bare `command claude` runs under ~/.claude and binds to nothing.
#
# This shim exists for muscle memory and for contexts that cannot source shell
# functions. It picks the profile the same way the wrappers do (direnv's
# CLAUDE_CONFIG_DIR, else the directory's scope root, else DOTFILES_ROLE), turns
# $SKILLS_PATH (herdr-task's .envrc) into --plugin-dir flags, and execs claude.
set -euo pipefail

profile_for_dir() {
  local d="$PWD" p=""
  case "$d" in
  "$HOME/Dev/justgames" | "$HOME/Dev/justgames/"*) p=justgames ;;
  "$HOME/Dev/personal/forestrie" | "$HOME/Dev/personal/forestrie/"*) p=forestrie ;;
  "$HOME/Dev/personal/home" | "$HOME/Dev/personal/home/"*) p=home ;;
  esac
  if [ -n "$p" ] && [ -d "$HOME/.claude-$p" ]; then echo "$p"; return; fi
  if [ -n "$p" ] && [ -d "$HOME/.claude-personal" ]; then echo personal; return; fi
  case "${DOTFILES_ROLE:-personal-dev}" in work-dev) echo justgames ;; *) echo personal ;; esac
}

if [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
  profile="$(profile_for_dir)"
  export CLAUDE_CONFIG_DIR="$HOME/.claude-$profile"
  echo "just-claude: profile $profile (CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR) -- next time just run: claude-$profile" >&2
fi

plugin_args=()
if [ -n "${SKILLS_PATH:-}" ]; then
  IFS=':' read -r -a dirs <<<"$SKILLS_PATH"
  for p in "${dirs[@]}"; do
    [ -n "$p" ] && plugin_args+=(--plugin-dir "$p")
  done
fi

exec claude "${plugin_args[@]}" "$@"
