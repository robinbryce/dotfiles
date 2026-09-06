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

6. **Tailscale:** bootstrap installs the Homebrew `tailscale` formula and
   starts `tailscaled` as a background service (skip with `--skip-tailscale`).
   On macOS, **only** this open-source daemon can act as a Tailscale SSH
   *server* — both GUI variants (App Store and Standalone from
   tailscale.com) reject `sudo tailscale set --ssh`. Do not run
   `/Applications/Tailscale.app` alongside the formula; if the GUI app is
   present, bootstrap warns you to quit it and remove the old
   `~/.local/bin/tailscale` wrapper (from an earlier bootstrap) so PATH hits
   the formula CLI.

   First-run login is manual if not already connected: `tailscale up`. Then
   enable Tailscale SSH: `sudo tailscale set --ssh`. On this CLI-only path,
   MagicDNS needs `100.100.100.100` set as the DNS server by hand (GUI apps
   do this automatically).

7. **Language runtimes** (after main bootstrap):

   ```bash
   ~/dotfiles/bin/languages-bootstrap.sh
   ```

8. **Agent CLIs** (terminal; defers Cursor IDE). Installs Claude Code,
   Cursor Agent, and the pi coding agent (pi needs node from step 7, and
   links its global `AGENTS.md` to `~/agentfiles/USER-PI.md` when the
   agentfiles clone is present — see `agentfiles/harness/pi.md`):

   ```bash
   ~/dotfiles/bin/agents-bootstrap.sh
   claude-personal    # once: /login
   agent login
   pi-personal        # once: /login (or ANTHROPIC_API_KEY via project direnv)
   ```

9. **tmux TPM** (once):

   ```bash
   git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
   ```

10. **Tmuxinator** — project layouts in `config/tmuxinator/` (symlinked by `install.sh`):

   ```bash
   devmux              # tmuxinator start main
   muxper              # tmuxinator start personal
   tmuxinator start justgames
   ```

### Brewfile packages

Installed via `brew bundle` during bootstrap:

`bash`, `curl`, `direnv`, `fzf`, `gettext` (envsubst), `gh`, `git`, `git-lfs`,
`gnu-sed`, `herdr`, `jq`, `mise`, `neovim`, `openssh`, `ripgrep`, `rustup`,
`tmux`, `tmuxinator`, `wget`, `yq`

`herdr` (a tmux-like, agent-aware multiplexer) is installed alongside tmux, not
replacing it — see [docs/README-herdr.md](docs/README-herdr.md).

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

### Agent CLIs (Claude Code + Cursor Agent)

Terminal-only install via `agents-bootstrap.sh` — **not** in the main Brewfile.
Defers **Cursor.app** unless you pass `--install-ide`.

| Tool | Install | Personality split |
|------|---------|-------------------|
| Claude Code | Homebrew cask `claude-code` | `CLAUDE_CONFIG_DIR` → `~/.claude-{personal,justgames}` |
| Cursor Agent | Official install script (links cursor-cli cask if present) | `agent login`; work `CURSOR_API_KEY` from project direnv |
| Cursor IDE | Optional `--install-ide` | `--user-data-dir` → `~/.cursor-{personal,justgames}` |

Shell wrappers in [profiles/common/agents.sh](profiles/common/agents.sh):

- `claude` / `claude-personal` / `claude-justgames` — default follows `DOTFILES_ROLE`
- `agent` / `agent-personal` / `agent-justgames` — terminal agent
- `cursor` / `cursor-personal` / `cursor-justgames` — IDE only when Cursor.app is installed

**API keys are not set in dotfiles.** Project `.envrc` / `.env.secret` (direnv) and
nvim `nvf` (startup cwd vs `~/Dev/justgames`) continue to own keys per tree.

```bash
~/dotfiles/bin/agents-bootstrap.sh
~/dotfiles/bin/agents-bootstrap.sh --update
~/dotfiles/bin/agents-bootstrap.sh --install-ide   # optional Cursor.app
```

**macOS Gatekeeper (`merkle-tree-napi.darwin-arm64.node` popup):** known Cursor Agent
issue — the native module is not notarized. `agents-bootstrap.sh` strips quarantine
after install; if popups persist:

```bash
xattr -rd com.apple.quarantine ~/.local/share/cursor-agent
xattr -rd com.apple.quarantine /opt/homebrew/Caskroom/cursor-cli 2>/dev/null
agent login
```

Or: System Settings → Privacy & Security → Allow Anyway after the first blocked run.

### SSH identity (cross-machine access)

**Public keys in git are safe.** They do not grant access without the matching
**private key**, which stays on each machine only (`~/.ssh/id_ed25519`, etc.).
Never commit private keys, `id_*` without `.pub`, or PEM files.

| Location | Contents |
|----------|----------|
| `config/ssh/public/*.pub` | Committed public keys (one file per machine/identity) |
| `~/.ssh/id_ed25519` (etc.) | Private key — local only |
| `~/.ssh/authorized_keys` | Managed block merged from `config/ssh/public/` |
| `~/.config/dotfiles/ssh.config` | HostName/User/IdentityFile overrides (gitignored) |

**New machine:**

```bash
~/dotfiles/bin/ssh-identity-bootstrap.sh --ensure-local-key
# Add printed .pub to config/ssh/public/<label>.pub, commit, push
# On every dotfiles host:
git pull && ~/dotfiles/bin/ssh-identity-bootstrap.sh
```

Edit `~/.config/dotfiles/ssh.config` (from `config/ssh/local.config.example`) with
`HostName` / `User` for each host. Connect using **this machine's private key**:
`ssh <Host-alias>`.

Work git keys (`~/.ssh/id_justgames`) stay separate — see `git/gitconfig-justgames`.

### New Linux box

**SSH / minimal (default auto on Linux):**

```bash
git clone git@github.com:robinbryce/dotfiles.git ~/dotfiles
~/dotfiles/install.sh --with-tailscale
```

Auto selects profile `linux-minimal`. Set `DOTFILES_ROLE=ssh-host` in `local.sh`.

**Full laptop:**

```bash
git clone git@github.com:robinbryce/dotfiles.git ~/dotfiles
~/dotfiles/install.sh --profile linux --with-tailscale
```

Set `DOTFILES_ROLE=linux-laptop` in `local.sh`. Install neovim/tmux/direnv via your distro.

`--with-tailscale` is opt-in (unlike everything else `install.sh` does, this
needs sudo — the official installer adds a repo, installs the package, and
enables the systemd service). First-run login is manual: `tailscale up`.

## The model (six-month reminder)

1. **Two repos:** `dotfiles` (this repo) + [neovim-configs](https://github.com/robinbryce/neovim-configs)
2. **Profile** (capability tier): `macos` | `linux` | `linux-minimal` — stored in `~/.config/dotfiles/profile`
3. **Machine role** (why this host exists): `DOTFILES_ROLE` in `~/.config/dotfiles/local.sh` (never committed). Wired by `profiles/common/agents.sh`: `personal-dev` → default `claude`/`cursor` use personal config dirs; `work-dev` → justgames dirs + git include via `machine-role.sh`. **nvf** API keys still use startup cwd vs `~/Dev/justgames` only.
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
├── bin/              # bootstrap-macos, languages, agents, ssh-identity
├── config/ssh/       # public/*.pub, config, local.config.example
├── config/tmuxinator/  # tmuxinator project layouts (*.yml)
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
