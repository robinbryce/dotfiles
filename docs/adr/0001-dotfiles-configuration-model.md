# ADR-0001: Dotfiles configuration model

## Status

Accepted

## Context

Dotfiles must work across personal Mac, work Mac, Linux laptops, and SSH hosts
without duplicating config or hardcoding machine-specific paths. A later
[chezmoi](https://chezmoi.io/) migration should require minimal templating.

## Decision

### Three orthogonal axes

1. **Profile** — install-time capability tier: `macos`, `linux`, or
   `linux-minimal`. Chosen by `install.sh` and stored in
   `~/.config/dotfiles/profile`.
2. **Machine role** — purpose of host: `personal-dev`, `work-dev`,
   `linux-laptop`, `ssh-host`. Set in gitignored `~/.config/dotfiles/local.sh`
   as `DOTFILES_ROLE`.
3. **Git identity** — `user.email` / SSH overrides via `includeIf` for
   specific directory trees only.

Personal and work Macs share profile `macos`; they differ by machine role, not
install profile.

### Linux auto-detect

`install.sh --profile auto` maps `Darwin` → `macos`, `Linux` → `linux-minimal`.
Full Linux laptops must pass `--profile linux` explicitly.

### Tooling root

Shared tool checkouts live under `~/Dev/tooling/`:

- `neovim/` — neovim-configs worktrees (`nv`, `nvf`, `nvi`)
- `ops/` — personal ops repos (`robin0f7`)
- `work-ops/` — future work-ops account

Employer project trees (e.g. `~/Dev/justgames/`) stay outside tooling.

### Default git identity

`robinbryce@gmail.com` is the universal default in `home/.gitconfig` for all
profiles and roles. Ops and employer overrides use narrow `gitdir:` includes —
never `gitdir:~/Dev/tooling/` (would match neovim).

### Shell entry

Single `~/.bashrc` sources `profiles/common` then `profiles/${PROFILE}`. No
separate `~/.bash_aliases` symlinks.

### Symlink installer (not Stow/chezmoi yet)

`install.sh` links `home/` files into `$HOME`. Layout is Stow- and
chezmoi-ready for a later migration.

## Consequences

- SSH boxes get a safe default without full macOS toolchains.
- Work Mac setup is the same `install.sh --profile macos` as personal; only
  `local.sh` differs.
- Neovim and ops share a neutral tooling path on all machines.
- Chezmoi templates needed only for ops/work-ops stubs when accounts exist.

## Alternatives considered

- **Separate `~/Dev/ops/`** — rejected; ops belongs under tooling root.
- **`auto` → `linux` on Linux** — rejected; SSH is the common case.
- **Per-machine default git email** — rejected; `robinbryce@gmail.com` is
  neutral for all hosts.
