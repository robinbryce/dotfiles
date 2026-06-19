# Machine role hooks — runs after ~/.config/dotfiles/local.sh sets DOTFILES_ROLE.
# Does not affect nvf Cursor API keys (those use startup cwd vs ~/Dev/justgames).

_enable_git_include() {
  local gitdir="$1" config_path="$2"
  [[ -f "$config_path" ]] || return 0
  if git config --global --get-all "includeIf.gitdir:${gitdir}.path" 2>/dev/null | grep -qF "$config_path"; then
    return 0
  fi
  git config --global "includeIf.gitdir:${gitdir}.path" "$config_path"
}

case "${DOTFILES_ROLE:-}" in
personal-dev)
  if command -v cursor >/dev/null 2>&1; then
    alias cursor='cursor --user-data-dir "$HOME/.cursor-personal"'
  fi
  ;;
work-dev)
  if command -v cursor >/dev/null 2>&1; then
    alias cursor='cursor --user-data-dir "$HOME/.cursor-justgames"'
  fi
  if [[ -d "$HOME/Dev/justgames" ]]; then
    _enable_git_include "$HOME/Dev/justgames/" "$HOME/dotfiles/git/gitconfig-justgames"
  fi
  if [[ -d "$HOME/Dev/tooling/work-ops" && -f "$HOME/.gitconfig-work-ops" ]]; then
    _enable_git_include "$HOME/Dev/tooling/work-ops/" "$HOME/.gitconfig-work-ops"
  fi
  ;;
linux-laptop | ssh-host) ;;
*) ;;
esac

unset -f _enable_git_include 2>/dev/null || true
