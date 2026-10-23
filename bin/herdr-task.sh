#!/usr/bin/env bash
# herdr-task — spin up a task-scoped herdr workspace that spans several repos,
# each on its own git worktree of a shared task branch. The tmuxinator
# replacement for multi-repo work (see docs/README-herdr.md).
#
#   herdr-task [--and-focus] <task-name> <repo>...
#   herdr-task mmr-profile canopy arbor univocity
#
# By default the new workspace is built in the background and focus stays in
# the pane you ran this from. Pass --and-focus to be switched into the
# workspace (its first repo tab) once it is ready.
#
# Each <repo> is also tried as a named collection: if $HERDR_REPOS_<REPO> (repo
# upper-cased, dashes -> underscores) is set, its words are used in place of
# the literal name. Define these in the scope's .envrc, e.g.
#   HERDR_REPOS_ALL="devdocs canopy arbor univocity forestrie-cli"
#   herdr-task mmr-profile all
#
# Produces, in the ambient herdr session:
#   workspace "<task>"
#     tab "N:root"   -> <scope-root>/.worktrees-herdr/<task>          (overview)
#     tab "N:<repo>" -> <scope-root>/.worktrees-herdr/<task>/<repo>   (per repo)
# with each repo checked out on branch "<task>" in its own worktree. Each label
# is prefixed with herdr's own tab number, so it names the key that herdr's
# prefix+N binding uses to select it.
#
# Design decisions (see docs/README-herdr.md "Hooks and scripts"):
#   * Worktrees live at <scope-root>/.worktrees-herdr/<task>/<repo>. The scope
#     root is the herdr session directory == the agentfiles scope dir.
#   * That root is NOT configured anywhere new -- it is derived from where you
#     are (the directory you launched the session in), so there is no second
#     copy of the scope->dir mapping to keep in sync. Override with --root or
#     $HERDR_TASK_ROOT when running from outside the scope tree.
#   * Branch name == task name. Task name must be lowercase kebab-case.
#   * Tabs open a bare shell, not an agent. herdr classifies agents from the
#     foreground process either way, so auto-launching would only save the
#     typing -- at the cost of starting an agent in repos you only meant to
#     reference. Launch one when you want it (cmux button, or just run it).
#   * Worktrees, workspace and tabs are reconciled independently, so a re-run
#     restores whatever is missing. A workspace outlives its tabs (a stopped or
#     crashed session restores workspaces; tabs can be closed by hand), so
#     re-running after a crash rebuilds the tab layout on the worktrees that
#     are already there.

set -euo pipefail

die() {
  echo "herdr-task: $*" >&2
  exit 1
}
note() { echo "herdr-task: $*" >&2; }

