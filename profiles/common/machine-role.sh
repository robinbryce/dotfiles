# Machine role hooks — runs after ~/.config/dotfiles/local.sh sets DOTFILES_ROLE.
# Agent/cursor/claude wrappers live in profiles/common/agents.sh.

_enable_git_include() {
  local gitdir="$1" config_path="$2"
  [[ -f "$config_path" ]] || return 0
  if git config --global --get-all "includeIf.gitdir:${gitdir}.path" 2>/dev/null | grep -qF "$config_path"; then
    return 0
  fi
  git config --global "includeIf.gitdir:${gitdir}.path" "$config_path"
}

case "${DOTFILES_ROLE:-}" in
work-dev)
  if [[ -d "$HOME/Dev/justgames" ]]; then
    _enable_git_include "$HOME/Dev/justgames/" "$HOME/dotfiles/git/gitconfig-justgames"
  fi
  if [[ -d "$HOME/Dev/tooling/work-ops" && -f "$HOME/.gitconfig-work-ops" ]]; then
    _enable_git_include "$HOME/Dev/tooling/work-ops/" "$HOME/.gitconfig-work-ops"
  fi
  ;;
personal-dev | linux-laptop | ssh-host) ;;
*) ;;
esac

unset -f _enable_git_include 2>/dev/null || true
