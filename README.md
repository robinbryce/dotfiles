# Dotfiles

Shell, tmux, direnv, and git config for macOS and Linux. See [CONTEXT.md](CONTEXT.md)
for terminology and [docs/adr/0001-dotfiles-configuration-model.md](docs/adr/0001-dotfiles-configuration-model.md)
for design decisions.

Neovim configs live in a sibling repo; this repo links `NVIM_APPNAME` profiles.

## Get going from zero

### New Mac (personal or work)

1. **Clone dotfiles** (HTTPS if SSH keys are not set up yet):

   ```bash
   git clone git@github.com:robinbryce/dotfiles.git ~/dotfiles
   ```

2. **One-shot bootstrap** (Xcode CLT, Homebrew, Brewfile tools, bash 5 login shell,
   `~/Dev` layout, dotfile symlinks, neovim-configs):

   ```bash
   ~/dotfiles/setup-macos.sh
   ```

   Equivalent: `~/dotfiles/bin/bootstrap-macos.sh`

   Preview only: `~/dotfiles/setup-macos.sh --dry-run`

3. **SSH keys** → GitHub

4. **Local overrides:** edit `~/.config/dotfiles/local.sh` (created on first install)
   - Set `DOTFILES_ROLE=personal-dev` or `work-dev`
   - Default git email is already `robinbryce@gmail.com` on all Macs

5. **Optional ops git:** `~/dotfiles/setup-macos.sh --with-ops-git`  
   Enables `robin0f7` identity under `~/Dev/tooling/ops/`

6. **Language runtimes** (after main bootstrap):

   ```bash
   ~/dotfiles/bin/languages-bootstrap.sh
   ```

7. **tmux TPM** (once):

   ```bash
   git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
   ```

### Brewfile packages

Installed via `brew bundle` during bootstrap:

`bash`, `curl`, `direnv`, `fzf`, `gettext` (envsubst), `gh`, `git`, `git-lfs`,
`gnu-sed`, `jq`, `mise`, `neovim`, `openssh`, `ripgrep`, `rustup`, `tmux`, `wget`, `yq`

Cask: `cmux` (Ghostty-based terminal)

Edit [Brewfile](Brewfile) and re-run bootstrap or `brew bundle`.

### Language runtimes

Install **managers via Homebrew**, not language runtimes themselves — you switch
versions per repo, and managers track community conventions:

| Stack | Manager | Homebrew | Per-repo pin |
|-------|---------|----------|--------------|
| Go, Node, Bun, pnpm, Foundry | [mise](https://mise.jdx.dev) | `mise` | `mise.toml` |
| Rust | [rustup](https://rustup.rs) | `rustup` | `rust-toolchain.toml` |

`languages-bootstrap.sh` links global defaults from
[config/languages/mise.toml](config/languages/mise.toml), installs Rust stable,
and installs mise tools. Re-run with `--update` to bump globals to the latest
stable versions (`mise latest`, Node LTS, `rustup update stable`).

```bash
~/dotfiles/bin/languages-bootstrap.sh          # first install
~/dotfiles/bin/languages-bootstrap.sh --update # refresh globals + toolchains
```

After `--update`, commit dotfiles if `config/languages/mise.toml` pins changed.

If Go install fails with `cannot find GOROOT directory: ~/.go`, a stale
`GOROOT` is set in your shell — run `unset GOROOT` and re-run this script.

Do **not** `brew install go`, `node`, `rust`, or `foundry` for development —
use mise / rustup so repo pins win. Legacy nvm, foundryup, and pyenv hooks are
not loaded — go, node, bun, pnpm, and foundry come from mise only.

### New Linux box

**SSH / minimal (default auto on Linux):**

```bash
git clone git@github.com:robinbryce/dotfiles.git ~/dotfiles
~/dotfiles/install.sh
```

Auto selects profile `linux-minimal`. Set `DOTFILES_ROLE=ssh-host` in `local.sh`.

**Full laptop:**

```bash
git clone git@github.com:robinbryce/dotfiles.git ~/dotfiles
~/dotfiles/install.sh --profile linux
```

Set `DOTFILES_ROLE=linux-laptop` in `local.sh`. Install neovim/tmux/direnv via your distro.

## The model (six-month reminder)

1. **Two repos:** `dotfiles` (this repo) + [neovim-configs](https://github.com/robinbryce/neovim-configs)
2. **Profile** (capability tier): `macos` | `linux` | `linux-minimal` — stored in `~/.config/dotfiles/profile`
3. **Machine role** (why this host exists): `DOTFILES_ROLE` in `~/.config/dotfiles/local.sh` (never committed). Wired by `profiles/common/machine-role.sh`: `personal-dev` → default `cursor` uses `~/.cursor-personal`; `work-dev` → `~/.cursor-justgames` + justgames git include. **nvf** API keys still use startup cwd vs `~/Dev/justgames` only.
4. **Tooling root:** `~/Dev/tooling/` — neovim worktrees, ops repos, future shared tools
5. **Neovim profiles:** `NVIM_APPNAME=nv|nvf|nvi` → `~/.config/{nv,nvf,nvi}`
6. **Secrets:** project `.env.secret` via direnv — not in dotfiles
7. **Shell entry:** single `~/.bashrc` sources `~/dotfiles/profiles/{common,profile}/`
8. **Next:** [chezmoi](https://chezmoi.io/) when ready; template only ops/work-ops git stubs

### Git identity matrix

| Context | Email | Directory / config |
|---------|-------|-------------------|
| **Default** (all profiles, roles, hosts) | robinbryce@gmail.com | `home/.gitconfig` |
| Personal ops | robin0f7 (set in ops example) | `~/Dev/tooling/ops/` |
| Work ops | TBD | `~/Dev/tooling/work-ops/` |
| Just Games | robin@justgames.io | `~/Dev/justgames/` |
| Neovim configs | default | `~/Dev/tooling/neovim/` |

### Directory layout

```
~/Dev/
├── tooling/
│   ├── neovim/       # neovim-configs worktrees (nv, nvf, nvi)
│   ├── ops/          # personal ops repos
│   └── work-ops/     # future work-ops account
├── justgames/code/   # employer checkouts (work-dev)
└── personal/         # personal projects

~/dotfiles/
├── setup-macos.sh    # thin wrapper → bin/bootstrap-macos.sh
├── install.sh        # symlinks only (Linux or re-run after pull)
├── Brewfile
├── home/             # symlinked into $HOME by install.sh
├── profiles/         # common + macos | linux | linux-minimal
├── git/              # optional includeIf fragments
└── config/dotfiles/local.sh.example
```

## Maintenance

```bash
cd ~/dotfiles && git pull && ./install.sh --profile macos
cd ~/Dev/tooling/neovim/neovim-configs && git pull
```

After changing Brewfile: `brew bundle` or re-run `setup-macos.sh --skip-clt --skip-brew --skip-shell`.

Commit changes normally in each repo. Legacy `checkpoint-dotfiles.sh` is retired.

## Chezmoi (later)

When migrating: `chezmoi init` from this layout. Template only ops/work-ops stubs — default
email stays plain text. See [machine differences](https://chezmoi.io/user-guide/manage-machine-to-machine-differences/).

## References

- [direnv hook](https://direnv.net/docs/hook.html)
- [NVIM_APPNAME](https://neovim.io/doc/user/starting.html#%24NVIM_APPNAME)
- [GNU Stow](https://github.com/jellydn/dotfiles/blob/master/docs/STOW.md) — optional future
