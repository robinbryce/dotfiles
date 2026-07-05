# Agent CLI wrappers — sourced after machine-role.sh (needs DOTFILES_ROLE).
#
# API keys: never set ANTHROPIC_API_KEY or CURSOR_API_KEY here. Project
# direnv (.envrc / .env.secret) and nvim nvf (startup cwd vs ~/Dev/justgames)
# own keys per tree — same as before.
#
# Legacy `alias cursor-*='cursor --user-data-dir …'` stacks --user-data-dir
# twice when combined with the cursor() router below. Drop any manual aliases
# so these functions win (bash prefers aliases over functions when both exist).

unalias cursor-justgames 2>/dev/null || true
unalias cursor-personal 2>/dev/null || true

_cursor_ide() {
  local user_data_dir="$1"
  shift
  if ! command -v cursor >/dev/null 2>&1; then
    echo "Cursor IDE not installed (deferred). Use agent/agent-personal for terminal work," >&2
    echo "or install Cursor.app and run: Shell Command: Install 'cursor' in PATH" >&2
    return 127
  fi
  command cursor --user-data-dir "$user_data_dir" "$@"
}

cursor-personal() {
  _cursor_ide "$HOME/.cursor-personal" "$@"
}

cursor-justgames() {
  _cursor_ide "$HOME/.cursor-justgames" "$@"
}

cursor() {
  case "${DOTFILES_ROLE:-personal-dev}" in
  work-dev) cursor-justgames "$@" ;;
  *) cursor-personal "$@" ;;
  esac
}

_claude_with_config() {
  local config_dir="$1"
  shift
  if ! command -v claude >/dev/null 2>&1; then
    echo "claude not found — run ~/dotfiles/bin/agents-bootstrap.sh" >&2
    return 127
  fi
  CLAUDE_CONFIG_DIR="$config_dir" command claude "$@"
}

claude-personal() {
  _claude_with_config "$HOME/.claude-personal" "$@"
}

claude-justgames() {
  _claude_with_config "$HOME/.claude-justgames" "$@"
}

claude() {
  case "${DOTFILES_ROLE:-personal-dev}" in
  work-dev) claude-justgames "$@" ;;
  *) claude-personal "$@" ;;
  esac
}

_agent_bin() {
  if [[ -x "$HOME/.local/bin/agent" ]]; then
    echo "$HOME/.local/bin/agent"
    return 0
  fi
  if [[ -x "$HOME/.local/bin/cursor-agent" ]]; then
    echo "$HOME/.local/bin/cursor-agent"
    return 0
  fi
  if command -v agent >/dev/null 2>&1; then
    command -v agent
    return 0
  fi
  if command -v cursor-agent >/dev/null 2>&1; then
    command -v cursor-agent
    return 0
  fi
  local candidate
  for candidate in \
    /opt/homebrew/Caskroom/cursor-cli/*/dist-package/cursor-agent \
    /usr/local/Caskroom/cursor-cli/*/dist-package/cursor-agent \
    "$HOME/.local/share/cursor-agent"/versions/*/cursor-agent; do
    [[ -x "$candidate" ]] || continue
    echo "$candidate"
    return 0
  done
  return 1
}

agent() {
  local bin
  bin="$(_agent_bin)" || {
    echo "agent not found — run ~/dotfiles/bin/agents-bootstrap.sh" >&2
    return 127
  }
  command "$bin" "$@"
}

# Cursor Agent CLI shares one login profile today. Per-repo CURSOR_API_KEY from
# direnv selects work keys in ~/Dev/justgames trees (parallel to nvf in nvim).
agent-personal() {
  agent "$@"
}

agent-justgames() {
  agent "$@"
}
