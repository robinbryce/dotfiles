# herdr

[herdr](https://herdr.dev) is a tmux-like, agent-aware terminal multiplexer —
one Rust binary that persists panes and shows each pane's agent state
(idle / working / blocked / done) in a sidebar.

**herdr is installed alongside tmux, not replacing it.** tmux (see
[`home/.tmux.conf`](../home/.tmux.conf)) is still the daily driver inside cmux.
herdr is available to grow into. Nothing here changes the tmux setup.

Verified against **herdr 0.7.5**. Where a claim was checked at runtime it says so;
0.x moves fast, so re-check anything surprising with `herdr --default-config`.

---

## Integration with the dotfiles

Everything is versioned in this repo and linked by
[`install.sh`](../install.sh) (`link_herdr_config`), following the same
symlink-from-repo pattern as tmux, cmux and ghostty:

| Repo file | Linked to | Purpose |
|-----------|-----------|---------|
| [`config/herdr/config.toml`](../config/herdr/config.toml) | `~/.config/herdr/config.toml` | keybindings + vim-nav commands |
| [`bin/herdr-nav.sh`](../bin/herdr-nav.sh) | `~/.local/bin/herdr-nav` | herdr side of vim/herdr navigation |
| `brew "herdr"` in [`Brewfile`](../Brewfile) | — | installs the binary |

`install.sh` runs `herdr config check` after linking, so a broken config fails
the install rather than surfacing later. Apply edits to a running server with
`herdr server reload-config` (bound to `prefix+shift+r`) — no restart needed.

The neovim half of the navigation integration lives in a **separate repo**
(`robinbryce/neovim-configs`, checked out at `~/Dev/tooling/neovim/`), not here.
See [Neovim integration](#neovim-integration) below.

---

## Concept model

herdr has one more level than tmux. Its own docs say what each level is for, and
the whole integration is built on this mapping:

| tmux | herdr | scoped to |
|------|-------|-----------|
| session | **workspace** | one repo / task / investigation |
| window | **tab** | one activity (edit, logs, server, review) |
| pane | **pane** | one process |
| *(nothing above session)* | **session** | separate server, socket, persisted state |

Layered onto the existing setup:

```
cmux            context boundary — work / justgames / forestrie / personal
 └─ herdr session      one per agentfiles scope (herdr --session forestrie)
     └─ workspace      a task or a standing repo
         └─ tab        an activity, or (for multi-repo tasks) a repo
             └─ pane   a process
```

**cmux stays the outermost boundary.** It already carries per-workspace colour,
the agent-launch buttons (`cmd+shift+c` Claude, `cmd+t` Codex, `cmd+shift+a`
Cursor, `cmd+shift+i` pi) and browser panes, and it matches the agentfiles
scopes whose entire purpose is never crossing streams. A herdr **session** sits
one level in, one per scope — this is the level that gives a separate socket,
which matters because herdr's agent-control API is per-session, so scope
isolation becomes literal.

> **Don't run herdr inside tmux.** Both use `ctrl+b`; tmux swallows the prefix.
> Give herdr its own cmux surface. cmux's own pane-focus keys are
> `ctrl+opt+hjkl`, which stay clear of herdr's `ctrl+hjkl`, so the layers nest.

---

## Customized keybindings

Full source with rationale: [`config/herdr/config.toml`](../config/herdr/config.toml).

The rule was: **add a tmux binding only where the concept is the same in both.**
This is not a tmux emulation layer — where herdr's model genuinely differs, its
native binding is left alone to be learned as-is. Native keys are kept as the
first entry in each list, so nothing native is lost.

### Already identical — no config needed

`prefix ctrl+b` · `prefix+c` new tab · `prefix+n`/`p` next/prev tab ·
`prefix+1..9` select tab · `prefix+x` close pane · `prefix+z` zoom ·
`prefix+[` copy mode (**already vi-style**: `v` selects, `y` copies — same as
tmux.conf) · `prefix+?` help · `prefix+shift+r` reload config (= tmux `prefix+R`).

### Added tmux aliases

| Key | Action | tmux origin |
|-----|--------|-------------|
| `prefix+d` | detach | tmux `prefix+d` |
| `prefix+%` | split right (native `prefix+v`) | tmux `%` |
| `prefix+&` | close tab (native `prefix+shift+x`) | tmux `&` kill-window |
| `prefix+,` | rename tab (native `prefix+shift+t`) | tmux `,` |
| `prefix+$` | rename workspace (native `prefix+shift+w`) | tmux `$` rename-session |
| `prefix+o` | cycle pane (native `prefix+tab`) | tmux `o` |
| `prefix+←↓↑→` | focus pane (native `prefix+hjkl`) | tmux `prefix+arrows` |
| `prefix+s` | workspace picker (native `prefix+w`) | tmux `s` choose-tree |

Every one of these was confirmed registered in herdr's own keybind overlay
(`prefix+?`), not just by `herdr config check`.

### Two deliberate divergences

- **`prefix+q` is NOT aliased to detach.** In tmux `prefix+q` is display-panes
  (harmless); leaving herdr's default detach there would turn a reflex into a
  vanished session. Detach is `prefix+d` only; `prefix+q` is left free.
- **`settings` moved to `prefix+shift+s`** so `prefix+s` could become the
  workspace picker (the tmux session-picker equivalent). This is the one
  displaced native binding.

### Two tmux keys that cannot be bound (herdr 0.7.5)

Both **pass `herdr config check` but silently never fire** — verified at
runtime, including confirming the keypress itself reaches the pane and that the
underlying action works when bound to a different key:

- **`prefix+"`** (tmux down-split) — `"prefix+quote"` validates, no-ops. Down-split
  stays on native `prefix+minus`.
- **`prefix+;`** (tmux last-pane) — `"prefix+;"` and `"prefix+semicolon"` both
  validate, no-op. `last_pane` is left unbound; use `prefix+tab`/`prefix+o` to
  cycle. (If a fix lands upstream, this is the first thing to revisit.)

### Learn these natively — they have no clean tmux equivalent

| herdr | what | tmux habit to unlearn |
|-------|------|------------------------|
| `prefix+r` then `hjkl`, `esc` | resize **mode** | repeatable `prefix+C-arrow` |
| `prefix+shift+hjkl` | **directional** pane swap | `{` / `}` rotation |
| *(none)* | no layout presets | `prefix+Space`, `M-1..7` |
| *(automatic)* | persistence is built in | tmux-resurrect / continuum, `prefix+C-s`/`C-r` |
| `prefix+g` | session navigator | *(no analogue)* |
| `prefix+b` | toggle sidebar | *(herdr-specific)* |

---

## Workflow

### Standing repos vs task workspaces

For a repo you simply live in (canopy), one workspace per repo is fine — the
tmux-session habit ports directly.

The interesting case is a **task that spans several repos** — forestrie is ~31
repos and most tasks touch 2–3. The recommended shape is a **task-scoped
workspace with one tab per repo**:

```
session forestrie
├── workspace "canopy"            standing repo
├── workspace "mmr-profile"       a task, spanning 3 repos
│   ├── tab canopy      → …/canopy
│   ├── tab arbor       → …/arbor
│   └── tab univocity   → …/univocity
└── workspace "release-1.4"
    ├── tab release-orchestrator
    └── tab helm-charts
```

**Why one workspace, tabs as the repo axis** (not one workspace per repo):

1. **The sidebar rolls agent state up per workspace.** A task-scoped workspace
   gives *one* attention indicator for the whole task — if the arbor agent is
   blocked, the task lights up. Split across three repo-workspaces, that
   grouping is lost. This roll-up is the main reason to prefer herdr over tmux
   for multi-repo work.
2. **Repos you cross-reference in one task should switch at tab speed**
   (`prefix+1/2/3`, `prefix+n/p`), not workspace-picker speed.

Mechanically this works because `workspace create`, `tab create` and
`pane split` **all accept `--cwd` and `--env`** — verified: each tab's shell
lands in its own repo, and `new_cwd = "follow"` (the default) keeps splits
within a tab in that repo.

### Branch isolation with worktrees

> **herdr's built-in `worktree create` cannot do multi-repo.** Verified:
> `--workspace` and `--cwd` are mutually exclusive, and each call spawns its own
> new workspace under `~/.herdr/worktrees/<repo>/<branch>` — strictly **one repo
> per workspace**. Keep `prefix+shift+g` (`worktree create`) for what it's good
> at: a throwaway branch in a *single* repo.

For a branch-isolated multi-repo task, each repo goes on its own git worktree of
a shared task branch, and one workspace holds a tab per repo — one workspace, one
tab per repo, **each on its own branch simultaneously**. Under the hood that is:

```bash
task=~/Dev/personal/forestrie/.worktrees-herdr/mmr-profile
for r in canopy arbor univocity; do
  git -C ~/Dev/personal/forestrie/$r worktree add -b mmr-profile $task/$r
done
# then: one herdr workspace --cwd $task, one tab --cwd $task/$r per repo
```

You don't run that by hand — [`herdr-task`](#binherdr-tasksh--the-tmuxinator-replacement)
does exactly this. Verified end to end.

### How it meshes with cmux and neovim

- **cmux** — a herdr session lives on its own cmux surface, one per scope. The
  cmux agent buttons still launch agents into whichever herdr pane is focused;
  herdr then classifies and tracks them in its sidebar. Because every
  herdr level is `--cwd`-based, the `agentfiles-link` wiring resolves per repo
  automatically — each repo tab's agent picks up the right `AGENTS.md` with no
  extra step.
- **neovim** — `<C-h/j/k/l>` crosses seamlessly between nvim splits and herdr
  panes, the same feel as vim-tmux-navigator under tmux. See below.

### Neovim integration

Seamless `<C-h/j/k/l>` between nvim splits and herdr panes, mirroring
vim-tmux-navigator. Two cooperating halves:

- **herdr side** — [`bin/herdr-nav.sh`](../bin/herdr-nav.sh), bound to bare
  `ctrl+hjkl`. On each press it checks the focused pane's foreground process: if
  it's nvim, forward the chord into the pane; otherwise move herdr's focus.
- **editor side** — in `neovim-configs` (`lua/plugins/tmux-navigator.lua`, in
  the `lazy-basic` and `lazy-fullstack` worktrees). Gated on `$HERDR_PANE_ID`:
  inside herdr it moves within nvim and, at a split edge, crosses out with
  `herdr pane focus`. **Without** `$HERDR_PANE_ID` it dispatches to
  `NvimTmuxNavigate*` exactly as before — so the tmux path is byte-identical.

Implementation note (why the script, not the community plugin): herdr gives
custom **shell** keybindings `HERDR_ACTIVE_PANE_ID` but **not** `HERDR_PANE_ID`,
so `herdr pane --current` does not resolve and the pane id must be passed
explicitly. The script does this; a verbatim copy of the community plugin would
have misfired.

Trade-off inherited from vim-tmux-navigator: bare `ctrl+l`/`ctrl+k` shadow
readline's clear-screen / kill-line in **non-nvim** panes. Switch to
`alt+hjkl` in the config if that bites.

Related: `~/.config/nvim` is a symlink to the `lazy-basic` config, and `EDITOR`
is plain `nvim` (not `NVIM_APPNAME=nv nvim`) — a single config/data dir avoids
two entry points fighting over one `lazy-lock.json`.

---

## Hooks and scripts

### `bin/herdr-nav.sh` (exists)

The herdr side of the nvim navigation integration. Not called directly — herdr
invokes it via the `ctrl+hjkl` bindings. Degrades gracefully: no pane id or no
`jq` → plain pane movement, no vim awareness.

### `bin/herdr-task.sh` — the tmuxinator replacement

herdr has **no tmuxinator equivalent**, and this is the gap most felt: the
[`config/tmuxinator/*.yml`](../config/tmuxinator) layouts have no direct port.
[`herdr-task`](../bin/herdr-task.sh) (linked to `~/.local/bin/herdr-task`) fills
it for multi-repo work, driving `herdr workspace create` / `tab create` and
`git worktree`.

```bash
herdr-task <task-name> <repo>...
# e.g. herdr-task mmr-profile canopy arbor univocity
```

Run it **from inside the scope's herdr session**. It:

1. `git worktree add -b <task>` each repo into `<scope-root>/.worktrees-herdr/<task>/<repo>`,
2. creates a workspace labelled `<task>` in the ambient session,
3. adds a `root` tab (at the task dir, for whole-task git status) plus one tab
   per repo, each a bare shell in its worktree,
4. focuses the workspace and its first repo tab.

**Conventions** (the three questions this script settled):

| Question | Decision |
|----------|----------|
| Where task worktrees live | `<scope-root>/.worktrees-herdr/<task>/<repo>` |
| How the scope root is known | **derived**, not configured — see below |
| Branch naming | branch **==** task name |
| Task-name format | lowercase kebab (`^[a-z0-9]+(-[a-z0-9]+)*$`), enforced |
| Agent auto-start | **no** — bare shell (see below) |

**Scope root is derived, never configured twice.** The root is the herdr
session directory, which is the agentfiles scope dir (forestrie → its repo tree).
Rather than keep a second copy of that scope→dir mapping, the script derives it
from where you are: parent of your current repo's git top-level, or — if you are
already inside a `.worktrees-herdr` tree — the scope root above it. So the single
place that "configures" it is the directory you launch the session in. Override
with `--root <dir>` or `$HERDR_TASK_ROOT` when running from outside the scope.
A wrong guess fails loudly: each named repo must exist as a git repo under the
resolved root, or it is skipped.

**Why bare shells, not auto-launched agents.** herdr classifies an agent from
the pane's foreground process whichever way the pane started, so auto-launching
would only save the typing — while starting an agent in repos you only meant to
reference, in whichever role the bare command defaults to. Launch one when you
want it (cmux agent button, or just run `claude` / `codex` / `pi`); the sidebar
picks it up immediately. The one thing auto-launch would buy — a fully populated
attention sidebar you can walk away from — isn't worth spending an agent per repo
by default.

**Options / behaviour:**

- `--root <dir>` / `$HERDR_TASK_ROOT` — scope root override.
- `--base <ref>` — base new branches on `<ref>` (default: each repo's HEAD).
- **Re-runnable / idempotent** — existing worktrees, workspace and tabs are
  reused, so re-running `herdr-task <task> …` reattaches rather than duplicating.
  Removing a worktree dir and re-running re-adds it on the existing branch.
- Requires `$HERDR_SESSION` (i.e. a herdr pane) and `jq`.

Because worktrees sit under the scope root — which is not itself a git repo —
they need no per-repo `.gitignore` entry.

---

## Cheat sheet — sessions & tasks

### Start a session

Launch it **from the scope root**, and name it after the scope:

```bash
cd ~/Dev/personal/forestrie && herdr --session forestrie
```

The `cd` is not cosmetic. The launch directory becomes the session's base, and
`herdr-task` derives the scope root from where you are — so launching from
`$HOME` would leave the initial pane at `$HOME` and force every `herdr-task` to
pass `--root`. Launch from the scope root and everything downstream just works.
The same `herdr --session forestrie` **reattaches** if the session already runs,
so it's safe to run from any fresh cmux terminal. (Run it in cmux, never inside
tmux — both use `ctrl+b`.)

> Optional: a per-scope shell alias (e.g. `alias fmux='cd ~/Dev/personal/forestrie && herdr --session forestrie'`)
> is the one sanctioned place to encode a scope→dir mapping — it doesn't
> duplicate anything, since nothing else stores it.

### Start a task (multi-repo)

From inside the session:

```bash
herdr-task mmr-profile canopy arbor univocity
```

Creates a `mmr-profile` workspace with a tab per repo, each on its own
`mmr-profile` worktree branch. Re-run the same line any time to reattach.

### Exit, with persistence

herdr persists to disk, so "exit" is really "how completely":

| You want to… | Do | What persists |
|--------------|----|----------------|
| Step away, leave everything **running** | `prefix+d` (detach) | panes keep running; `herdr --session forestrie` drops you back in |
| Free the resources but **keep the layout** | `herdr session stop forestrie` | processes end; workspaces + tabs are restored (fresh shells) on next `herdr --session forestrie` |
| **Discard** the session entirely | `herdr session stop forestrie && herdr session delete forestrie` | nothing — the persisted session is gone (git worktrees on disk remain) |

**Tasks persist independently of the session.** A task is a workspace plus git
worktrees on disk:

| You want to… | Do | What persists |
|--------------|----|----------------|
| Leave a task, work elsewhere | switch/`prefix+shift+d` close the workspace | worktrees stay on disk; `herdr-task mmr-profile …` re-opens the workspace on them |
| Finish a task for good | close the workspace, then in each repo:<br>`git -C <repo> worktree remove .worktrees-herdr/<task>/<repo>` | nothing (delete the branch too if merged) |

Detaching or stopping the **session** never touches a task's worktrees or
branches — those only go when you `git worktree remove` them.

---

## Quick reference

```bash
herdr                      # start / attach the default (unnamed) session
herdr session list         # all sessions + running/stopped
herdr session attach work  # attach a named session by name
herdr server reload-config # apply config.toml live  (prefix+shift+r)
herdr --default-config     # print the full annotated defaults
herdr config check         # validate config.toml
```

- Docs: <https://herdr.dev/docs> · Concepts, Keyboard, Configuration, Socket API
- Detach: `prefix+d` (this config) — panes keep running, `herdr` reattaches
