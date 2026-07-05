#!/usr/bin/env bash
# Agent CLIs for terminal use. Installs Claude Code + Cursor Agent; defers Cursor IDE.
set -euo pipefail

DOTFILES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

UPDATE=false
DRY_RUN=false
INSTALL_IDE=false
CLAUDE_CASK="${CLAUDE_CASK:-claude-code}"

usage() {
  cat <<'EOF'
usage: agents-bootstrap.sh [options]

Install terminal agent CLIs (not full IDE apps by default):
  - Claude Code (Homebrew cask claude-code)
  - Cursor Agent (official install script; links cursor-cli cask into ~/.local/bin)

Assumes setup-macos.sh has run (Homebrew on macOS). Does not set API keys —
use direnv per repo and claude-personal / claude-justgames for OAuth profiles.

  --update       upgrade casks / agent binary
  --install-ide  also install Cursor.app (Homebrew cask cursor)
  --dry-run      print actions without changing the system
  -h, --help

After install, log in once per Claude profile:
  claude-personal    # ~/.claude-personal
  claude-justgames   # ~/.claude-justgames

Cursor Agent: agent login (single CLI login; work API keys from project direnv)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --update) UPDATE=true; shift ;;
    --install-ide) INSTALL_IDE=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h | --help) usage; exit 0 ;;
    *)
      echo "unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

run() {
  if $DRY_RUN; then
    printf '[dry-run] '
    printf '%q ' "$@"
    printf '\n'
  else
    "$@"
  fi
}

ensure_brew_path() {
  if command -v brew >/dev/null 2>&1; then
    return 0
  fi
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
  command -v brew >/dev/null 2>&1
}

ensure_local_bin_path() {
  run mkdir -p "$HOME/.local/bin"
  case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
  esac
}

cursor_agent_source_bin() {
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

link_cursor_agent_binaries() {
  local src
  src="$(cursor_agent_source_bin)" || return 1
  run ln -sfn "$src" "$HOME/.local/bin/cursor-agent"
  run ln -sfn "$src" "$HOME/.local/bin/agent"
  echo "linked agent + cursor-agent -> $src"
}

strip_cursor_agent_quarantine() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    return 0
  fi
  local dir node_file
  for dir in \
    /opt/homebrew/Caskroom/cursor-cli \
    /usr/local/Caskroom/cursor-cli \
    "$HOME/.local/share/cursor-agent"; do
    [[ -e "$dir" ]] || continue
    echo "Removing macOS quarantine from $dir ..."
    run xattr -rd com.apple.quarantine "$dir" 2>/dev/null || true
  done
  while IFS= read -r node_file; do
    [[ -n "$node_file" ]] || continue
    run xattr -d com.apple.quarantine "$node_file" 2>/dev/null || true
  done <<EOF
$(find "$HOME/.local/share/cursor-agent" /opt/homebrew/Caskroom/cursor-cli /usr/local/Caskroom/cursor-cli \
  -name 'merkle-tree-napi*.node' 2>/dev/null)
EOF
}

ensure_cursor_agent() {
  ensure_local_bin_path

  # Prefer official installer — puts agent + cursor-agent in ~/.local/bin.
  if ! command -v agent >/dev/null 2>&1 && ! command -v cursor-agent >/dev/null 2>&1; then
    if [[ "$(uname -s)" == "Darwin" ]] && ensure_brew_path && ! brew list --cask cursor-cli >/dev/null 2>&1; then
      echo "Installing Cursor Agent (official script)..."
      if $DRY_RUN; then
        echo "[dry-run] curl https://cursor.com/install -fsS | bash"
      else
        curl https://cursor.com/install -fsS | bash
      fi
    elif [[ "$(uname -s)" == "Darwin" ]] && ensure_brew_path && brew list --cask cursor-cli >/dev/null 2>&1; then
      echo "Found cursor-cli cask — linking into ~/.local/bin..."
      link_cursor_agent_binaries || {
        echo "cursor-cli cask present but binary not found; reinstalling via official script..." >&2
        curl https://cursor.com/install -fsS | bash
      }
    else
      echo "Installing Cursor Agent (official script)..."
      if $DRY_RUN; then
        echo "[dry-run] curl https://cursor.com/install -fsS | bash"
      else
        curl https://cursor.com/install -fsS | bash
      fi
    fi
  fi

  # cursor-cli cask does not add itself to PATH — always ensure ~/.local/bin links.
  link_cursor_agent_binaries 2>/dev/null || true
  strip_cursor_agent_quarantine

  if $UPDATE; then
    if command -v agent >/dev/null 2>&1; then
      echo "Updating Cursor Agent..."
      run agent update 2>/dev/null || {
        curl https://cursor.com/install -fsS | bash
        link_cursor_agent_binaries 2>/dev/null || true
      }
    else
      curl https://cursor.com/install -fsS | bash
      link_cursor_agent_binaries 2>/dev/null || true
    fi
  fi

  ensure_local_bin_path
  if command -v agent >/dev/null 2>&1; then
    echo "Cursor Agent: $(agent --version 2>/dev/null || echo installed)"
  elif command -v cursor-agent >/dev/null 2>&1; then
    link_cursor_agent_binaries
    echo "Cursor Agent: $(cursor-agent --version 2>/dev/null || echo installed)"
  else
    echo "Cursor Agent not on PATH — re-run agents-bootstrap.sh" >&2
    return 1
  fi
}

