#!/usr/bin/env bash
# Symlink dotfiles into $HOME. Idempotent; safe to re-run after git pull.
set -euo pipefail

DOTFILES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="auto"
WITH_OPS_GIT=false
SKIP_NEOVIM=false
WITH_TAILSCALE=false

usage() {
  cat <<'EOF'
usage: install.sh [options]

  --profile macos|linux|linux-minimal|auto   default: auto
  --with-ops-git                            enable ~/Dev/tooling/ops/ identity
  --skip-neovim                             skip bin/install-neovim.sh
  --with-tailscale                          install tailscale (Linux profiles only;
                                             may prompt for sudo -- opt-in since this
                                             script is otherwise sudo-free)
  -h, --help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)
      PROFILE="${2:?}"
      shift 2
      ;;
    --with-ops-git)
      WITH_OPS_GIT=true
      shift
      ;;
    --skip-neovim)
      SKIP_NEOVIM=true
      shift
      ;;
    --with-tailscale)
      WITH_TAILSCALE=true
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

resolve_profile() {
  if [[ "$PROFILE" != "auto" ]]; then
    echo "$PROFILE"
    return
  fi
  case "$(uname -s)" in
    Darwin) echo "macos" ;;
    Linux) echo "linux-minimal" ;;
    *) echo "linux-minimal" ;;
  esac
}

PROFILE="$(resolve_profile)"
case "$PROFILE" in
  macos | linux | linux-minimal) ;;
  *)
    echo "invalid profile: $PROFILE" >&2
    exit 1
    ;;
esac

echo "dotfiles: $DOTFILES_ROOT"
echo "profile:  $PROFILE"

mkdir -p "$HOME/.config/dotfiles"
printf '%s\n' "$PROFILE" >"$HOME/.config/dotfiles/profile"

if [[ ! -f "$HOME/.config/dotfiles/local.sh" ]]; then
  cp "$DOTFILES_ROOT/config/dotfiles/local.sh.example" "$HOME/.config/dotfiles/local.sh"
  echo "created ~/.config/dotfiles/local.sh from example"
fi

link_file() {
  local src="$1" dest="$2"
  mkdir -p "$(dirname "$dest")"
  if [[ -L "$dest" ]]; then
    ln -sfn "$src" "$dest"
    echo "linked $dest -> $src"
    return 0
  fi
  if [[ -e "$dest" ]]; then
    local backup="${dest}.pre-dotfiles-$(date +%Y%m%d)"
    if [[ ! -e "$backup" ]]; then
      mv "$dest" "$backup"
      echo "backed up $dest -> $backup"
    else
      echo "skip $dest (exists; backup already present)" >&2
      return 1
    fi
  fi
  ln -sfn "$src" "$dest"
  echo "linked $dest -> $src"
}

link_file "$DOTFILES_ROOT/home/.bashrc" "$HOME/.bashrc"
link_file "$DOTFILES_ROOT/home/.envrc" "$HOME/.envrc"
link_file "$DOTFILES_ROOT/home/.gitconfig" "$HOME/.gitconfig"

if [[ "$PROFILE" == "linux-minimal" ]]; then
  link_file "$DOTFILES_ROOT/profiles/linux-minimal/tmux.conf" "$HOME/.tmux.conf"
else
  link_file "$DOTFILES_ROOT/home/.tmux.conf" "$HOME/.tmux.conf"
fi

