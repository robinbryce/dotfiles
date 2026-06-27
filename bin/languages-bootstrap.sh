#!/usr/bin/env bash
# Language runtime managers and global defaults. Requires setup-macos.sh (brew + mise).
set -euo pipefail

DOTFILES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MISE_CONFIG_SRC="$DOTFILES_ROOT/config/languages/mise.toml"
MISE_CONFIG_DEST="$HOME/.config/mise/config.toml"
RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"

UPDATE=false
DRY_RUN=false

usage() {
  cat <<'EOF'
usage: languages-bootstrap.sh [options]

Install/update language managers and global defaults:
  - mise (brew): go, node (LTS), bun, pnpm, foundry
  - rustup (brew rustup): Rust stable toolchain

Assumes setup-macos.sh has already installed Homebrew and mise.

  --update    bump global defaults to latest stable and upgrade toolchains
  --dry-run   print actions without changing the system
  -h, --help

Per-repo version switching uses each project's mise.toml / rust-toolchain.toml.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --update) UPDATE=true; shift ;;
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
  command -v brew >/dev/null 2>&1 || {
    echo "Homebrew not found — run ~/dotfiles/setup-macos.sh first" >&2
    exit 1
  }
}

require_prerequisites() {
  ensure_brew_path
  if ! command -v mise >/dev/null 2>&1; then
    echo "mise not found — run ~/dotfiles/setup-macos.sh first" >&2
    exit 1
  fi
}

link_mise_config() {
  if [[ "$MISE_CONFIG_SRC" != "$DOTFILES_ROOT"/* ]]; then
    echo "refusing to link mise config outside dotfiles root" >&2
    exit 1
  fi
  if [[ ! -f "$MISE_CONFIG_SRC" ]]; then
    echo "missing mise config: $MISE_CONFIG_SRC" >&2
    exit 1
  fi
  run mkdir -p "$(dirname "$MISE_CONFIG_DEST")"
  if [[ -e "$MISE_CONFIG_DEST" && ! -L "$MISE_CONFIG_DEST" ]]; then
    echo "refusing to overwrite non-symlink $MISE_CONFIG_DEST" >&2
    exit 1
  fi
  run ln -sfn "$MISE_CONFIG_SRC" "$MISE_CONFIG_DEST"
  if $DRY_RUN; then
    echo "would link $MISE_CONFIG_DEST -> $MISE_CONFIG_SRC"
  else
    echo "linked $MISE_CONFIG_DEST -> $MISE_CONFIG_SRC"
  fi
}

prepend_path_dir() {
  local dir="$1"
  case ":$PATH:" in
  *":$dir:"*) ;;
  *) export PATH="$dir:$PATH" ;;
  esac
}

rustup_brew_bin() {
  local prefix="$1"
  echo "$prefix/bin/rustup"
}

ensure_rustup() {
  ensure_brew_path

  local prefix rustup_bin
  prefix="$(brew --prefix rustup 2>/dev/null)" || prefix=""
  if [[ -z "$prefix" || ! -x "$prefix/bin/rustup" ]]; then
    echo "Installing rustup (Homebrew)..."
    run brew install rustup
    prefix="$(brew --prefix rustup)"
  fi

  rustup_bin="$(rustup_brew_bin "$prefix")"
  if [[ ! -x "$rustup_bin" ]]; then
    echo "rustup binary not found: $rustup_bin" >&2
    exit 1
  fi
  prepend_path_dir "$prefix/bin"

  if ! "$rustup_bin" show active-toolchain >/dev/null 2>&1; then
    echo "Installing Rust stable via rustup..."
    run "$rustup_bin" default stable
  fi

  if $UPDATE; then
    echo "Updating Rust stable..."
    run "$rustup_bin" update stable
    run "$rustup_bin" default stable
  fi

  run mkdir -p "$RUSTUP_HOME" "$CARGO_HOME/bin"
  echo "Rust: $($rustup_bin show active-toolchain 2>/dev/null || echo stable)"
}

resolve_mise_latest() {
  local tool="$1" selector="$2"
  if [[ -n "$selector" ]]; then
    mise latest "${tool}@${selector}"
  else
    mise latest "$tool"
  fi
}

update_mise_globals() {
  if $DRY_RUN; then
    echo "[dry-run] would pin global mise tools to latest stable (go, node@lts, bun, pnpm, foundry)"
    run mise upgrade -y
    return 0
  fi

  local go_ver node_ver bun_ver pnpm_ver foundry_ver
  go_ver="$(resolve_mise_latest go "")"
  node_ver="$(resolve_mise_latest node lts)"
  bun_ver="$(resolve_mise_latest bun "")"
  pnpm_ver="$(resolve_mise_latest pnpm "")"
  foundry_ver="$(resolve_mise_latest foundry "")"

  echo "Updating global mise defaults:"
  echo "  go=$go_ver node=$node_ver bun=$bun_ver pnpm=$pnpm_ver foundry=$foundry_ver"

  run mise use -g "go@${go_ver}"
  run mise use -g "node@${node_ver}"
  run mise use -g "bun@${bun_ver}"
  run mise use -g "pnpm@${pnpm_ver}"
  run mise use -g "foundry@${foundry_ver}"
  run mise upgrade -y
}

clear_legacy_go_env() {
  if [[ -n "${GOROOT:-}" ]] && { [[ ! -d "$GOROOT" ]] || [[ "$GOROOT" == "$HOME/.go" ]]; }; then
    echo "unset stale GOROOT=$GOROOT (mise manages Go)"
    unset GOROOT
  fi
}

ensure_mise_tools() {
  link_mise_config
  clear_legacy_go_env

  if $UPDATE; then
    run brew upgrade mise rustup
  fi

  echo "Installing mise global tools..."
  if ! run env -u GOROOT mise install; then
    echo "mise install failed — retrying after clearing partial go install..." >&2
    run mise uninstall go --all 2>/dev/null || true
    run env -u GOROOT mise install
  fi

  if $UPDATE; then
    update_mise_globals
  fi

  echo "mise globals:"
  run mise ls --global || true
}

main() {
  echo "languages bootstrap"
  echo "  dotfiles: $DOTFILES_ROOT"
  $UPDATE && echo "  mode: update"
  $DRY_RUN && echo "  mode: dry-run"

  require_prerequisites
  ensure_rustup
  ensure_mise_tools

  cat <<EOF

Languages bootstrap complete.

Managers (Homebrew): mise, rustup
Global defaults: ~/.config/mise/config.toml -> config/languages/mise.toml
Per-repo pins: mise.toml, .tool-versions, rust-toolchain.toml

After --update, commit ~/dotfiles if global pins changed.

EOF
}

main "$@"
