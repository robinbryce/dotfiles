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

# Helper functions must NOT be named with a leading underscore. Claude Code's
# shell-snapshot (used by its Bash tool and `!` commands) captures public
# functions but filters out `_`-prefixed ones, so a public wrapper that calls
# an `_helper` breaks there with "_helper: command not found". Keep helpers
# unprefixed so the wrappers work in every shell.
cursor_ide() {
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
  cursor_ide "$HOME/.cursor-personal" "$@"
}

cursor-justgames() {
  cursor_ide "$HOME/.cursor-justgames" "$@"
}

cursor() {
  case "${DOTFILES_ROLE:-personal-dev}" in
  work-dev) cursor-justgames "$@" ;;
  *) cursor-personal "$@" ;;
  esac
}

# Claude / pi launchers come from `agentfiles bootstrap` (plan-2610-01 D1/D7):
# claude-<profile> / pi-<profile> for every bootstrapped profile, a `claude`
# router that picks the profile from direnv's CLAUDE_CONFIG_DIR or the
# directory's scope root, and SKILLS_PATH -> --plugin-dir so a herdr-task
# container's repo skills load. Only a profile launcher binds the session to
# its wif stream (the hooks live in the profile's settings.json), which is why
# these are the only claude launchers to use. Regenerate with
# `agentfiles wrappers`. The block below is the pre-agentfiles fallback.
AGENTFILES_WRAPPERS="${AGENTFILES_WRAPPERS:-$HOME/.config/agentfiles/wrappers.sh}"
if [ -r "$AGENTFILES_WRAPPERS" ]; then
  # shellcheck source=/dev/null
  . "$AGENTFILES_WRAPPERS"
else
  claude_with_config() {
    local config_dir="$1"
    shift
    if ! command -v claude >/dev/null 2>&1; then
      echo "claude not found — run ~/dotfiles/bin/agents-bootstrap.sh" >&2
      return 127
    fi
    CLAUDE_CONFIG_DIR="$config_dir" command claude "$@"
  }

  claude-personal() {
    claude_with_config "$HOME/.claude-personal" "$@"
  }

  claude-justgames() {
    claude_with_config "$HOME/.claude-justgames" "$@"
  }

  claude() {
    case "${DOTFILES_ROLE:-personal-dev}" in
    work-dev) claude-justgames "$@" ;;
    *) claude-personal "$@" ;;
    esac
  }

  # pi (pi.dev) mirrors the claude() pattern: PI_CODING_AGENT_DIR selects the
  # profile (default would be ~/.pi/agent; the wrappers always pin a profile
  # dir, so bare `command pi` is the only way to hit the default). Each profile
  # dir gets an AGENTS.md symlink to the agentfiles router via
  # agents-bootstrap.sh.
  pi_with_config() {
    local config_dir="$1"
    shift
    if ! command -v pi >/dev/null 2>&1; then
      echo "pi not found — run ~/dotfiles/bin/agents-bootstrap.sh" >&2
      return 127
    fi
    PI_CODING_AGENT_DIR="$config_dir" command pi "$@"
  }

  pi-personal() {
    pi_with_config "$HOME/.pi-personal" "$@"
  }

  pi-justgames() {
    pi_with_config "$HOME/.pi-justgames" "$@"
  }

  pi() {
    case "${DOTFILES_ROLE:-personal-dev}" in
    work-dev) pi-justgames "$@" ;;
    *) pi-personal "$@" ;;
    esac
  }
fi

# agentfiles profiles (robinbryce/agentfiles, plan 2610-01): `agentfiles
# bootstrap` generates per-profile wrappers (claude-<profile>, pi-<profile>,
# claude-local) and claude()/pi() variants that honour a direnv-exported
# CLAUDE_CONFIG_DIR / PI_CODING_AGENT_DIR before falling back to DOTFILES_ROLE.
# Sourced last so they override the definitions above when present.
if [[ -f "$HOME/.config/agentfiles/wrappers.sh" ]]; then
  # shellcheck source=/dev/null
  . "$HOME/.config/agentfiles/wrappers.sh"
fi

agent_bin() {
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
  bin="$(agent_bin)" || {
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
