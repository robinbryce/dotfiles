#!/usr/bin/env bash
# herdr-task-force-clean — destroy a task-scoped herdr workspace created by
# herdr-task, REGARDLESS of what it still holds: every worktree under the task
# dir is removed (dirty, locked, unmerged or not), each worktree's branch is
# deleted, the task dir is rm -rf'd (.envrc and all), and the herdr workspace
# is closed.
#
#   herdr-task-force-clean <task-name>
#   herdr-task-force-clean <task-name> --dry-run
#
# This is the "I have read the closeout report and I want it gone" tool.
# herdr-task-done is the safe one: it keeps anything with uncommitted changes,
# an open PR, or commits not provably merged, and says why. Run that first (or
# /core:worktrees-closeout); reach for this only once you know what you are
# discarding. It prints what it discards -- dirty file counts and commits not
# on the default branch -- so the loss is at least on the record.
#
# What it will not do:
#   * touch anything outside <root>/.worktrees-herdr/<task> (the path is
#     checked for that segment before any rm -rf);
#   * delete a branch that is still checked out in some OTHER worktree (git
#     refuses; the branch is reported and left);
#   * delete remote branches.
#
# Workspace closing is delegated to `herdr-task-done --workspace-only`, so the
# session-resolution logic lives in one place.

set -euo pipefail

die() {
  echo "herdr-task-force-clean: $*" >&2
  exit 1
}
note() { echo "herdr-task-force-clean: $*" >&2; }

usage() {
  sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

Options:
  --root <path>     scope root (default: derived from cwd, or $HERDR_TASK_ROOT)
  --dry-run         report what would be destroyed; change nothing
  --keep-branches   remove worktrees and the task dir but leave branches
  --keep-workspace  leave the herdr workspace open
  --no-wif          do not close the wif stream
  -h, --help        this
EOF
  exit "${1:-0}"
}

# Resolve the sibling herdr-task-done through the symlink, so this works
# whether invoked as ~/.local/bin/herdr-task-force-clean or from the dotfiles
# checkout directly.
SELF="$0"
if command -v readlink >/dev/null 2>&1; then
  SELF="$(readlink -f "$0" 2>/dev/null || echo "$0")"
fi
SCRIPT_DIR="$(cd "$(dirname "$SELF")" && pwd)"
TASK_DONE="$SCRIPT_DIR/herdr-task-done.sh"
[ -x "$TASK_DONE" ] || TASK_DONE="$(command -v herdr-task-done || true)"

ROOT="${HERDR_TASK_ROOT:-}"
DRY=0
KEEP_BRANCHES=0
KEEP_WORKSPACE=0
NO_WIF=0

args=()
while [ $# -gt 0 ]; do
  case "$1" in
  --root)
    ROOT="${2:?--root needs a path}"
    shift 2
    ;;
  --dry-run) DRY=1 && shift ;;
  --keep-branches) KEEP_BRANCHES=1 && shift ;;
  --keep-workspace) KEEP_WORKSPACE=1 && shift ;;
  --no-wif) NO_WIF=1 && shift ;;
  -h | --help) usage 0 ;;
  -*) die "unknown option: $1 (see --help)" ;;
  *)
    args+=("$1")
    shift
    ;;
  esac
done
set -- "${args[@]:-}"

[ $# -ge 1 ] && [ -n "${1:-}" ] || die "usage: herdr-task-force-clean <task-name> (see --help)"
TASK="$1"

[[ "$TASK" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] ||
  die "task name '$TASK' must be lowercase kebab-case"

# --- resolve the scope root (same precedence as herdr-task) ------------------

if [ -z "$ROOT" ]; then
  phys="$(pwd -P)"
  case "$phys" in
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
ROOT="$(cd "$ROOT" && pwd -P)"

TASK_DIR="$ROOT/.worktrees-herdr/$TASK"
note "scope root : $ROOT"
note "task dir   : $TASK_DIR"
[ "$DRY" = 1 ] && note "mode       : DRY RUN (nothing will be changed)"

# Belt and braces before any rm -rf: the only thing this script may destroy
# is a directory directly under <root>/.worktrees-herdr, and not via a symlink.
case "$TASK_DIR" in
*/.worktrees-herdr/"$TASK") ;;
*) die "refusing: $TASK_DIR is not a .worktrees-herdr task dir" ;;
esac
[ -L "$TASK_DIR" ] && die "refusing: $TASK_DIR is a symlink"