link_tmuxinator_configs() {
  local src_dir="$DOTFILES_ROOT/config/tmuxinator"
  local dest_dir="$HOME/.config/tmuxinator"
  if [[ ! -d "$src_dir" ]]; then
    return 0
  fi
  mkdir -p "$dest_dir"
  shopt -s nullglob
  local src
  for src in "$src_dir"/*.yml; do
    link_file "$src" "$dest_dir/$(basename "$src")"
  done
  shopt -u nullglob
}

link_tmuxinator_configs

link_cmux_configs() {
  # cmux (macOS terminal app) + the ghostty config it uses for rendering.
  # Shortcuts and other synced settings live in config/cmux/settings.json;
  # anything left commented there stays per-machine in the Settings UI store.
  if [[ "$(uname)" != "Darwin" ]]; then
    return 0
  fi
  local f
  for f in cmux.json settings.json cmux-dev.json; do
    link_file "$DOTFILES_ROOT/config/cmux/$f" "$HOME/.config/cmux/$f"
  done
  link_file "$DOTFILES_ROOT/config/cmux/icons" "$HOME/.config/cmux/icons"
  link_file "$DOTFILES_ROOT/config/ghostty/config" "$HOME/.config/ghostty/config"
}

link_cmux_configs

link_herdr_config() {
  # herdr (tmux-like agent multiplexer, installed alongside tmux). The config
  # binds ctrl+h/j/k/l to herdr-nav for vim-tmux-navigator style navigation, so
  # the helper has to land on disk before the config references it.
  link_file "$DOTFILES_ROOT/bin/herdr-nav.sh" "$HOME/.local/bin/herdr-nav"
  # herdr-task: multi-repo task workspaces (the tmuxinator replacement).
  link_file "$DOTFILES_ROOT/bin/herdr-task.sh" "$HOME/.local/bin/herdr-task"
  # herdr-dispatch: start and drive named agents in a herdr-task workspace.
  link_file "$DOTFILES_ROOT/bin/herdr-dispatch.sh" "$HOME/.local/bin/herdr-dispatch"
  # herdr-task-done: safe teardown of a herdr-task workspace (keeps unmerged
  # work); herdr-task-force-clean: the same teardown with no safety net.
  link_file "$DOTFILES_ROOT/bin/herdr-task-done.sh" "$HOME/.local/bin/herdr-task-done"
  link_file "$DOTFILES_ROOT/bin/herdr-task-force-clean.sh" "$HOME/.local/bin/herdr-task-force-clean"
  # herdr-task-refresh: fast-forward every worktree in a herdr-task container
  # to its default branch (maintenance for long-running/standing containers).
  link_file "$DOTFILES_ROOT/bin/herdr-task-refresh.sh" "$HOME/.local/bin/herdr-task-refresh"
  # just-claude: claude cli wrapper that turns a herdr-task-generated
  # SKILLS_PATH into --plugin-dir flags (see bin/herdr-task.envrc.tmpl).
  link_file "$DOTFILES_ROOT/bin/just-claude.sh" "$HOME/.local/bin/just-claude"
  link_file "$DOTFILES_ROOT/config/herdr/config.toml" "$HOME/.config/herdr/config.toml"
  if command -v herdr >/dev/null 2>&1; then
    herdr config check || echo "herdr: config check failed" >&2
  fi
}

link_herdr_config

# agentfiles scope-link helper on PATH (see bin/agentfiles-link.sh):
# wires a repo's AGENTS.md/CLAUDE.md to an agentfiles scope for cursor-agent
# and Claude Code.
link_file "$DOTFILES_ROOT/bin/agentfiles-link.sh" "$HOME/.local/bin/agentfiles-link"

install_tpm_plugins() {
  local tpm_dir="$HOME/.tmux/plugins/tpm"
  if [[ ! -d "$tpm_dir" ]]; then
    echo "Cloning TPM..."
    git clone https://github.com/tmux-plugins/tpm "$tpm_dir"
  else
    echo "TPM: already present"
  fi
  echo "Installing tmux plugins (headless)..."
  TMUX_PLUGIN_MANAGER_PATH="$HOME/.tmux/plugins" "$tpm_dir/bin/install_plugins" || true
  echo "Cleaning removed tmux plugins..."
  TMUX_PLUGIN_MANAGER_PATH="$HOME/.tmux/plugins" "$tpm_dir/bin/clean_plugins" || true
}

install_tpm_plugins

install_graphite_cli() {
  if [[ "$PROFILE" == "linux-minimal" ]]; then
    return 0
  fi
  if command -v gt >/dev/null 2>&1; then
    echo "gt (Graphite CLI): already installed"
    return 0
  fi
  if ! command -v npm >/dev/null 2>&1; then
    echo "gt (Graphite CLI): skipped (npm not found)" >&2
    return 0
  fi
  echo "Installing gt (Graphite CLI) via npm..."
  npm install -g @withgraphite/graphite-cli
}

install_graphite_cli

# dox: the docs checker (robinbryce/dox). Installed as a uv tool from a pinned
# tag; bump DOX_VERSION to upgrade. Which rules it checks comes from the
# schema repo a scope sets in its .envrc (DOX_SCHEMA_REPO), not from here.
DOX_VERSION="v0.2.0"

install_dox_cli() {
  if [[ "$PROFILE" == "linux-minimal" ]]; then
    return 0
  fi
  if ! command -v uv >/dev/null 2>&1; then
    echo "dox: skipped (uv not found; https://docs.astral.sh/uv/)" >&2
    return 0
  fi
  local want="dox ${DOX_VERSION#v}"
  if command -v dox >/dev/null 2>&1 && [[ "$(dox --version 2>/dev/null)" == "$want" ]]; then
    echo "dox: already installed ($want)"
    return 0
  fi
  echo "Installing dox ${DOX_VERSION} via uv tool..."
  uv tool install --force --python 3.12 "git+https://github.com/robinbryce/dox@${DOX_VERSION}"
}

install_dox_cli

install_tailscale() {
  # Opt-in (unlike everything else in this script): the official installer
  # needs sudo (adds a repo, installs the package, enables the systemd
  # service), and this script is otherwise sudo-free. macOS installs tailscale
  # via Brewfile/bootstrap-macos.sh instead, which registers the background
  # service via `brew services`.
  if ! $WITH_TAILSCALE; then
    return 0
  fi
  if [[ "$PROFILE" != "linux" && "$PROFILE" != "linux-minimal" ]]; then
    echo "tailscale: skipped (macOS installs via Brewfile/bootstrap-macos.sh)" >&2
    return 0
  fi
  if command -v tailscale >/dev/null 2>&1; then
    echo "tailscale: already installed"
    return 0
  fi
  echo "Installing tailscale (official installer; may prompt for sudo)..."
  curl -fsSL https://tailscale.com/install.sh | sh
}

install_tailscale

setup_moshi_hook() {
  # moshi-hook (installed via Brewfile, tap rjyo/moshi): bridges AI coding
  # agent approvals to the Moshi mobile app. `host setup` pairs this machine
  # for Moshi's SSH/Mosh remote access -- distinct from `moshi-hook pair`,
  # which pairs individual agent hooks and needs a pairing token entered by
  # hand, so it stays a manual step.
  if [[ "$(uname -s)" != "Darwin" ]]; then
    return 0
  fi
  if ! command -v moshi-hook >/dev/null 2>&1; then
    return 0
  fi
  if moshi-hook host list 2>/dev/null | grep -q .; then
    echo "moshi-hook: host already paired"
    return 0
  fi
  echo "Setting up moshi-hook host access (may prompt for sudo to enable Remote Login)..."
  moshi-hook host setup
}

setup_moshi_hook

if [[ "$(uname -s)" == "Darwin" ]]; then
  link_file "$DOTFILES_ROOT/home/.bash_profile" "$HOME/.bash_profile"
fi

if $WITH_OPS_GIT; then
  mkdir -p "$HOME/Dev/tooling/ops"
  cp "$DOTFILES_ROOT/git/gitconfig-ops.example" "$HOME/.gitconfig-ops"
  git config --global includeIf.gitdir:"$HOME/Dev/tooling/ops/".path "$HOME/.gitconfig-ops"
  echo "enabled personal ops git identity for ~/Dev/tooling/ops/"
fi

if ! $SKIP_NEOVIM; then
  DOTFILES_PROFILE="$PROFILE" "$DOTFILES_ROOT/bin/install-neovim.sh"
fi

cat <<EOF

Install complete (profile=$PROFILE).

Next steps:
  - new shell: exec bash -l
  - macOS from zero: ~/dotfiles/bin/bootstrap-macos.sh (brew, bash 5, ~/Dev layout)
  - tmux TPM (once): git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
  - tmuxinator layouts: config/tmuxinator/*.yml (devmux, muxper, tmuxinator start …)
  - edit ~/.config/dotfiles/local.sh (DOTFILES_ROLE, optional git includes)
  - tailscale: tailscale up  (first-run login; see README for MagicDNS note)

EOF
