#!/usr/bin/env bash
# Deploy dotfiles SSH public keys to authorized_keys; wire client config. Never touches private keys.
set -euo pipefail

DOTFILES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SSH_PUBLIC_DIR="$DOTFILES_ROOT/config/ssh/public"
SSH_CONFIG_SRC="$DOTFILES_ROOT/config/ssh/config"
SSH_LOCAL_EXAMPLE="$DOTFILES_ROOT/config/ssh/local.config.example"
SSH_LOCAL_DEST="$HOME/.config/dotfiles/ssh.config"
SSH_DIR="$HOME/.ssh"
AUTH_KEYS="$SSH_DIR/authorized_keys"
CONFIG_D="$SSH_DIR/config.d"
CONFIG_MAIN="$SSH_DIR/config"
MANAGED_BEGIN="# --- begin dotfiles config/ssh/public ---"
MANAGED_END="# --- end dotfiles config/ssh/public ---"

DRY_RUN=false
ENSURE_LOCAL_KEY=false
AUTHORIZED_KEYS_ONLY=false
SKIP_CLIENT_CONFIG=false

usage() {
  cat <<'EOF'
usage: ssh-identity-bootstrap.sh [options]

Deploy public keys from config/ssh/public/*.pub into ~/.ssh/authorized_keys
and link SSH client config fragments. Private keys stay on each machine only.

  --ensure-local-key     create ~/.ssh/id_ed25519 if missing; show pubkey to commit
  --authorized-keys-only skip ~/.ssh/config.d setup
  --skip-client-config   alias for --authorized-keys-only
  --dry-run              print actions only
  -h, --help

Workflow for a new machine:
  1. ssh-identity-bootstrap.sh --ensure-local-key
  2. Copy the shown .pub into config/ssh/public/<label>.pub and git push
  3. On every dotfiles host: git pull && ssh-identity-bootstrap.sh

Security: only public keys belong in the repo. Never commit private keys.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ensure-local-key) ENSURE_LOCAL_KEY=true; shift ;;
    --authorized-keys-only | --skip-client-config)
      AUTHORIZED_KEYS_ONLY=true
      shift
      ;;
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

assert_no_private_keys_in_repo() {
  local pub
  for pub in "$SSH_PUBLIC_DIR"/*; do
    [[ -f "$pub" ]] || continue
    if grep -q 'PRIVATE KEY' "$pub" 2>/dev/null; then
      echo "refusing to install: $pub looks like a private key" >&2
      exit 1
    fi
  done
}

ensure_ssh_dir() {
  run mkdir -p "$SSH_DIR" "$CONFIG_D" "$HOME/.config/dotfiles"
  if ! $DRY_RUN; then
    chmod 700 "$SSH_DIR"
  fi
}

ensure_local_key() {
  local key="$HOME/.ssh/id_ed25519"
  local pub="${key}.pub"
  if [[ -f "$key" ]]; then
    echo "local private key already exists: $key"
  else
    echo "Generating local Ed25519 key (empty passphrase — consider ssh-add / passphrase manually)..."
    run ssh-keygen -t ed25519 -f "$key" -N "" -C "$(whoami)@$(hostname -s)-dotfiles"
  fi
  if [[ -f "$pub" ]]; then
    echo
    echo "Add this public key to dotfiles (then commit and push):"
    echo "  config/ssh/public/$(hostname -s).pub"
    echo
    cat "$pub"
    echo
  fi
}

collect_managed_authorized_keys() {
  local pub line
  if [[ ! -d "$SSH_PUBLIC_DIR" ]]; then
    echo "missing directory: $SSH_PUBLIC_DIR" >&2
    return 1
  fi
  shopt -s nullglob
  local pubs=("$SSH_PUBLIC_DIR"/*.pub)
  shopt -u nullglob
  if ((${#pubs[@]} == 0)); then
    echo "no public keys in $SSH_PUBLIC_DIR" >&2
    return 1
  fi
  printf '%s\n' "$MANAGED_BEGIN"
  for pub in "${pubs[@]}"; do
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%%#*}"
      line="${line#"${line%%[![:space:]]*}"}"
      line="${line%"${line##*[![:space:]]}"}"
      [[ -n "$line" ]] || continue
      printf '%s\n' "$line"
    done <"$pub"
  done
  printf '%s\n' "$MANAGED_END"
}

install_authorized_keys() {
  assert_no_private_keys_in_repo
  shopt -s nullglob
  local pubs=("$SSH_PUBLIC_DIR"/*.pub)
  shopt -u nullglob
  if ((${#pubs[@]} == 0)); then
    echo "no public keys in $SSH_PUBLIC_DIR — skipping authorized_keys update"
    echo "  add *.pub files, commit, push, then re-run this script"
    return 0
  fi
  local managed tmp existing
  managed="$(collect_managed_authorized_keys)"
  tmp="$(mktemp)"
  if [[ -f "$AUTH_KEYS" ]]; then
    awk -v begin="$MANAGED_BEGIN" -v end="$MANAGED_END" '
      $0 == begin { skip=1; next }
      $0 == end { skip=0; next }
      skip { next }
      { print }
    ' "$AUTH_KEYS" >"$tmp"
  else
    : >"$tmp"
  fi
  {
    cat "$tmp"
    [[ -s "$tmp" ]] && printf '\n'
    printf '%s\n' "$managed"
  } >"${tmp}.new"
  if $DRY_RUN; then
    echo "[dry-run] would update $AUTH_KEYS with dotfiles public keys"
    rm -f "$tmp" "${tmp}.new"
    return 0
  fi
  install -m 600 -o "$(id -u)" -g "$(id -g)" "${tmp}.new" "$AUTH_KEYS"
  rm -f "$tmp" "${tmp}.new"
  echo "updated $AUTH_KEYS (dotfiles-managed block)"
}

ensure_include_in_main_config() {
  local include_hosts='Include config.d/dotfiles-hosts'
  local include_local='Include config.d/dotfiles-local'
  if [[ -f "$CONFIG_MAIN" ]] && grep -Fq "$include_hosts" "$CONFIG_MAIN" 2>/dev/null \
    && grep -Fq "$include_local" "$CONFIG_MAIN" 2>/dev/null; then
    return 0
  fi
  if [[ -f "$CONFIG_MAIN" ]]; then
    local backup="${CONFIG_MAIN}.pre-dotfiles-$(date +%Y%m%d)"
    if [[ ! -e "$backup" ]]; then
      run cp "$CONFIG_MAIN" "$backup"
      echo "backed up $CONFIG_MAIN -> $backup"
    fi
  fi
  if $DRY_RUN; then
    echo "[dry-run] would prepend dotfiles Include lines to $CONFIG_MAIN"
    return 0
  fi
  run mkdir -p "$CONFIG_D"
  local tmp rest
  tmp="$(mktemp)"
  if [[ -f "$CONFIG_MAIN" ]]; then
    awk '
      /^# dotfiles$/ { skip=1; next }
      skip && /^Include config\.d\/dotfiles-/ { next }
      skip && /^$/ { skip=0; next }
      { print }
    ' "$CONFIG_MAIN" >"$tmp"
    rest="$tmp"
  else
    : >"$tmp"
    rest="$tmp"
  fi
  {
    printf '# dotfiles\n%s\n%s\n\n' "$include_hosts" "$include_local"
    [[ -s "$rest" ]] && cat "$rest"
  } >"${CONFIG_MAIN}.new"
  run chmod 600 "${CONFIG_MAIN}.new"
  mv "${CONFIG_MAIN}.new" "$CONFIG_MAIN"
  rm -f "$tmp"
  echo "prepended dotfiles Include lines to $CONFIG_MAIN"
}

link_client_config() {
  if [[ ! -f "$SSH_CONFIG_SRC" ]]; then
    echo "skip client config (missing $SSH_CONFIG_SRC)" >&2
    return 0
  fi
  run ln -sfn "$SSH_CONFIG_SRC" "$CONFIG_D/dotfiles-hosts"
  echo "linked $CONFIG_D/dotfiles-hosts -> $SSH_CONFIG_SRC"

  if [[ ! -f "$SSH_LOCAL_DEST" && -f "$SSH_LOCAL_EXAMPLE" ]]; then
    run cp "$SSH_LOCAL_EXAMPLE" "$SSH_LOCAL_DEST"
    echo "created $SSH_LOCAL_DEST from example — edit HostName/User/IdentityFile"
  fi
  if [[ -f "$SSH_LOCAL_DEST" ]]; then
    run ln -sfn "$SSH_LOCAL_DEST" "$CONFIG_D/dotfiles-local"
    echo "linked $CONFIG_D/dotfiles-local -> $SSH_LOCAL_DEST"
  fi
}

main() {
  echo "ssh identity bootstrap"
  echo "  dotfiles: $DOTFILES_ROOT"
  $DRY_RUN && echo "  mode: dry-run"

  ensure_ssh_dir
  $ENSURE_LOCAL_KEY && ensure_local_key
  install_authorized_keys

  if ! $AUTHORIZED_KEYS_ONLY; then
    ensure_include_in_main_config
    link_client_config
  fi

  cat <<EOF

SSH identity bootstrap complete.

From this machine, use your local private key (~/.ssh/id_ed25519 or path in
~/.config/dotfiles/ssh.config) to reach hosts defined in config/ssh/config.

Test: ssh <Host-alias-from-config>

EOF
}

main "$@"