# Run from outside the dir we are about to delete -- a cwd inside it would
# leave this shell (and the caller's) in a vanished directory.
cd "$ROOT"

# --- worktrees ---------------------------------------------------------------

removed=0
kept_branches=()

if [ ! -d "$TASK_DIR" ]; then
  note "no task dir -- nothing to remove"
else
  for d in "$TASK_DIR"/*/; do
    [ -d "$d" ] || continue
    wt="${d%/}"
    name="$(basename "$wt")"

    common="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
    if [ -z "$common" ]; then
      if [ "$DRY" = 1 ]; then
        note "would rm -rf $name (not a git worktree)"
      else
        rm -rf "$wt" && note "removed $name (not a git worktree)"
      fi
      removed=$((removed + 1))
      continue
    fi
    main="$(dirname "$common")"
    branch="$(git -C "$wt" branch --show-current 2>/dev/null || true)"
    head_sha="$(git -C "$wt" rev-parse --short HEAD 2>/dev/null || echo '?')"

    # Put what is being thrown away on the record.
    dirty="$(git -C "$wt" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
    base="$(git -C "$main" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || echo origin/main)"
    ahead="?"
    if git -C "$main" rev-parse --verify --quiet "$base" >/dev/null; then
      ahead="$(git -C "$wt" rev-list --count "$base..HEAD" 2>/dev/null || echo '?')"
    fi
    note "$name: ${branch:-detached} @ $head_sha -- discarding $dirty dirty path(s), $ahead commit(s) not on $base"

    if [ "$DRY" = 1 ]; then
      if [ "$KEEP_BRANCHES" = 1 ]; then
        note "would force-remove worktree $name"
      else
        note "would force-remove worktree $name and delete branch '${branch:-$TASK}'"
      fi
      removed=$((removed + 1))
      continue
    fi

    # A locked worktree needs unlocking before even --force will take it.
    git -C "$main" worktree unlock "$wt" >/dev/null 2>&1 || true
    if ! git -C "$main" worktree remove --force "$wt" 2>/dev/null; then
      # git declined (nested submodule, odd state): take the directory anyway
      # and let prune drop the dangling registration.
      rm -rf "$wt"
      note "$name: git worktree remove refused; directory deleted, registration pruned"
    fi
    git -C "$main" worktree prune 2>/dev/null || true

    # A detached worktree still leaves the branch herdr-task created for it;
    # the task branch is the one to drop in that case.
    [ -n "$branch" ] || branch="$TASK"
    if [ "$KEEP_BRANCHES" != 1 ] &&
      git -C "$main" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
      if git -C "$main" branch -D "$branch" >/dev/null 2>&1; then
        note "$name: deleted branch '$branch'"
      else
        kept_branches+=("$main: '$branch' (still checked out in another worktree)")
      fi
    fi
    note "removed $name"
    removed=$((removed + 1))
  done

  # --- task dir, including .envrc and anything else left in it --------------
  if [ "$DRY" = 1 ]; then
    note "would rm -rf $TASK_DIR and everything in it:"
    for entry in "$TASK_DIR"/.[!.]* "$TASK_DIR"/..?* "$TASK_DIR"/*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      echo "    $(basename "$entry")" >&2
    done
  else
    rm -rf "$TASK_DIR" && note "removed task dir"
  fi
fi

if [ ${#kept_branches[@]} -gt 0 ]; then
  note "branches not deleted:"
  for b in "${kept_branches[@]}"; do echo "    $b" >&2; done
fi
if [ "$DRY" = 1 ]; then
  note "$removed worktree dir(s) would be removed"
else
  note "$removed worktree dir(s) removed"
fi

# --- herdr workspace ---------------------------------------------------------

if [ "$KEEP_WORKSPACE" = 1 ]; then
  note "workspace kept (--keep-workspace)"
elif [ -z "$TASK_DONE" ] || [ ! -x "$TASK_DONE" ]; then
  note "herdr-task-done not found -- close the workspace labelled '$TASK' by hand"
else
  # --force: this is the "I want it gone" tool, so the workspace closes even
  # over a live agent in the container (herdr-task-done names the agents it
  # closes over) -- but never over a pane working outside the task dir.
  done_args=(--root "$ROOT" --workspace-only --force)
  [ "$NO_WIF" = 1 ] && done_args+=(--no-wif)
  [ "$DRY" = 1 ] && done_args+=(--dry-run)
  exec "$TASK_DONE" "$TASK" "${done_args[@]}"
fi
