#!/usr/bin/env bash
# One-shot macOS setup: CLT, Homebrew, Brewfile tools, bash 5 login shell,
# ~/Dev layout, dotfile symlinks. Idempotent; safe to re-run after git pull.
set -euo pipefail

DOTFILES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BREWFILE="$DOTFILES_ROOT/Brewfile"

DRY_RUN=false
SKIP_CLT=false
SKIP_BREW=false
SKIP_BUNDLE=false
SKIP_SHELL=false
SKIP_LAYOUT=false
SKIP_DOTFILES=false
SKIP_NEOVIM=false
WITH_OPS_GIT=false

usage() {
  cat <<'EOF'
usage: bootstrap-macos.sh [options]

  --dry-run              print actions without changing the system
  --skip-clt             skip Xcode Command Line Tools check
  --skip-brew            skip Homebrew install
  --skip-bundle          skip brew bundle (Brewfile)
  --skip-shell           skip bash 5 login shell setup
  --skip-layout          skip ~/Dev directory creation
  --skip-dotfiles        skip install.sh (symlinks only via other steps)
  --skip-neovim          pass --skip-neovim to install.sh
  --with-ops-git         pass --with-ops-git to install.sh
  -h, --help

Typical new Mac:

  git clone git@github.com:robinbryce/dotfiles.git ~/dotfiles
  ~/dotfiles/bin/bootstrap-macos.sh
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --skip-clt) SKIP_CLT=true; shift ;;
    --skip-brew) SKIP_BREW=true; shift ;;
    --skip-bundle) SKIP_BUNDLE=true; shift ;;
    --skip-shell) SKIP_SHELL=true; shift ;;
    --skip-layout) SKIP_LAYOUT=true; shift ;;
    --skip-dotfiles) SKIP_DOTFILES=true; shift ;;
    --skip-neovim) SKIP_NEOVIM=true; shift ;;
    --with-ops-git) WITH_OPS_GIT=true; shift ;;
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

ensure_xcode_clt() {
  if $SKIP_CLT; then
    echo "skip: Xcode Command Line Tools"
    return 0
  fi
  if xcode-select -p >/dev/null 2>&1; then
    echo "Xcode Command Line Tools: already installed"
    return 0
  fi
  echo "Installing Xcode Command Line Tools (approve the dialog)..."
  run xcode-select --install || true
  until xcode-select -p >/dev/null 2>&1; do
    sleep 5
  done
  echo "Xcode Command Line Tools: ready"
}

ensure_homebrew() {
  if $SKIP_BREW; then
    echo "skip: Homebrew install"
    return 0
  fi
  if command -v brew >/dev/null 2>&1; then
    echo "Homebrew: already installed"
  else
    echo "Installing Homebrew..."
    if $DRY_RUN; then
      echo "[dry-run] would install Homebrew from brew.sh"
    else
      NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    fi
  fi

  if $DRY_RUN; then
    return 0
  fi

  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  elif ! command -v brew >/dev/null 2>&1; then
    echo "Homebrew not on PATH after install" >&2
    exit 1
  fi
}

ensure_brew_bundle() {
  if $SKIP_BUNDLE; then
    echo "skip: brew bundle"
    return 0
  fi
  if [[ ! -f "$BREWFILE" ]]; then
    echo "missing Brewfile: $BREWFILE" >&2
    exit 1
  fi
  echo "Installing Brewfile packages..."
  run brew update
  run brew trust dopplerhq/cli 2>/dev/null || true
  run brew trust rjyo/moshi 2>/dev/null || true
  run brew bundle --file="$BREWFILE" --no-upgrade
  if command -v git-lfs >/dev/null 2>&1; then
    run git lfs install --skip-repo
  fi
}

