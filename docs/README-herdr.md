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

## Keyboard shortcut cheat sheet

Quick lookup for the shortcuts reached for most often.

### cmux

The outer layer these panes live inside — not herdr. herdr's own bindings are
covered in full in [Customized keybindings](#customized-keybindings) below.

| Key | Action |
|-----|--------|
| `cmd+shift+r` | Rename workspace |
| `ctrl+<N>` | Select tab (surface) N |
| `cmd+<N>` | Select workspace N |
| `ctrl+cmd+]` | Next workspace |
| `ctrl+cmd+[` | Previous workspace |
| `cmd+shift+enter` | Pane zoom (full screen pane) |
| `cmd+b` | Show workspace bar (sidebar) |

Verified against cmux's own shortcut registry (`cmux docs shortcuts` →
`cmux-shortcuts.ts`, ids `renameWorkspace`, `selectSurfaceByNumber`,
`selectWorkspaceByNumber`, `nextSidebarTab`/`prevSidebarTab` — labeled
"Next/Previous workspace" in the data despite the `SidebarTab` id in the
name, `toggleSplitZoom`, `toggleSidebar`). Note: current cmux has no
`option+N` binding for per-number selection — only `ctrl+N` (tab/surface)
and `cmd+N` (workspace) — so "select pane N" and "select tab N" are the same
binding, not two separate shortcuts.

### herdr

