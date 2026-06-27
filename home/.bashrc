# Thin entry — sources profiles/common then profile tier.
# install.sh writes ~/.config/dotfiles/profile (macos | linux | linux-minimal).

DOTFILES_ROOT="${DOTFILES_ROOT:-$HOME/dotfiles}"

if [ -f "$HOME/.config/dotfiles/profile" ]; then
  DOTFILES_PROFILE="$(tr -d '[:space:]' < "$HOME/.config/dotfiles/profile")"
else
  DOTFILES_PROFILE="${DOTFILES_PROFILE:-macos}"
fi

. "$DOTFILES_ROOT/profiles/common/bashrc"
. "$DOTFILES_ROOT/profiles/${DOTFILES_PROFILE}/bashrc" 2>/dev/null || true

if [ -f "$HOME/.config/dotfiles/local.sh" ]; then
  . "$HOME/.config/dotfiles/local.sh"
fi
. "$DOTFILES_ROOT/profiles/common/machine-role.sh"
. "$DOTFILES_ROOT/profiles/common/agents.sh"