# Resolve the script's real directory, following the ~/.local/bin/herdr-task
# symlink (install.sh's link_file target) back to ~/dotfiles/bin, so the
# envrc template can be found beside the script regardless of how it was
# invoked.
resolve_script_dir() {
  local src="${BASH_SOURCE[0]}"
  while [ -h "$src" ]; do
    local dir
    dir="$(cd -P "$(dirname "$src")" && pwd)"
    src="$(readlink "$src")"
    case "$src" in
    /*) ;;
    *) src="$dir/$src" ;;
    esac
  done
  cd -P "$(dirname "$src")" && pwd
}
SCRIPT_DIR="$(resolve_script_dir)"
ENVRC_TEMPLATE="$SCRIPT_DIR/herdr-task.envrc.tmpl"

# Tab labels are "<n>:<name>", where <n> mirrors herdr's own tab number for the
# prefix+N binding (see the numbering pass at the end). Matching is always on
# <name>, so strip the prefix first; a label without one is its own name.
strip_num() {
  local l="$1"
  if [[ "$l" == *:* ]] && [[ "${l%%:*}" =~ ^[0-9]+$ ]]; then
    printf '%s' "${l#*:}"
  else
    printf '%s' "$l"
  fi
}

# Associative arrays (repo dedup, tab numbering) need bash 4+. macOS still ships
# 3.2 as /bin/bash, so a PATH that finds it ahead of homebrew's would otherwise
# fail with a bare "declare: -A: invalid option" partway through.
[ "${BASH_VERSINFO[0]:-0}" -ge 4 ] ||
  die "needs bash 4+ (running ${BASH_VERSION:-unknown}); put homebrew's bash ahead of /bin/bash on PATH"

# Every herdr call here is load-bearing, so none of them may fail quietly. With
# `set -e` and `pipefail`, the old `herdr ... 2>/dev/null | jq ...` idiom killed
# the whole script the moment the herdr end failed -- printing nothing, so a
# dead session looked exactly like a successful run that just happened to stop
# after the worktrees. Route calls through here instead: herdr's own stderr is
# captured and reported, and the caller decides what is fatal.
HERDR_ERR="$(mktemp -t herdr-task)"
trap 'rm -f "$HERDR_ERR"' EXIT
herdr_call() {
  local out rc=0
  out="$(herdr "$@" 2>"$HERDR_ERR")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    note "'herdr $*' failed (exit $rc): $(tr '\n' ' ' <"$HERDR_ERR")"
    return "$rc"
  fi
  printf '%s' "$out"
}

BASE=""
ROOT="${HERDR_TASK_ROOT:-}"
FOCUS=0

usage() {
  # Header comment block == the help text: everything from line 2 to the first
  # blank line, so it cannot drift out of sync when the block grows.
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

args=()
while [ $# -gt 0 ]; do
  case "$1" in
  --root)
    ROOT="${2:?--root needs a path}"
    shift 2
    ;;
  --base)
    BASE="${2:?--base needs a ref}"
    shift 2
    ;;
  --and-focus)
    FOCUS=1
    shift
    ;;
  -h | --help) usage 0 ;;
  --)
    shift
    while [ $# -gt 0 ]; do
      args+=("$1")
      shift
    done
    ;;
  -*) die "unknown option: $1 (see --help)" ;;
  *)
    args+=("$1")
    shift
    ;;
  esac
done
set -- "${args[@]:-}"

[ $# -ge 2 ] || die "usage: herdr-task <task-name> <repo>...  (see --help)"
TASK="$1"
shift
REPOS=("$@")

# --- expand named repo collections -------------------------------------------
# Each <repo> token is tried first as a collection name: if
# $HERDR_REPOS_<TOKEN> (token upper-cased, dashes -> underscores) is set and
# non-empty, its words replace the token entirely -- the literal token is only
# kept when no such variable is set. Lets a scope's .envrc define reusable
# groups, e.g. HERDR_REPOS_ALL="devdocs canopy arbor ..." so
# `herdr-task <task> all` opens every repo in one go. Duplicates (a token
# appearing directly and via a collection, or across overlapping collections)
# are dropped, first occurrence wins, so a repeated repo can't end up racing
# itself for the same tab number below.
declare -A seen_repo
expanded=()
for repo in "${REPOS[@]}"; do
  var="HERDR_REPOS_$(tr '[:lower:]-' '[:upper:]_' <<<"$repo")"
  val="${!var:-}"
  if [ -n "$val" ]; then
    # Intentional word-splitting of the collection.
    # shellcheck disable=SC2206
    tokens=($val)
  else
    tokens=("$repo")
  fi
  for t in "${tokens[@]}"; do
    [ -n "${seen_repo[$t]:-}" ] && continue
    seen_repo[$t]=1
    expanded+=("$t")
  done
done
REPOS=("${expanded[@]}")

# --- preconditions -----------------------------------------------------------

command -v herdr >/dev/null 2>&1 || die "herdr not on PATH"
command -v jq >/dev/null 2>&1 || die "jq not on PATH"

# Task name: lowercase kebab. Also the branch name, so keep it ref-safe.
[[ "$TASK" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] ||
  die "task name '$TASK' must be lowercase kebab-case (a-z, 0-9, single dashes)"

# The workspace is created in the ambient herdr session -- the CLI targets it
# via $HERDR_SESSION, which herdr injects into every pane. Outside a session
# there is nothing sensible to attach to.
[ -n "${HERDR_SESSION:-}" ] ||
  die "not inside a herdr session (\$HERDR_SESSION unset). Run this from a herdr pane."

# $HERDR_SESSION only proves a herdr pane once existed here: it is inherited by
# everything the pane spawned and outlives the session itself, so after a crash
# (or `herdr session stop`) a restored terminal still looks like a herdr pane.
# Probe the socket before doing any work, so an unreachable session says so
# rather than leaving a set of worktrees with no workspace attached to them.
herdr_call workspace list >/dev/null || die "herdr session '$HERDR_SESSION' is not answering on its socket --
  it has crashed or been stopped, or \$HERDR_SESSION is stale in this shell.
  Reattach and re-run from inside it:   herdr --session $HERDR_SESSION
  ('herdr session list' shows what is running.)"

# --- resolve the scope root --------------------------------------------------
# Precedence: explicit --root/$HERDR_TASK_ROOT, else derive from cwd. Inside the
# scope tree the repos are direct children of the root, so the root is the
# parent of any repo's git top-level; at the root itself, cwd is not a repo and
# is the root. Wrong guesses fail loudly at the per-repo check below.

if [ -z "$ROOT" ]; then
  phys="$(pwd -P)"
  case "$phys" in
  # Already inside a task worktree (a likely spot for a re-run, since that is
  # where the script leaves you): climb back out to the scope root, don't
  # treat .worktrees-herdr/<task> as the root.
  */.worktrees-herdr/*) ROOT="${phys%%/.worktrees-herdr/*}" ;;
  *)
    if top="$(git rev-parse --show-toplevel 2>/dev/null)"; then
      ROOT="$(dirname "$top")"
    else
      ROOT="$phys"
    fi
    ;;
  esac
fi
ROOT="${ROOT/#\~/$HOME}"
[ -d "$ROOT" ] || die "scope root not found: $ROOT"
ROOT="$(cd "$ROOT" && pwd)"

TASK_DIR="$ROOT/.worktrees-herdr/$TASK"
note "scope root : $ROOT"
note "task dir   : $TASK_DIR"
note "branch     : $TASK"

# --- create / reuse the worktrees -------------------------------------------

mkdir -p "$TASK_DIR"
ok_repos=()
for repo in "${REPOS[@]}"; do
  main="$ROOT/$repo"
  wt="$TASK_DIR/$repo"

  if ! git -C "$main" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    note "skip '$repo': $main is not a git repo"
    continue
  fi

  if [ -e "$wt" ]; then
    # No `grep -q` here: with pipefail, an early exit on a long worktree list
    # (flip-oracle has ~90) SIGPIPEs git and the registered worktree reads as
    # unregistered. Compare physical paths, which is how git reports them.
    wt_phys="$(cd "$wt" 2>/dev/null && pwd -P || echo "$wt")"
    if git -C "$main" worktree list --porcelain | grep -xF "worktree $wt_phys" >/dev/null; then
      note "reuse '$repo': worktree already present"
      ok_repos+=("$repo")
    else
      note "skip '$repo': $wt exists but is not a registered worktree"
    fi
    continue
  fi

  # Branch may already exist (a re-run, or created elsewhere): attach to it
  # rather than trying to create it again.
  if git -C "$main" show-ref --verify --quiet "refs/heads/$TASK"; then
    if git -C "$main" worktree add "$wt" "$TASK" 2>/dev/null; then
      note "add '$repo': existing branch '$TASK'"
      ok_repos+=("$repo")
    else
      note "skip '$repo': branch '$TASK' is likely checked out in another worktree"
    fi
  else
    if git -C "$main" worktree add -b "$TASK" "$wt" ${BASE:+"$BASE"} 2>/dev/null; then
      note "add '$repo': new branch '$TASK'${BASE:+ from $BASE}"
      ok_repos+=("$repo")
    else
      note "skip '$repo': could not create worktree (see: git -C $main worktree add -b $TASK $wt)"
    fi
  fi
done

[ ${#ok_repos[@]} -gt 0 ] || die "no worktrees created; nothing to open"

# --- generate / update the task .envrc (SKILLS_PATH for just-claude) --------
# One --plugin-dir path per repo that got a worktree above, in command-line
# order (== priority order for claude's --plugin-dir stacking). Every repo
# contributes <repo>/just-agents/skills, except a repo literally named
# "just-agents", which contributes its own workflow/skills.

[ -f "$ENVRC_TEMPLATE" ] || die "missing envrc template: $ENVRC_TEMPLATE"

skills_paths=()
for repo in "${ok_repos[@]}"; do
  wt="$TASK_DIR/$repo"
  if [ "$repo" = "just-agents" ]; then
    skills_paths+=("$wt/workflow/skills")
  else
    skills_paths+=("$wt/just-agents/skills")
  fi
done
SKILLS_PATH_VALUE="$(
  IFS=:
  echo "${skills_paths[*]}"
)"

template_content="$(<"$ENVRC_TEMPLATE")"
rendered="${template_content//__SKILLS_PATH__/$SKILLS_PATH_VALUE}"

ENVRC="$TASK_DIR/.envrc"
BEGIN_MARK='# --- herdr-task managed: skills-path (regenerated by herdr-task; do not hand-edit) ---'
END_MARK='# --- end herdr-task managed block ---'

# .envrc may already exist with hand-written content (secrets, per-task env)
# unrelated to herdr-task -- only touch our own marked block, never the rest.
# The replacement block is passed via a file, not -v: macOS's awk warns on
# embedded newlines in a -v string (it still works, but the warning is noise
# on every run).
if [ -f "$ENVRC" ] && grep -qxF "$BEGIN_MARK" "$ENVRC"; then
  block_file="$(mktemp)"
  printf '%s\n' "$rendered" >"$block_file"
  awk -v begin="$BEGIN_MARK" -v end="$END_MARK" -v blockfile="$block_file" '
    $0 == begin { while ((getline line < blockfile) > 0) print line; skip=1; next }
    $0 == end && skip { skip=0; next }
    skip { next }
    { print }
  ' "$ENVRC" >"$ENVRC.tmp" && mv "$ENVRC.tmp" "$ENVRC"
  rm -f "$block_file"
  note "envrc      : updated skills-path block ($ENVRC)"
elif [ -f "$ENVRC" ]; then
  printf '\n%s\n' "$rendered" >>"$ENVRC"
  note "envrc      : appended skills-path block to existing $ENVRC"
else
  printf 'source_up_if_exists\n\n%s\n' "$rendered" >"$ENVRC"
  note "envrc      : created $ENVRC"
fi

if command -v direnv >/dev/null 2>&1; then
  direnv allow "$TASK_DIR" >/dev/null 2>&1 || true
fi

# --- create / reuse the herdr workspace -------------------------------------
# Re-running herdr-task for the same task reattaches: an existing workspace with
# this label is reused, and only missing repo tabs are added.

ws_json="$(herdr_call workspace list)" || die "could not list workspaces"
ws="$(jq -r --arg l "$TASK" \
  '[.result.workspaces[] | select(.label == $l) | .workspace_id][0] // empty' <<<"$ws_json")"

if [ -z "$ws" ]; then
  created="$(herdr_call workspace create --cwd "$TASK_DIR" --label "$TASK" --no-focus)" ||
    die "failed to create workspace '$TASK'"
  ws="$(jq -r '.result.workspace.workspace_id // empty' <<<"$created")"
  [ -n "$ws" ] || die "failed to create workspace '$TASK' (no workspace_id in: $created)"
  note "workspace  : $ws (created)"
  # Label the default tab -- it sits at the task-dir root, handy for whole-task
  # git status / running things across every repo at once.
  root_tab="$(jq -r '.result.workspace.active_tab_id // empty' <<<"$created")"
  if [ -n "$root_tab" ]; then
    # Bare name for now; the numbering pass below prefixes it.
    herdr_call tab rename "$root_tab" root >/dev/null || note "warn: could not label the root tab"
  fi
else
  note "workspace  : $ws (reused)"
fi

# --- one tab per repo --------------------------------------------------------
# Tabs are reconciled one repo at a time against what the workspace actually
# has, because a workspace routinely outlives its tabs: herdr restores the
# workspace when a stopped or crashed session comes back, and tabs get closed
# by hand. Anything missing is (re-)created, which is what makes a re-run
# *restore* the original layout rather than merely reattach to the remains.

tabs_json="$(herdr_call tab list --workspace "$ws")" ||
  die "could not list the tabs of workspace $ws"

# Index the listing by repo name -- the "<n>:" prefix is display only (see the
# numbering pass below), so it is stripped before matching. A hand-renamed tab
# with no prefix is indexed under its whole label, so it still counts as
# present and is left alone.
declare -A tab_id_by_name
while IFS=$'\t' read -r tid label; do
  [ -n "$tid" ] || continue
  tab_id_by_name[$(strip_num "$label")]="$tid"
done < <(jq -r '.result.tabs[] | [.tab_id, (.label // "")] | @tsv' <<<"$tabs_json")

created_tabs=0
reused_tabs=0
failed_tabs=0
# Tabs this script owns, and so may renumber below -- a tab you named yourself
# is left exactly as you named it.
declare -A managed=([root]=1)

# The overview tab is part of the layout too -- a freshly created workspace
# already has it (renamed above), a restored one may not.
if [ -z "${tab_id_by_name[root]:-}" ]; then
  if out="$(herdr_call tab create --workspace "$ws" --cwd "$TASK_DIR" --label root --no-focus)"; then
    tab_id_by_name[root]="$(jq -r '.result.tab.tab_id // empty' <<<"$out")"
    note "tab 'root': created"
    created_tabs=$((created_tabs + 1))
  else
    note "tab 'root': FAILED to create"
    failed_tabs=$((failed_tabs + 1))
  fi
fi

first_repo_tab=""
for repo in "${ok_repos[@]}"; do
  managed[$repo]=1
  tid="${tab_id_by_name[$repo]:-}"
  if [ -n "$tid" ]; then
    note "tab '$repo': reused"
    reused_tabs=$((reused_tabs + 1))
  else
    if out="$(herdr_call tab create --workspace "$ws" --cwd "$TASK_DIR/$repo" --label "$repo" --no-focus)"; then
      tid="$(jq -r '.result.tab.tab_id // empty' <<<"$out")"
      note "tab '$repo': created"
      created_tabs=$((created_tabs + 1))
    else
      note "tab '$repo': FAILED to create"
      failed_tabs=$((failed_tabs + 1))
      continue
    fi
  fi
  [ -z "$first_repo_tab" ] && first_repo_tab="$tid"
done

# --- number the labels from herdr's own tab numbers --------------------------
# prefix+N selects by the per-workspace number herdr assigns itself, and herdr
# never reuses a number: a tab recreated by a restore comes back as a *new* one.
# So the "<n>:" in a label cannot be handed out by this script -- it would go on
# claiming a number the keybinding had already moved on from. Mirror herdr's
# number instead, on every run, so the label always names the key that selects
# it. Only tabs this script owns are touched.

tabs_json="$(herdr_call tab list --workspace "$ws")" ||
  die "could not list the tabs of workspace $ws"
while IFS=$'\t' read -r tid num label; do
  [ -n "$tid" ] || continue
  name="$(strip_num "$label")"
  [ -n "${managed[$name]:-}" ] || continue
  [ "$label" = "$num:$name" ] && continue
  herdr_call tab rename "$tid" "$num:$name" >/dev/null ||
    note "warn: could not label tab $tid as '$num:$name'"
done < <(jq -r '.result.tabs[] | [.tab_id, (.number | tostring), (.label // "")] | @tsv' <<<"$tabs_json")

# --- land the user in it (only when asked) -----------------------------------
# Everything above was created --no-focus, so without --and-focus the run is a
# pure background build and the pane that invoked it keeps the focus.

if [ "$FOCUS" -eq 1 ]; then
  herdr_call workspace focus "$ws" >/dev/null || note "warn: could not focus workspace $ws"
  if [ -n "$first_repo_tab" ]; then
    herdr_call tab focus "$first_repo_tab" >/dev/null || note "warn: could not focus tab $first_repo_tab"
  fi
else
  note "focus      : left where it was (pass --and-focus to switch to the workspace)"
fi

note "done -> workspace '$TASK': ${#ok_repos[@]} repo tabs ($created_tabs created, $reused_tabs reused)"
[ "$failed_tabs" -eq 0 ] || die "$failed_tabs tab(s) could not be created (see above)"
