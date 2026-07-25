#!/usr/bin/env bash
# herdr-task — spin up a task-scoped herdr workspace that spans several repos,
# each on its own git worktree of a shared task branch. The tmuxinator
# replacement for multi-repo work (see docs/README-herdr.md).
#
#   herdr-task <task-name> <repo>...
#   herdr-task mmr-profile canopy arbor univocity
#
# Produces, in the ambient herdr session:
#   workspace "<task>"
#     tab "root"   -> <scope-root>/.worktrees-herdr/<task>          (overview)
#     tab "<repo>" -> <scope-root>/.worktrees-herdr/<task>/<repo>   (per repo)
# with each repo checked out on branch "<task>" in its own worktree.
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

set -euo pipefail

die() { echo "herdr-task: $*" >&2; exit 1; }
note() { echo "herdr-task: $*" >&2; }

BASE=""
ROOT="${HERDR_TASK_ROOT:-}"

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT="${2:?--root needs a path}"; shift 2 ;;
    --base) BASE="${2:?--base needs a ref}"; shift 2 ;;
    -h | --help) usage 0 ;;
    --) shift; while [ $# -gt 0 ]; do args+=("$1"); shift; done ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) args+=("$1"); shift ;;
  esac
done
set -- "${args[@]:-}"

[ $# -ge 2 ] || die "usage: herdr-task <task-name> <repo>...  (see --help)"
TASK="$1"; shift
REPOS=("$@")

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
    if git -C "$main" worktree list --porcelain | grep -qxF "worktree $wt"; then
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

# --- create / reuse the herdr workspace -------------------------------------
# Re-running herdr-task for the same task reattaches: an existing workspace with
# this label is reused, and only missing repo tabs are added.

ws="$(herdr workspace list 2>/dev/null |
  jq -r --arg l "$TASK" '.result.workspaces[] | select(.label==$l) | .workspace_id' | head -n1)"

if [ -z "$ws" ]; then
  created="$(herdr workspace create --cwd "$TASK_DIR" --label "$TASK" --no-focus 2>/dev/null)"
  ws="$(jq -r '.result.workspace.workspace_id' <<<"$created")"
  [ -n "$ws" ] && [ "$ws" != null ] || die "failed to create workspace"
  note "workspace  : $ws (created)"
  # Label the default tab -- it sits at the task-dir root, handy for whole-task
  # git status / running things across every repo at once.
  root_tab="$(jq -r '.result.workspace.active_tab_id // empty' <<<"$created")"
  [ -n "$root_tab" ] && herdr tab rename "$root_tab" root >/dev/null 2>&1 || true
else
  note "workspace  : $ws (reused)"
fi

# --- one tab per repo --------------------------------------------------------

existing_tabs="$(herdr tab list --workspace "$ws" 2>/dev/null |
  jq -r '.result.tabs[].label')"
first_repo_tab=""
for repo in "${ok_repos[@]}"; do
  if grep -qxF "$repo" <<<"$existing_tabs"; then
    tid="$(herdr tab list --workspace "$ws" 2>/dev/null |
      jq -r --arg l "$repo" '.result.tabs[] | select(.label==$l) | .tab_id' | head -n1)"
    note "tab '$repo': reused"
  else
    tid="$(herdr tab create --workspace "$ws" --cwd "$TASK_DIR/$repo" --label "$repo" --no-focus 2>/dev/null |
      jq -r '.result.tab.tab_id')"
    note "tab '$repo': created"
  fi
  [ -z "$first_repo_tab" ] && first_repo_tab="$tid"
done

# --- land the user in it -----------------------------------------------------

herdr workspace focus "$ws" >/dev/null 2>&1 || true
[ -n "$first_repo_tab" ] && herdr tab focus "$first_repo_tab" >/dev/null 2>&1 || true

note "done -> workspace '$TASK' (${#ok_repos[@]} repo tabs)"
