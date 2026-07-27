#!/usr/bin/env bash
# Clone or migrate neovim-configs under ~/Dev/tooling/neovim and link NVIM_APPNAME
# dirs (nv, nvf, nvi). Also links ~/.config/nvim -> the same lazy-basic worktree
# as nv, so plain `nvim` (no NVIM_APPNAME) reads that config too.
set -euo pipefail

DOTFILES_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLING_ROOT="${TOOLING_ROOT:-$HOME/Dev/tooling}"
NVIM_ROOT="$TOOLING_ROOT/neovim"
REPO_URL="${NEOVIM_CONFIGS_URL:-git@github.com:robinbryce/neovim-configs.git}"
PROFILE="${DOTFILES_PROFILE:-macos}"

LEGACY_MAIN="$HOME/Desktop/personal/neovim/neovim-configs"

if [[ -f "$HOME/.config/dotfiles/profile" ]]; then
  PROFILE="$(tr -d '[:space:]' < "$HOME/.config/dotfiles/profile")"
fi

mkdir -p "$TOOLING_ROOT" "$HOME/.config"
main_repo="$NVIM_ROOT/neovim-configs"

migrate_legacy_main() {
  if [[ -d "$LEGACY_MAIN/.git" && ! -d "$main_repo/.git" ]]; then
    echo "migrating main repo: $LEGACY_MAIN -> $main_repo"
    mkdir -p "$(dirname "$main_repo")"
    mv "$LEGACY_MAIN" "$main_repo"
    git -C "$main_repo" worktree repair 2>/dev/null || true
  fi
}

clone_or_update() {
  if [[ -d "$main_repo/.git" ]]; then
    git -C "$main_repo" fetch --prune
    git -C "$main_repo" pull --ff-only 2>/dev/null || true
    git -C "$main_repo" worktree repair 2>/dev/null || true
    return
  fi
  mkdir -p "$NVIM_ROOT"
  if ! git clone "$REPO_URL" "$main_repo" 2>/dev/null; then
    local https_url="${REPO_URL/#git@github.com:/https://github.com/}"
    https_url="${https_url%.git}.git"
    if [[ "$https_url" == https://github.com/*.git ]]; then
      echo "SSH clone failed; trying HTTPS: $https_url" >&2
      git clone "$https_url" "$main_repo"
    else
      return 1
    fi
  fi
}

repoint_worktree_gitdir() {
  local wt_path="$1"
  local wt_name="$(basename "$wt_path")"
  local gitfile="$wt_path/.git"
  [[ -f "$gitfile" ]] || return 0
  local expected="gitdir: $main_repo/.git/worktrees/$wt_name"
  if ! grep -q "$main_repo" "$gitfile" 2>/dev/null; then
    printf '%s\n' "$expected" >"$gitfile"
  fi
}

ensure_worktree() {
  local branch="$1" path="$2"
  if git -C "$main_repo" worktree list | grep -q "[[:space:]]$path[[:space:]]"; then
    return 0
  fi
  if [[ -d "$path" ]]; then
    repoint_worktree_gitdir "$path"
    git -C "$main_repo" worktree repair 2>/dev/null || true
    return 0
  fi
  if git -C "$main_repo" show-ref --verify --quiet "refs/heads/$branch" ||
    git -C "$main_repo" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    git -C "$main_repo" worktree add -B "$branch" "$path" "$branch" 2>/dev/null ||
      git -C "$main_repo" worktree add "$path" "$branch"
  else
    echo "skip worktree $branch (branch not found)" >&2
    return 1
  fi
}

link_nvim_app() {
  local appname="$1" target="$2"
  if [[ -d "$target" ]]; then
    ln -sfn "$target" "$HOME/.config/$appname"
    echo "linked ~/.config/$appname -> $target"
  fi
}

migrate_legacy_main
clone_or_update

for legacy_base in "$HOME/Desktop/personal/neovim" "$HOME/Dev/personal/neovim"; do
  for branch in lazy-basic lazy-fullstack lazy-infra; do
    legacy_wt="$legacy_base/$branch"
    wt_path="$NVIM_ROOT/$branch"
    if [[ -d "$legacy_wt" && ! -d "$wt_path" ]]; then
      echo "migrating worktree dir: $legacy_wt -> $wt_path"
      mv "$legacy_wt" "$wt_path"
    fi
  done
done

for pair in lazy-basic:nv lazy-basic:nvim lazy-fullstack:nvf lazy-infra:nvi; do
  branch="${pair%%:*}"
  app="${pair##*:}"
  wt_path="$NVIM_ROOT/$branch"

  if [[ "$PROFILE" == "linux-minimal" && "$branch" != "lazy-basic" ]]; then
    continue
  fi

  ensure_worktree "$branch" "$wt_path" || {
    if [[ -L "$HOME/.config/$app" ]] && [[ ! -d "$(readlink "$HOME/.config/$app" 2>/dev/null)" ]]; then
      rm -f "$HOME/.config/$app"
      echo "removed stale ~/.config/$app symlink"
    fi
    continue
  }
  link_nvim_app "$app" "$wt_path"
done

git -C "$main_repo" worktree repair 2>/dev/null || true
echo "neovim tooling root: $NVIM_ROOT"
git -C "$main_repo" worktree list
