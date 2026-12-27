# macOS developer baseline — installed by bin/bootstrap-macos.sh via `brew bundle`.
# Re-run bootstrap or `brew bundle` after editing.

brew "bash"
cask "basictex"    # minimal TeX Live; run tlmgr for extra packages (see flip-internal/white-paper)
cask "cmux"
cask "linear"
brew "curl"
brew "direnv"
tap "dopplerhq/cli"
brew "dopplerhq/cli/doppler"
brew "fzf"
brew "gettext"      # envsubst
brew "gh"
brew "git"
tap "withgraphite/tap"
brew "withgraphite/tap/graphite"
brew "git-lfs"
brew "gitleaks"   # secret scan for park commits
brew "gnu-sed"
# herdr — tmux-like, agent-aware multiplexer. Installed alongside tmux, not
# replacing it; config/herdr/config.toml + bin/herdr-nav.sh keep the
# vim-tmux-navigator style Ctrl+h/j/k/l navigation working under it.
brew "herdr"
brew "jq"
brew "mise"
tap "rjyo/moshi"
# moshi-hook — bridges AI coding agent approvals to the Moshi mobile app and
# pairs this machine for Moshi's SSH/Mosh remote access. `bin/install.sh`
# runs `moshi-hook host setup` once installed (skipped if already paired).
brew "rjyo/moshi/moshi-hook"
brew "neovim"
brew "openssh"
brew "opentofu"      # tofu: infra-flip OpenTofu roots (fmt/validate/plan locally)
brew "ripgrep"
brew "rustup"
# tailscale — open-source tailscaled (CLI + daemon). On macOS this is the
# only variant that can act as a Tailscale SSH *server*; both GUI builds
# (App Store and Standalone) are sandboxed and reject `tailscale set --ssh`.
# Do not run the GUI app alongside this formula — see ensure_tailscale in
# bootstrap-macos.sh. `tailscale up` and `sudo tailscale set --ssh` stay manual.
brew "tailscale"
# tmux pinned to 3.6b — installed via local/pinned tap by bootstrap-macos.sh
# (tmuxinator 3.4.0 does not support tmux 3.7+)
brew "tmuxinator"
brew "wget"
brew "yq"
