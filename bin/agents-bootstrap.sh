#!/usr/bin/env bash
# Agent CLIs for terminal use. Installs Claude Code + Cursor Agent + pi; defers Cursor IDE.
set -euo pipefail

DOTFILES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

UPDATE=false
DRY_RUN=false
INSTALL_IDE=false
CLAUDE_CASK="${CLAUDE_CASK:-claude-code}"
PI_NPM_PKG="${PI_NPM_PKG:-@earendil-works/pi-coding-agent}"

usage() {
  cat <<'EOF'
usage: agents-bootstrap.sh [options]

Install terminal agent CLIs (not full IDE apps by default):
  - Claude Code (Homebrew cask claude-code)
  - Cursor Agent (official install script; links cursor-cli cask into ~/.local/bin)
  - pi coding agent (npm global @earendil-works/pi-coding-agent; node via mise)

Assumes setup-macos.sh has run (Homebrew on macOS). pi needs node/npm —
run bin/languages-bootstrap.sh first on a fresh machine. Does not set API
keys — use direnv per repo and claude-personal / claude-justgames for OAuth
profiles.

  --update       upgrade casks / agent binary
  --install-ide  also install Cursor.app (Homebrew cask cursor)
  --dry-run      print actions without changing the system
  -h, --help

After install, log in once per Claude profile:
  claude-personal    # ~/.claude-personal
  claude-justgames   # ~/.claude-justgames

Cursor Agent: agent login (single CLI login; work API keys from project direnv)
pi: pi-personal / pi-justgames, then /login (or ANTHROPIC_API_KEY via direnv)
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

# npm from PATH, else via mise (languages-bootstrap.sh installs node lts).
npm_global() {
  if command -v npm >/dev/null 2>&1; then
    run npm "$@"
  elif command -v mise >/dev/null 2>&1; then
    run mise exec -- npm "$@"
  else
    return 127
  fi
}

ensure_pi() {
  ensure_brew_path || true # mise is brew-installed

  if ! command -v pi >/dev/null 2>&1; then
    echo "Installing pi coding agent ($PI_NPM_PKG)..."
    npm_global install -g --ignore-scripts "$PI_NPM_PKG" || {
      echo "pi: npm unavailable — run bin/languages-bootstrap.sh first, then re-run" >&2
      return 1
    }
  elif $UPDATE; then
    echo "Updating pi..."
    npm_global install -g --ignore-scripts "${PI_NPM_PKG}@latest"
  fi

  if command -v pi >/dev/null 2>&1; then
    echo "pi: $(pi --version 2>/dev/null || echo installed)"
  elif ! $DRY_RUN; then
    if command -v mise >/dev/null 2>&1 && mise exec -- pi --version >/dev/null 2>&1; then
      echo "pi: $(mise exec -- pi --version) (via mise — open a new shell for PATH)"
    else
      echo "pi installed but not on PATH — open a new shell and re-run to verify" >&2
    fi
  fi
}

# Wire pi's global AGENTS.md hook to the agentfiles router (see
# agentfiles/harness/pi.md). pi loads $PI_CODING_AGENT_DIR/AGENTS.md (default
# ~/.pi/agent) in every session; the profile dirs are selected by the pi()
# wrappers in profiles/common/agents.sh. Relinks symlinks only — never
# clobbers a real file.
ensure_pi_agentfiles() {
  local router="$HOME/agentfiles/USER-PI.md" dir dest
  if [[ ! -f "$router" ]]; then
    echo "pi agentfiles hook: skipped (no $router — clone robinbryce/agentfiles)"
    return 0
  fi
  for dir in "$HOME/.pi/agent" "$HOME/.pi-personal" "$HOME/.pi-justgames"; do
    dest="$dir/AGENTS.md"
    if [[ -e "$dest" && ! -L "$dest" ]]; then
      echo "pi agentfiles hook: skip $dest (real file — not overwriting)" >&2
      continue
    fi
    run ln -sfn "$router" "$dest"
  done
  echo "pi: global AGENTS.md -> agentfiles router"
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
    "$HOME/.cursor-justgames" \
    "$HOME/.pi/agent" \
    "$HOME/.pi-personal" \
    "$HOME/.pi-justgames"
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
  if command -v pi >/dev/null 2>&1; then
    echo "Installing cmux hooks for pi..."
    run "$cmux_bin" hooks pi install --yes || true
    link_pi_cmux_extension
  fi
}

# cmux installs its pi extension into the default ~/.pi/agent/extensions/,
# but pi discovers extensions from $PI_CODING_AGENT_DIR/extensions/ — so the
# pi-personal / pi-justgames profile dirs need a link to it, or cmux Feed
# telemetry and session restore silently vanish under the pi() wrappers.
link_pi_cmux_extension() {
  local ext="$HOME/.pi/agent/extensions/cmux-session.ts" dir dest
  [[ -e "$ext" ]] || return 0
  for dir in "$HOME/.pi-personal" "$HOME/.pi-justgames"; do
    dest="$dir/extensions/cmux-session.ts"
    if [[ -e "$dest" && ! -L "$dest" ]]; then
      echo "pi cmux extension: skip $dest (real file — not overwriting)" >&2
      continue
    fi
    run mkdir -p "$dir/extensions"
    run ln -sfn "$ext" "$dest"
  done
  echo "pi: cmux extension linked into profile dirs"
}

main() {
  echo "agents bootstrap"
  echo "  dotfiles: $DOTFILES_ROOT"
  $UPDATE && echo "  mode: update"
  $DRY_RUN && echo "  mode: dry-run"

  ensure_agent_config_dirs
  ensure_claude_code
  ensure_cursor_agent
  ensure_pi
  ensure_pi_agentfiles
  ensure_cursor_ide
  ensure_cmux_agent_hooks

  cat <<EOF

Agents bootstrap complete.

Shell commands (see profiles/common/agents.sh):
  claude / claude-personal / claude-justgames   OAuth via CLAUDE_CONFIG_DIR
  agent / agent-personal / agent-justgames      terminal agent (login: agent login)
  pi / pi-personal / pi-justgames               profiles via PI_CODING_AGENT_DIR (login: /login)
  cursor / cursor-personal / cursor-justgames   IDE only when Cursor.app installed

API keys: set in project direnv (.env.secret) — not in dotfiles.
Default claude/cursor follow DOTFILES_ROLE in ~/.config/dotfiles/local.sh

EOF
}

main "$@"
