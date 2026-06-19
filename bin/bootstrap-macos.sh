#!/usr/bin/env bash
# macOS prerequisite pointers — does not install packages automatically.
set -euo pipefail

cat <<'EOF'
macOS bootstrap (manual):

  1. Xcode Command Line Tools: xcode-select --install
  2. Homebrew: https://brew.sh
  3. Clone dotfiles and run: ~/dotfiles/install.sh --profile macos
  4. Tools (brew or mise): direnv, neovim, tmux, git, mise

See README.md for full checklist.
EOF