`prefix` = `ctrl+b`. Effective bindings in this setup — natives plus this
repo's aliases from [`config/herdr/config.toml`](../config/herdr/config.toml).
Full rationale for each is in [Customized keybindings](#customized-keybindings)
and [Learn these natively](#learn-these-natively---they-have-no-clean-tmux-equivalent)
below; this table is just the lookup.

| Key | Action |
|-----|--------|
| `prefix+d` | Detach |
| `prefix+?` | Help |
| `prefix+shift+r` | Reload config |
| `prefix+g` | Session navigator (`goto`) |
| `prefix+shift+s` | Settings |
| `prefix+shift+n` | New workspace |
| `prefix+$` | Rename workspace |
| `prefix+shift+d` | Close workspace |
| `prefix+w` / `prefix+s` | Workspace picker |
| `prefix+(` / `prefix+)` | Previous / next workspace (sidebar Spaces) |
| `prefix+shift+1..9` | Switch to workspace N |
| `prefix+shift+g` | New worktree |
| `prefix+b` | Toggle sidebar (workspace view) |
| `prefix+a` / `prefix+shift+a` | Next / previous agent (sidebar Agents) |
| `prefix+ctrl+1..9` | Focus agent N |
| `prefix+c` | New tab |
| `prefix+,` | Rename tab |
| `prefix+&` | Close tab |
| `prefix+1..9` | Switch to tab N |
| `prefix+n` / `prefix+p` | Next / previous tab |
| `prefix+v` | Split vertical |
| `prefix+minus` | Split horizontal |
| `prefix+x` | Close pane |
| `prefix+z` | Zoom pane (fullscreen) |
| `prefix+hjkl` / `prefix+←↓↑→` | Focus pane |
| `prefix+o` / `prefix+tab` | Cycle pane |
| `prefix+r` then `hjkl`, `esc` | Resize mode |
| `prefix+shift+p` | Rename pane |
| `prefix+[` | Copy mode (`v` select, `y` copy) |
| `prefix+e` | Edit scrollback |
| `ctrl+hjkl` (no prefix) | Navigate panes / nvim splits |

Not listed: actions still unbound by default (`last_pane`) — see
`herdr --default-config` if you want to claim it.

---

## Integration with the dotfiles

Everything is versioned in this repo and linked by
[`install.sh`](../install.sh) (`link_herdr_config`), following the same
symlink-from-repo pattern as tmux, cmux and ghostty:

| Repo file | Linked to | Purpose |
|-----------|-----------|---------|
| [`config/herdr/config.toml`](../config/herdr/config.toml) | `~/.config/herdr/config.toml` | keybindings + vim-nav commands |
| [`bin/herdr-nav.sh`](../bin/herdr-nav.sh) | `~/.local/bin/herdr-nav` | herdr side of vim/herdr navigation |
| [`bin/just-claude.sh`](../bin/just-claude.sh) | `~/.local/bin/just-claude` | claude cli wrapper — turns a `herdr-task`-generated `SKILLS_PATH` into `--plugin-dir` flags |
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

### Switching the sidebar's Spaces and Agents sections

`previous_workspace`/`next_workspace`/`switch_workspace` and `previous_agent`/
`next_agent`/`focus_agent` are unbound by default. Bound here on bare
punctuation/letters/ctrl, deliberately avoiding `cmd` and `alt` — both were
tried first and hit real conflicts verified against Ghostty's own defaults:
`super+0..9` is claimed for tab switching (`ghostty +show-config --default`),
and `macos-option-as-alt` is unset, so Option produces a compose/dead-key
character (e.g. `option+n` → a diacritic) instead of an Alt-modified keypress.

| Key | Action | Why |
|-----|--------|-----|
| `prefix+(` / `prefix+)` | previous/next workspace | tmux itself binds `switch-client -p/-n` to these |
| `prefix+shift+1..9` | switch to workspace N | herdr's own `--default-config` example for `switch_workspace` |
| `prefix+a` / `prefix+shift+a` | next/previous agent | `a` for agent, unbound; shift-pairs like this file's other shift+letter binds |
| `prefix+ctrl+1..9` | focus agent N | `ctrl` chord instead of herdr's suggested `alt+1..9`, which hits the same Option compose-key issue (e.g. `option+1` → `¡` on a US layout) |

Spaces already have a picker (`workspace_picker`, native `prefix+w`/`prefix+s`
alias above) — no separate binding needed. Agents have no dedicated picker
action; `goto` (`prefix+g`, native session navigator) is the closest
cross-workspace/pane fuzzy picker and already reaches agent panes.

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
herdr-task [options] <task-name> <repo>...
# e.g. herdr-task mmr-profile canopy arbor univocity
#      herdr-task eng-2700-thing oracle -p eng-2654-mq-burst-fix -g "what done looks like"
```

Each `<repo>` is also tried as a **named collection** first: if
`$HERDR_REPOS_<REPO>` (repo name upper-cased, dashes → underscores) is set,
its words replace that token; the literal name is only used when no such
variable exists. Define these in the scope's `.envrc` so a task can pull in a
standing group of repos by one word:

```bash
# ~/Dev/personal/forestrie/.envrc
export HERDR_REPOS_ALL="devdocs forestrie-agents canopy arbor univocity mandate forestrie-cli univocity-tools arbor-flux forest-1"
export HERDR_REPOS_CANOPY="devdocs forestrie-agents canopy arbor forestrie-cli"

herdr-task mmr-profile all      # every repo in HERDR_REPOS_ALL
herdr-task mmr-profile canopy   # the canopy bundle, not just the canopy repo
```

Collections can overlap or be mixed with literal repo names on the same
command line; repeats (a repo named directly and pulled in by a collection,
or by two overlapping collections) are silently deduped, first occurrence
wins.

Run it **from inside the scope's herdr session**. It:

1. `git worktree add --no-track -b <task>` each repo into
   `<scope-root>/.worktrees-herdr/<task>/<repo>`, branching from
   `origin/<default>` after a fetch (see **Fresh base** below),
2. creates a workspace labelled `<task>` in the ambient session,
3. adds a `root` tab (at the task dir, for whole-task git status) plus one
   tab for the **first repo on the command line**, a bare shell in its
   worktree — the other repos get worktrees but no tab (see **Tabs** below),
4. prefixes every label it owns with herdr's own tab number (`4:canopy`), so a
   label names the key that herdr's prefix+N binding selects it with,
5. adopts the task's [wif](https://github.com/robinbryce/agentfiles/tree/main/plugins/core/skills/wif)
   stream (`wif adopt <task> -g … -p …`) when `wif` is on `PATH`, so the
   container is tracked from birth with its goal and parent (see **wif** below),
6. prints a next-steps footer — the tab key or `cd` path, the profile
   launcher (`claude-justgames` …), `wif show` — and leaves your focus where
   it is. Pass `--and-focus` to be
   switched into the workspace (its first repo tab) instead.

**Conventions** (the three questions this script settled):

| Question | Decision |
|----------|----------|
| Where task worktrees live | `<scope-root>/.worktrees-herdr/<task>/<repo>` |
| How the scope root is known | **derived**, not configured — see below |
| Branch naming | branch **==** task name |
| Task-name format | lowercase kebab (`^[a-z0-9]+(-[a-z0-9]+)*$`), enforced |
| Agent auto-start | **no** — bare shell (see below) |
| Tabs | `root` + the **first repo** only; `--all-tabs` for one per repo; `herdr-dispatch` creates a missing tab on demand |
| Base of a new branch | `origin/<default>` after a fetch, `--no-track`; `--base <ref>` overrides (`--base HEAD` = the old local-HEAD behaviour) |
| wif stream | created by `herdr-task` (`-g`/`-p`), not by the first prompt; `--no-wif` to skip |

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

**Tabs: root + first repo.** The per-repo tabs beyond the first were never
used, so they are not created: every repo named still gets a worktree (and
its skills on `SKILLS_PATH`), but only `root` and the first repo on the
command line get a tab. Put the repo you will work in first — collection
order counts (`HERDR_REPOS_ORACLE="flip-oracle …"` opens `flip-oracle`).
`--all-tabs` restores one tab per repo. A re-run reuses and renumbers any
later-repo tab that already exists; it never closes one. When
[`herdr-dispatch`](../bin/herdr-dispatch.sh) is asked to drive a repo that
has no tab, it creates the tab at that repo's worktree first (numbered from
herdr's tab list like the others), so fan-out still works per repo.

**Fresh base.** A new task branch starts from `origin/<default branch>`
(`origin/HEAD`, else `origin/main`, else `origin/master`) after a quiet
`git fetch origin`, not from the main checkout's HEAD, which is often days
behind; the script says how far behind it was. Branches are created
`--no-track`, so a task branch never ends up tracking `origin/main`. A repo
with no origin, or a failed fetch, falls back to the local HEAD and says so.
`--base <ref>` forces a base for every repo; `--base HEAD` is the old
behaviour.

**wif: the stream is born with the container.** When `wif` is on `PATH`,
`herdr-task` runs `wif adopt <task>` from the task dir after the tabs exist,
passing `-g <goal>` and `-p <parent>` through. `wif adopt` also clears the
`[tangent as=<task>]` note on the stream the idea came from and seeds the
first session's kickoff, so the dashboard's one-line promotion
(`herdr-task <task> <repos> && wif adopt <task> -g '…'`) and the direct
`herdr-task <task> <repos> -g '…'` form both leave nothing to clean up.
Adopt failures are reported, never fatal; `--no-wif` skips it.

**Options / behaviour:**

- `--root <dir>` / `$HERDR_TASK_ROOT` — scope root override.
- `--base <ref>` — base new branches on `<ref>` (default: `origin/<default>`,
  see **Fresh base**).
- `-g, --goal <text>` / `-p, --parent <id>` — passed to `wif adopt`.
- `--no-wif` — do not touch the wif Ledger; `--all-tabs` — one tab per repo.
- **Re-runnable / idempotent** — existing worktrees, workspace and tabs are
  reused, so re-running `herdr-task <task> …` reattaches rather than duplicating.
  Removing a worktree dir and re-running re-adds it on the existing branch.
- **Re-runnable as a repair, not just a reattach.** Worktrees, workspace and
  tabs are reconciled *independently*, because a workspace routinely outlives
  its tabs — so re-running after a crash rebuilds whatever is missing (a lost
  workspace, individual closed tabs, the `root` tab) on the worktrees that are
  already on disk. Tabs you created and named yourself are left alone.
- Requires `$HERDR_SESSION` (i.e. a herdr pane) and `jq`.

**Tab numbers come from herdr, and the script only mirrors them.** herdr
assigns each tab a per-workspace number — the one `prefix+N` selects — and
never reuses a freed one, so a tab recreated by a repair run comes back with a
*new* number. `herdr-task` therefore relabels its own tabs from herdr's current
numbers on every run rather than handing out numbers of its own, which would
quietly go on advertising a key that no longer selects that tab. A workspace
built in one go reads `1:root, 2:…, 3:…`; one that has been repaired reads
whatever herdr has now (`4:root, 7:canopy`) — always true, not always tidy.

**After a crash, check the session is really back before re-running.**
`$HERDR_SESSION` is inherited by everything a pane spawned and outlives the
session that set it, so a terminal restored by the OS still looks like a herdr
pane while the server behind it is gone. `herdr-task` probes the socket up
front and says so by name, before creating any worktrees:

```
herdr-task: herdr session 'forestrie' is not answering on its socket --
  it has crashed or been stopped, or $HERDR_SESSION is stale in this shell.
  Reattach and re-run from inside it:   herdr --session forestrie
```

Because worktrees sit under the scope root — which is not itself a git repo —
they need no per-repo `.gitignore` entry.

**Skills auto-load: `SKILLS_PATH` + the profile launchers.** Claude Code has no
setting for extra skill directories — only `.claude/skills` (not this repo
set's `just-agents/skills` convention) and the CLI's `--plugin-dir` flag. So
`herdr-task` also (re)writes `<task-dir>/.envrc`, setting `SKILLS_PATH` to a
colon-separated, priority-ordered (command-line argument order) list of
absolute paths, one per repo:

| Repo | Path contributed |
|------|-------------------|
| any repo | `<repo>/just-agents/skills` |
| a repo named `just-agents` | `<repo>/workflow/skills` — its own skills live there, not under a nested `just-agents/`; `vendored/` is ignored for now |

Only the block between the `# --- herdr-task managed: skills-path ... ---`
markers is touched on each run — an existing `.envrc`'s hand-written content
(secrets, per-task env, like a real `curator-mcp/.envrc` fetching
`OPS_MCP_GATEWAY_TOKEN` from Doppler) is left alone. A brand-new file starts
with `source_up_if_exists` so scope-level `.envrc` (e.g. `HERDR_REPOS_*`)
still cascades down. `direnv allow` runs automatically if `direnv` is on
`PATH`.

The consumers are the **profile launchers** — `claude-justgames`,
`claude-personal`, `claude-forestrie`, `claude-home`, and the bare `claude`
router — generated into `~/.config/agentfiles/wrappers.sh` by
`agentfiles bootstrap` / `agentfiles wrappers` and sourced by
[`profiles/common/agents.sh`](../profiles/common/agents.sh). Each turns
`$SKILLS_PATH` into `--plugin-dir <path>` flags **and** sets
`CLAUDE_CONFIG_DIR` to the profile whose `settings.json` carries the wif
hooks and statusline; that is what binds the session to its stream. A bare
`command claude` runs under `~/.claude` and binds to nothing, which is why
these are the only launchers to use. The `claude` router picks the profile
from direnv's `CLAUDE_CONFIG_DIR`, else the directory's scope root
(`~/Dev/justgames` → justgames, `~/Dev/personal/forestrie` → forestrie,
`~/Dev/personal/home` → home, else personal / `DOTFILES_ROLE`). `herdr-task`'s
footer names the right one. [`just-claude`](../bin/just-claude.sh) remains as
a shim that does the same selection and says which launcher to use next time.
Template:
[`bin/herdr-task.envrc.tmpl`](../bin/herdr-task.envrc.tmpl), read from beside
the script (symlink-resolved, so it's found however `herdr-task` was invoked).

### `bin/herdr-task-done.sh` / `bin/herdr-task-force-clean.sh` — teardown

Two ways to take a task workspace down, one safe and one not:

```bash
herdr-task-done <task> [--dry-run]           # keeps anything that still holds work
herdr-task-force-clean <task> [--dry-run]    # discards everything, on the record
herdr-task-done --all --except <task|workspace>,… [--dry-run]   # a sweep
herdr-task-done <task> --park <dir> [--dry-run]   # park: tear down despite open PRs
```

`--park <dir>` is for the `park` tool, which has already pushed every branch and
written a park record to `<dir>` (absolute, must hold `AGENTS.md`). With it, an
OPEN PR whose head equals the worktree's (or clone branch's) local HEAD no longer
keeps the checkout, because the PR head on GitHub is the remote home; an open PR
at a different head still keeps it, with the reason
`open PR #N head <oid7> differs from local HEAD <oid7>`. Dirty trees, live agents
and every other gate are unchanged, and the wif stream is marked
`parked --backing park:<dir>` instead of closed. It is refused with `--all`, and
forwarded to the detached reaper.

[`herdr-task-done`](../bin/herdr-task-done.sh) discovers the task's worktrees
from the task dir (never re-specified), and removes each one only when it is
clean, no OPEN pull request has its branch as head, no live herdr agent is
working in it, and its commits are provably elsewhere: level with the default
branch, at the head of a MERGED pull request, **in a MERGED pull request under
any branch name** (GitHub's commit-to-PR index, squash merges included),
**reachable from any pushed remote branch** (the content is on origin whatever
the branch is called; the fetch prunes, so a branch deleted on GitHub no longer
counts), or named by an approval marker (below). Anything else is reported and
left alone, with the reason: the dirty paths, the agent's pane id, git's own
refusal. A worktree whose git dir holds submodule repos goes only when they
are pristine (initialised ones at their recorded commits and clean; every
submodule git dir, deinit'd ones included, with no commit off its remote refs
after a pruning fetch), using `--force` past git's blanket refusal for that
case alone.

A **standalone clone** in the task dir (not a linked worktree) is deleted only
when that loses nothing its remotes hold: clean, no worktrees of its own, no
commit off the remote refs of every configured remote that is not a local
path, after a named, pruned fetch of each (branches, a detached HEAD, the
stash, tags, notes; refs left by an unconfigured remote count for nothing), no
local-only tag, no remote that is a local path, pristine submodules, and no
local branch that is an open PR's head (work in flight, as for a worktree).
Otherwise it is kept with every reason listed.

**What cannot be read keeps.** A herdr agent list that cannot be read (no
`jq`, several sessions running with none chosen, or a session or agent list
that fails) keeps every worktree and clone, the task dir and the workspace,
since it cannot show that no agent is working there. Without `gh` on `PATH`,
as with a `gh` that fails, no pull request can be checked: a branch ahead of
the default branch and a clone with any local branch are kept, pushed or not.
A clone or submodule repo whose commits cannot be listed (a broken ref, a
missing object) is kept too.

Once every worktree has gone it deletes the `.envrc` **only if it is exactly
what `herdr-task` generated** (a hand-edited one is kept and named), drops the
`.direnv/` cache and the marker, removes the task dir — unless an agent has its
cwd there — archives the task's
[wif](https://github.com/robinbryce/agentfiles/tree/main/plugins/core/skills/wif)
stream (`--no-wif` to skip), and closes the herdr workspace. The workspace is
the one labelled with the task name (a leading `*` allowed) or any whose panes
all sit inside the task dir. It stays open while a live agent is in the
container, while anything was kept (`--close-workspace` to close it anyway),
and whenever one of its panes works **outside** the task dir — `--force`
included, since that pane is another task's work.

**A sweep.** `--all` runs every container under `.worktrees-herdr`, one
invocation each, then prints a summary line per task. `--except` takes task
names or workspace labels; a workspace protects every container it has a pane
in, so `--except code` spares a container the `code` workspace has a session
standing in. An item that names no container and no workspace, or a herdr
workspace or pane list that cannot be read, stops the sweep before it starts:
either would leave unprotected what the caller named. `--all` refuses
`--force` and `--approve`, which belong to one
task, and refuses to run without a reachable herdr session: no container's
live agents would be visible and no `--except` label would resolve.

**Closing out from inside the session.** The end of a session is where you
are surest everything is accounted for, but a session cannot delete the
directory it is standing in or close the pane it runs in. So the run does
everything else now and defers its own worktree, the task dir, the stream and
the workspace to a detached **reaper** (`nohup` + `setsid`, log at
`~/.local/state/herdr-task/<task>.reap.log`) that polls `herdr agent list`
until no agent remains in the container (up to `--wait`, default 2h), then
re-runs `herdr-task-done <task> --reap`. The in-session output ends with
"EXIT THIS SESSION"; do that and the rest is swept.

**Approval marker: evidence git cannot see.** Sometimes the session knows a
branch is safe for reasons the rules above cannot check — its commits are
byte-identical to another branch's open PR, say. Record that from inside:

```bash
herdr-task-done <task> --approve "same SHAs as head of open PR just-agents#35 (robin/…)"
herdr-task-done <task>
```

`--approve` writes `<task-dir>/.closeout.json` naming each worktree kept
*only* for unmerged commits and its exact HEAD; the plain run then removes
those while the HEAD is unchanged (a later commit re-blocks). It never
overrides a dirty tree, an open PR or a live agent. The
[`worktrees-closeout`](https://github.com/robinbryce/agentfiles/tree/main/plugins/core/skills/worktrees-closeout)
skill is the usual author of the evidence string.

[`herdr-task-force-clean`](../bin/herdr-task-force-clean.sh) is for after you
have read that report and want it gone anyway: every worktree under the task
dir is force-removed (dirty, locked or unmerged), its branch deleted, the task
dir `rm -rf`'d, and the workspace closed — over a live agent too, naming it,
though never over a pane working outside the task dir. It prints what it
discards (dirty path counts, commits not on the default branch) so the loss is
recorded. It will only ever delete a directory directly under
`.worktrees-herdr/`, and never through a symlink.

**Tests.** [`tests/herdr-task-done.test.sh`](../tests/herdr-task-done.test.sh)
builds throwaway scope roots (bare origins, clones, linked worktrees,
submodules) and runs `herdr-task-done` against them with fake `gh`, `herdr` and
`wif` on `PATH`; run it after any change to the script.

### `bin/herdr-dispatch.sh` — drive agents in a task workspace

`herdr-task` builds the stage; [`herdr-dispatch`](../bin/herdr-dispatch.sh)
puts actors on it. It starts a **named** agent in a repo tab and submits a
prompt to it, for the execution half of the
[fan-out pattern](#fan-out-single-context-to-decide-agents-to-execute).

```bash
herdr-dispatch <task> <repo> --prompt-file <path>
herdr-dispatch <task> --fanout ./prompts     # prompts/<repo>.md -> that repo
herdr-dispatch <task> --status
```

This does **not** contradict "no agent auto-start" above. That decision is
about not spending an agent on every repo you merely *reference*;
`herdr-dispatch` starts agents only in the repos you are actually dispatching
work to, on demand.

Agents are named `<task>-<repo>`, because herdr agent names are session-global
while tab labels are only workspace-unique — two concurrent tasks would
otherwise both want `canopy`.

**The two failure modes it guards** (both observed in practice):

| Failure | What you see | Guard |
|---|---|---|
| **Silent prompt drop** | `herdr agent prompt` returns success, the text never appears, `state_change_seq` unchanged. Seen when prompting within ~15s of `agent start`, while status *already* reads `idle` | Settle after start, then verify the sequence advanced across the submission; retry, and fail loudly rather than leave you waiting on an agent that was never asked |
| **Blocked on permissions** | Agents launch in manual mode and stop at the first permission prompt — silently, from the coordinator's point of view | `--permission-mode <mode>` passed through to the agent. Deliberately **not** defaulted: the script will not answer permission prompts for you, because that is a decision, not a mechanism |

**Results come back as PRs and tracker updates, never scraped terminal text.**
`--status` reports liveness so you know when to look; `herdr agent read` is for
diagnosing a stuck agent. Terminal output includes the whole scrollback and
banner, and is not a data channel.

- `--permission-mode <mode>` — `acceptEdits` for unattended edits with dangerous
  operations still prompting; `bypassPermissions` only when you mean it.
- `--kind <kind>` — agent kind (default `claude`).
- `$HERDR_DISPATCH_SETTLE` (default 8s), `$HERDR_DISPATCH_TRIES` (default 3).
- Idempotent on start — an already-running agent is reused, not restarted.
- Requires `$HERDR_SESSION` and `jq`.

### Fan-out: single context to decide, agents to execute

The pattern these two scripts serve, and its limit.

**Fan out to execute. Do not fan out to decide.** Per-repo agents are good at
well-specified, independent work: each holds one repo's conventions, build and
tests, and they run in parallel with failures contained. They are structurally
bad at the thing multi-repo work most needs — noticing that two repos disagree.
Cross-repo insights are *connections*, and an agent scoped to one repo cannot
see them: a name that means one thing in canopy and another in arbor, a
dependency that was recorded but never real, a document that contradicts its own
companion. Those surface only in a single context holding several repos at once.

The failure mode is specific: fan out before the cross-repo understanding
exists, and you get N locally-sensible, globally-wrong implementations, each
defensible inside its own repo.

So the sequence is:

1. **One agent, many repos** — read, connect, decide. Write the decision down
   (ADR / ARC) so it outlives the context that produced it.
2. **Write the plan** with a master section and one subsection per repo.
3. **Fan out** — one agent per repo, each given its subsection.

**The plan is the interface**, and it has a falsifiable test: a per-repo section
is ready to dispatch when it is self-contained enough to paste into a fresh
agent that has read none of the discussion. If you find yourself explaining
context in the prompt that the plan should have carried, the plan is not
finished — fix the plan, not the prompt.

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
| Finish a task for good | `herdr-task-done <task>` (keeps unmerged work and says why) | nothing, once every repo is clean and merged |
| Sweep every finished task | `herdr-task-done --all --except <live tasks or workspaces> --dry-run`, then without `--dry-run` | whatever each task keeps, with its reasons in the summary |
| Throw a task away | `herdr-task-force-clean <task>` | nothing — dirty files and unmerged commits are discarded (reported first) |

Detaching or stopping the **session** never touches a task's worktrees or
branches — those only go through `herdr-task-done`, `herdr-task-force-clean`
or a `git worktree remove` of your own.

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