ensure_tmux_pinned() {
  # tmuxinator 3.4.0 does not support tmux 3.7+; pin to 3.6b via a local tap
  local tap="local/pinned"
  local formula="tmux@3.6"
  local formula_src="$DOTFILES_ROOT/config/brew/tmux@3.6.rb"
  local tap_dir
  tap_dir="$(brew --repository)/Library/Taps/local/homebrew-pinned"

  if tmux -V 2>/dev/null | grep -q "^tmux 3\.6"; then
    echo "tmux 3.6b: already installed"
    return 0
  fi

  if $DRY_RUN; then
    echo "[dry-run] would install tmux@3.6 via local/pinned tap"
    return 0
  fi

  if ! brew tap | grep -q "^local/pinned$"; then
    brew tap-new "$tap" >/dev/null 2>&1 || true
  fi

  local dest_dir="$tap_dir/Formula"
  mkdir -p "$dest_dir"
  cp "$formula_src" "$dest_dir/tmux@3.6.rb"

  brew install "$tap/$formula"
  brew pin "$tap/$formula" 2>/dev/null || true

  if brew list --versions tmux 2>/dev/null | grep -v "3\.6" | grep -q "tmux"; then
    brew uninstall --ignore-dependencies tmux 2>/dev/null || true
  fi

  echo "tmux pinned to 3.6b"
}

ensure_dev_layout() {
  if $SKIP_LAYOUT; then
    echo "skip: ~/Dev layout"
    return 0
  fi
  local dir
  for dir in \
    "$HOME/Dev/tooling/neovim" \
    "$HOME/Dev/tooling/ops" \
    "$HOME/Dev/tooling/work-ops" \
    "$HOME/Dev/justgames/code" \
    "$HOME/Dev/personal" \
    "$HOME/bin" \
    "$HOME/.config/dotfiles"; do
    run mkdir -p "$dir"
  done
  echo "~/Dev layout ready"
}

ensure_bash_login_shell() {
  if $SKIP_SHELL; then
    echo "skip: bash login shell"
    return 0
  fi

  local bash_path
  bash_path="$(brew --prefix)/bin/bash"
  if [[ ! -x "$bash_path" ]]; then
    echo "Homebrew bash not found at $bash_path (run without --skip-bundle)" >&2
    exit 1
  fi

  if ! grep -Fxq "$bash_path" /etc/shells 2>/dev/null; then
    echo "Adding $bash_path to /etc/shells (sudo required)"
    if $DRY_RUN; then
      echo "[dry-run] echo $bash_path | sudo tee -a /etc/shells"
    else
      echo "$bash_path" | sudo tee -a /etc/shells >/dev/null
    fi
  fi

  local current_shell
  current_shell="$(dscl . -read "/Users/$USER" UserShell 2>/dev/null | awk '{print $2}')"
  if [[ "$current_shell" == "$bash_path" ]]; then
    echo "Login shell already: $bash_path"
    return 0
  fi

  echo "Setting login shell to $bash_path (sudo required)"
  run sudo chsh -s "$bash_path" "$USER"
}

run_install_dotfiles() {
  if $SKIP_DOTFILES; then
    echo "skip: install.sh"
    return 0
  fi
  local args=(--profile macos)
  $SKIP_NEOVIM && args+=(--skip-neovim)
  $WITH_OPS_GIT && args+=(--with-ops-git)
  run "$DOTFILES_ROOT/install.sh" "${args[@]}"
}

main() {
  echo "dotfiles bootstrap (macOS)"
  echo "  root: $DOTFILES_ROOT"
  $DRY_RUN && echo "  mode: dry-run"

  ensure_xcode_clt
  ensure_homebrew
  ensure_brew_bundle
  ensure_tmux_pinned
  ensure_dev_layout
  ensure_bash_login_shell
  run_install_dotfiles

  cat <<EOF

Bootstrap complete.

Next:
  - open a new terminal (login shell is Homebrew bash 5)
  - tmux TPM (once): git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
  - SSH keys → GitHub; edit ~/.config/dotfiles/local.sh (DOTFILES_ROLE)
  - optional: bootstrap-macos.sh --with-ops-git
  - language runtimes: ~/dotfiles/bin/languages-bootstrap.sh
  - agent CLIs: ~/dotfiles/bin/agents-bootstrap.sh

EOF
}

main "$@"
