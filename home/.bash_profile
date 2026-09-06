# macOS login shell entry — install.sh links this only on Darwin.

DOTFILES_ROOT="${DOTFILES_ROOT:-$HOME/dotfiles}"
. "$DOTFILES_ROOT/profiles/macos/bash_profile"

# cre
export CRE_INSTALL="$HOME/.cre"
export PATH="$CRE_INSTALL/bin:$PATH"
