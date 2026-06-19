# Dotfiles

Personal shell, editor-link, tmux, direnv, and git-config management across
macOS and Linux hosts. Two git repos: `dotfiles` and `neovim-configs`.

## Language

**Profile**:
Install-time capability tier controlling which config layers `install.sh`
links. One of `macos`, `linux`, or `linux-minimal`.
_Avoid_: OS, environment, machine type

**Machine role**:
Why a host exists — metadata set in `local.sh`, not chosen as an install
profile. One of `personal-dev`, `work-dev`, `linux-laptop`, `ssh-host`.
_Avoid_: profile, machine type, environment

**Git identity**:
A distinct `user.email` / SSH key combination applied via `includeIf` git
config fragments. Separate from profile and machine role.
_Avoid_: account, git profile

**Neovim profile**:
A LazyVim config tree selected by `NVIM_APPNAME` (`nv`, `nvf`, `nvi`). Lives
in the `neovim-configs` repo, not in dotfiles.
_Avoid_: nvim profile, editor mode

**Local override**:
Machine-specific settings in `~/.config/dotfiles/local.sh` (never
committed). Holds `DOTFILES_ROLE`, Cursor data dirs, optional git includes.
_Avoid_: local config, host config

**Tooling root**:
Neutral checkout directory for shared tool configs and ops repos
(`~/Dev/tooling/`). Layout: `neovim/` (editor configs), `ops/` (personal ops
git, robin0f7), `work-ops/` (future). Distinct from employer trees (e.g.
`~/Dev/justgames/`).
_Avoid_: personal dir, `~/Dev/ops` as separate root

**Default git identity**:
`robinbryce@gmail.com` — universal git user for all profiles, roles, and
hosts unless `includeIf` overrides for a specific directory tree.
_Avoid_: personal email, work email (as profile defaults)

**Overlay** (future):
Per-tool config layer applied on top of a base (e.g. work vs personal).
Not implemented in Option C; hooks reserved in docs.
_Avoid_: profile, machine role

## Flagged ambiguities

_None yet._

## Example dialogue

**Dev:** I'm setting up the work MacBook.

**Expert:** Run `install.sh --profile macos`, then set `DOTFILES_ROLE=work-dev`
in `local.sh`. Same profile as your personal Mac — different role.

**Dev:** And git email on work?

**Expert:** Same as everywhere — `robinbryce@gmail.com` from default
`.gitconfig`. No work-Mac-specific email. Ops repos under
`~/Dev/tooling/ops/` use `robin0f7` when you opt in; work-ops under
`~/Dev/tooling/work-ops/` when that account exists.

**Dev:** What about a GKE bastion?

**Expert:** `install.sh` with no flags — auto picks `linux-minimal`. Set
`DOTFILES_ROLE=ssh-host` in `local.sh`. You get bash and `nv`, not `nvf`.

**Dev:** And my future Linux laptop?

**Expert:** `install.sh --profile linux` and `DOTFILES_ROLE=linux-laptop`.
Auto will not pick full linux for you.