ensure_claude_code() {
  if [[ "$(uname -s)" != "Darwin" ]] || ! ensure_brew_path; then
    echo "Claude Code: install manually — https://code.claude.com/docs/en/quickstart" >&2
    return 0
  fi

  if ! brew list --cask "$CLAUDE_CASK" >/dev/null 2>&1; then
    echo "Installing Claude Code ($CLAUDE_CASK)..."
    run brew install --cask "$CLAUDE_CASK"
  elif $UPDATE; then
    echo "Updating Claude Code..."
    run brew upgrade --cask "$CLAUDE_CASK"
  fi

  ensure_local_bin_path
  if command -v claude >/dev/null 2>&1; then
    echo "Claude Code: $(claude --version 2>/dev/null || echo installed)"
  else
    echo "Claude Code cask installed — open a new shell if claude is not on PATH" >&2
  fi
}

ensure_cursor_ide() {
  if ! $INSTALL_IDE; then
    echo "Cursor IDE: skipped (use --install-ide to install Cursor.app)"
    return 0
  fi
  if [[ "$(uname -s)" != "Darwin" ]] || ! ensure_brew_path; then
    echo "Cursor IDE: install from https://cursor.com" >&2
    return 0
  fi
  if ! brew list --cask cursor >/dev/null 2>&1; then
    echo "Installing Cursor IDE..."
    run brew install --cask cursor
  elif $UPDATE; then
    run brew upgrade --cask cursor
  fi
  echo "Cursor IDE: install shell command from app (Cmd+Shift+P → Install 'cursor' command)"
}

ensure_agent_config_dirs() {
  run mkdir -p \
    "$HOME/.claude-personal" \
    "$HOME/.claude-justgames" \
    "$HOME/.cursor-personal" \
    "$HOME/.cursor-justgames"
}

# Wire terminal agents into cmux's Feed approvals, notifications, and session
# restore. Claude Code hooks are auto-injected by the cmux Claude wrapper, so
# only the other CLI agents need this. Idempotent; no-op without the cmux app.
ensure_cmux_agent_hooks() {
  local cmux_bin=/Applications/cmux.app/Contents/Resources/bin/cmux
  if [[ ! -x "$cmux_bin" ]]; then
    echo "cmux hooks: skipped (cmux app not installed)"
    return 0
  fi
  if command -v cursor-agent >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/cursor-agent" ]]; then
    echo "Installing cmux hooks for cursor-agent..."
    run "$cmux_bin" hooks cursor install --yes || true
  fi
}

main() {
  echo "agents bootstrap"
  echo "  dotfiles: $DOTFILES_ROOT"
  $UPDATE && echo "  mode: update"
  $DRY_RUN && echo "  mode: dry-run"

  ensure_agent_config_dirs
  ensure_claude_code
  ensure_cursor_agent
  ensure_cursor_ide
  ensure_cmux_agent_hooks

  cat <<EOF

Agents bootstrap complete.

Shell commands (see profiles/common/agents.sh):
  claude / claude-personal / claude-justgames   OAuth via CLAUDE_CONFIG_DIR
  agent / agent-personal / agent-justgames      terminal agent (login: agent login)
  cursor / cursor-personal / cursor-justgames   IDE only when Cursor.app installed

API keys: set in project direnv (.env.secret) — not in dotfiles.
Default claude/cursor follow DOTFILES_ROLE in ~/.config/dotfiles/local.sh

EOF
}

main "$@"
