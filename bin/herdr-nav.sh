#!/usr/bin/env bash
# Seamless Ctrl+h/j/k/l navigation across herdr panes and Vim/Neovim splits.
# The herdr side; the editor side lives in the neovim-configs repo.
#
# Bound to bare ctrl+h/j/k/l in config/herdr/config.toml. On each press:
#   - if the focused pane runs Vim/Neovim in the foreground, forward the chord
#     into that pane so Vim moves between its own splits (and, once Vim hits a
#     split edge, it calls `herdr pane focus` itself to cross out);
#   - otherwise move herdr's pane focus directly.
#
# Same two-sided design as vim-tmux-navigator, which the tmux config uses via
# the christoomey/vim-tmux-navigator plugin. Reimplemented here rather than
# taking a dependency on paulbkim-dev/vim-herdr-navigation, so the whole
# integration stays versioned in dotfiles.
#
# NB: herdr custom *shell* keybindings are given HERDR_ACTIVE_PANE_ID but NOT
# HERDR_PANE_ID, and `herdr pane --current` resolves only from the latter. So
# `--current` silently misfires here and the pane must be passed with --pane.
# Verified against herdr 0.7.5 (src/app/input/navigate.rs::custom_command_env).

set -euo pipefail

dir="${1:?usage: herdr-nav.sh <left|down|up|right>}"
herdr="${HERDR_BIN_PATH:-herdr}"
pane="${HERDR_ACTIVE_PANE_ID:-}"

case "$dir" in
  left) key="ctrl+h" ;;
  down) key="ctrl+j" ;;
  up) key="ctrl+k" ;;
  right) key="ctrl+l" ;;
  *)
    echo "herdr-nav: unknown direction: $dir" >&2
    exit 2
    ;;
esac

# Move herdr's own focus. Falls back to --current so the script still does
# something sane if invoked from inside a pane rather than from a keybind.
focus_herdr() {
  if [[ -n "$pane" ]]; then
    exec "$herdr" pane focus --direction "$dir" --pane "$pane"
  fi
  exec "$herdr" pane focus --direction "$dir" --current
}

# Foreground process names meaning "Vim owns this pane" (vim-tmux-navigator's
# matcher: vi, vim, nvim, view, gvim, *diff, ...).
vim_re='^g?(view|l?n?vim?x?)(diff)?$'

# Opt-in passthrough for other TUIs that own Ctrl+h/j/k/l themselves, e.g.
#   export HERDR_NAV_PASSTHROUGH_RE='^(lazygit|k9s)$'
# Unlike Vim these never cross back out at an edge -- use prefix+h/j/k/l to
# leave such a pane.
passthrough_re="${HERDR_NAV_PASSTHROUGH_RE:-}"

# No pane id, or no jq to parse process-info: degrade to plain pane movement
# rather than swallowing the key.
[[ -n "$pane" ]] || focus_herdr
command -v jq >/dev/null 2>&1 || focus_herdr

if "$herdr" pane process-info --pane "$pane" 2>/dev/null |
  jq -e --arg vim "$vim_re" --arg pass "$passthrough_re" \
    '.result.process_info.foreground_processes[]?.name
     | ascii_downcase
     | select(test($vim) or ($pass != "" and (try test($pass) catch false)))' >/dev/null 2>&1; then
  exec "$herdr" pane send-keys "$pane" "$key"
fi

focus_herdr
