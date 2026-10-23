#!/usr/bin/env bash
# herdr-task-done — tear down a task-scoped herdr workspace created by
# herdr-task: remove each repo's worktree, delete the task branch, drop the task
# dir, and close the herdr workspace.
#
#   herdr-task-done <task-name>
#   herdr-task-done <task-name> --dry-run
#
# Refuses to remove anything that still holds work, and says why. Re-runnable:
# repos already torn down are simply absent. To discard everything regardless,
# use herdr-task-force-clean instead.
#
# Design decisions (mirroring herdr-task):
#   * The repo list is DISCOVERED, never re-specified. herdr-task expands
#     $HERDR_REPOS_<COLLECTION> to decide what to open; repeating that here
#     would go stale the moment a task is re-run with a different set, or a
#     worktree is added or dropped by hand. Instead every subdirectory of
#     <root>/.worktrees-herdr/<task> is interrogated with `git rev-parse
#     --git-common-dir`, which names the checkout that owns it. That is the
#     ground truth: it cannot disagree with reality, and it needs no config.
#   * Likewise the branch is read from the worktree rather than assumed equal
#     to the task name, so a renamed or re-pointed branch is handled.
#   * Tabs are NOT enumerated. `herdr workspace close` closes the workspace and
#     everything in it, so tab discovery would be effort spent to no end -- and
#     would desync if tabs were added or closed manually.
#
# The safety check, and why it is not `git branch -d`:
#   Everything here is squash-merged, so git cannot see a merged task branch as
#   merged -- `git branch -d` refuses it, which pushes you to `-D`, which then
#   also deletes branches that genuinely are not merged. `-d` is therefore worse
#   than useless: it fails on the safe case and gives no protection on the
#   unsafe one. The real question is what GitHub thinks, so a branch is
#   removable when:
#     * the worktree is clean, AND
#     * no OPEN pull request has it as head, AND
#     * either it is level with the default branch, or its head is exactly the
#       headRefOid of a MERGED pull request.
#   Anything else is reported and left alone.
#
# The task dir itself goes once every worktree has gone: the .envrc is deleted
# only when it is exactly what herdr-task generated (a hand-edited one is kept
# and reported), direnv's own .direnv/ cache is dropped, and anything else in
# the dir is reported and keeps the dir alive.
#
# Pipelines: this script runs with pipefail, so never put `grep -q` (or
# `head -n1`) downstream of a command with more output than one match -- the
# early exit SIGPIPEs the producer and the pipeline reads as a failure. On a
# repo with ~90 worktrees that made every registered worktree look
# unregistered. Let the consumer drain its input and redirect instead.

set -euo pipefail

die() {
  echo "herdr-task-done: $*" >&2
  exit 1
}
note() { echo "herdr-task-done: $*" >&2; }

usage() {
  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

Options:
  --root <path>     scope root (default: derived from cwd, or $HERDR_TASK_ROOT)
  --dry-run         report what would happen; change nothing
  --force           remove even when a repo is reported unsafe (implies branch -D)
  --keep-branches   remove worktrees but leave every branch in place
  --keep-workspace  leave the herdr workspace open
  --workspace-only  skip worktrees and the task dir; only close the workspace
                    (used by herdr-task-force-clean after it has done the rest)
  -h, --help        this
EOF
  exit "${1:-0}"
}

ROOT="${HERDR_TASK_ROOT:-}"
DRY=0
FORCE=0
KEEP_BRANCHES=0
KEEP_WORKSPACE=0
WORKSPACE_ONLY=0

args=()
while [ $# -gt 0 ]; do
  case "$1" in
  --root)
    ROOT="${2:?--root needs a path}"
    shift 2
    ;;
  --dry-run) DRY=1 && shift ;;
  --force) FORCE=1 && shift ;;
  --keep-branches) KEEP_BRANCHES=1 && shift ;;
  --keep-workspace) KEEP_WORKSPACE=1 && shift ;;
  --workspace-only) WORKSPACE_ONLY=1 && shift ;;
  -h | --help) usage 0 ;;
  -*) die "unknown option: $1 (see --help)" ;;
  *)
    args+=("$1")
    shift
    ;;
  esac
done
set -- "${args[@]:-}"

[ $# -ge 1 ] && [ -n "${1:-}" ] || die "usage: herdr-task-done <task-name> (see --help)"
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
# Physical path: git reports worktrees by their resolved path, so a scope root
# reached through a symlink (/tmp -> /private/tmp on macOS) would otherwise
# never match the registration check below.
ROOT="$(cd "$ROOT" && pwd -P)"

TASK_DIR="$ROOT/.worktrees-herdr/$TASK"
note "scope root : $ROOT"
note "task dir   : $TASK_DIR"
[ "$DRY" = 1 ] && note "mode       : DRY RUN (nothing will be changed)"

HAVE_GH=0
command -v gh >/dev/null 2>&1 && HAVE_GH=1
[ "$HAVE_GH" = 1 ] || note "gh not on PATH -- cannot check pull requests; anything ahead of its default branch will be kept"

# --- discover ----------------------------------------------------------------

worktrees=()
if [ "$WORKSPACE_ONLY" = 1 ]; then
  note "workspace only -- worktrees and task dir left alone"
elif [ ! -d "$TASK_DIR" ]; then
  note "no task dir -- nothing to remove"
else
  for d in "$TASK_DIR"/*/; do
    [ -d "$d" ] || continue
    worktrees+=("${d%/}")
  done
  [ ${#worktrees[@]} -gt 0 ] || note "task dir is empty"
fi

# Default branch of a checkout, e.g. "main".
#
# Asks GitHub first. The obvious local answer, refs/remotes/origin/HEAD, is a
# symbolic ref set at clone time and never refreshed -- it goes stale silently,
# and a repo whose origin/HEAD still names some long-dead feature branch would
# otherwise measure every worktree as thousands of commits "ahead" of it and be
# kept for no reason. gh is already a dependency of the PR check below, so
# preferring it costs nothing. Fall back to origin/HEAD, then to main.
default_branch() {
  local main="$1" ref name
  if [ "$HAVE_GH" = 1 ]; then
    name="$(cd "$main" && gh repo view --json defaultBranchRef \
      --jq .defaultBranchRef.name 2>/dev/null || true)"
    if [ -n "$name" ]; then
      echo "$name"
      return
    fi
  fi
  ref="$(git -C "$main" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -n "$ref" ]; then
    echo "${ref#refs/remotes/origin/}"
  else
    echo main
  fi
}

kept=0
removed=0
declare -a KEPT_REASONS=()
# Worktree dirs a dry run would have removed. The task-dir pass below reads
# the disk, where they are still present, so it consults this instead --
# otherwise a dry run on a fully clean task reports the dir as kept while the
# real run removes it.
declare -A would_remove=()

for wt in "${worktrees[@]:-}"; do
  [ -n "$wt" ] || continue
  name="$(basename "$wt")"

  common="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if [ -z "$common" ]; then
    KEPT_REASONS+=("$name: not a git worktree -- left alone")
    kept=$((kept + 1))
    continue
  fi
  main="$(dirname "$common")"

  # Only touch worktrees git itself knows about, mirroring herdr-task's check.
  # grep must drain the list (no -q): see the pipefail note in the header.
  wt_phys="$(cd "$wt" && pwd -P)"
  if ! git -C "$main" worktree list --porcelain | grep -xF "worktree $wt_phys" >/dev/null; then
    KEPT_REASONS+=("$name: $wt is not a registered worktree of $main -- left alone")
    kept=$((kept + 1))
    continue
  fi

  branch="$(git -C "$wt" branch --show-current 2>/dev/null || true)"
  reason=""

  # 1. uncommitted work
  if [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]; then
    reason="uncommitted changes"
  fi

  # 2/3. pull-request state, and whether anything is unmerged. A detached HEAD
  # has no branch to look up PRs for, so it is only removable when level with
  # the default branch.
  if [ -z "$reason" ]; then
    git -C "$main" fetch origin --quiet 2>/dev/null || true
    base="$(default_branch "$main")"
    if ! git -C "$main" rev-parse --verify --quiet "origin/$base" >/dev/null; then
      # Without the base there is no way to measure "ahead"; a silent 0 here
      # would delete unmerged work.
      reason="origin/$base not found locally (fetch failed?) -- cannot judge"
    else
      ahead="$(git -C "$wt" rev-list --count "origin/$base..HEAD")"
      head_sha="$(git -C "$wt" rev-parse HEAD)"
      if [ -z "$branch" ]; then
        [ "$ahead" = "0" ] || reason="detached HEAD $ahead commit(s) ahead of origin/$base"
      elif [ "$HAVE_GH" = 1 ]; then
        prs="$(cd "$main" && gh pr list --head "$branch" --state all \
          --json number,state,headRefOid --jq '.[] | "\(.state) \(.number) \(.headRefOid)"' 2>/dev/null || true)"
        open_pr="$(awk '$1=="OPEN" {print; exit}' <<<"$prs")"
        if [ -n "$open_pr" ]; then
          reason="open PR #$(awk '{print $2}' <<<"$open_pr") still has this branch as head"
        elif [ "$ahead" != "0" ]; then
          if ! grep -q "^MERGED .* $head_sha$" <<<"$prs"; then
            reason="$ahead commit(s) ahead of origin/$base with no MERGED PR at this head"
          fi
        fi
      elif [ "$ahead" != "0" ]; then
        reason="$ahead commit(s) ahead of origin/$base (no gh to confirm they merged)"
      fi
    fi
  fi

  if [ -n "$reason" ] && [ "$FORCE" != 1 ]; then
    KEPT_REASONS+=("$name: $reason")
    kept=$((kept + 1))
    continue
  fi
  [ -n "$reason" ] && note "$name: $reason -- removing anyway (--force)"

  if [ "$DRY" = 1 ]; then
    if [ "$KEEP_BRANCHES" = 1 ]; then
      note "would remove worktree $name (branch '$branch' kept)"
    else
      note "would remove worktree $name and delete branch '$branch'"
    fi
    would_remove[$wt]=1
    removed=$((removed + 1))
    continue
  fi

  # Build the flag explicitly: `${FORCE:+--force}` expanded for FORCE=0 as
  # well (0 is a non-empty string), so every removal used to bypass git's own
  # dirty check.
  remove_flags=()
  [ "$FORCE" = 1 ] && remove_flags+=(--force)
  git -C "$main" worktree remove "${remove_flags[@]}" "$wt" ||
    die "failed to remove worktree $wt"
  if [ "$KEEP_BRANCHES" != 1 ] && [ -n "$branch" ]; then
    # -D, not -d: see the header. The PR check above is what makes this safe.
    git -C "$main" branch -D "$branch" >/dev/null 2>&1 ||
      note "$name: worktree removed; branch '$branch' could not be deleted"
  fi
  git -C "$main" worktree prune 2>/dev/null || true
  note "removed $name"
  removed=$((removed + 1))
done

# --- task dir ----------------------------------------------------------------


# True when the .envrc holds nothing but what herdr-task wrote: the
# `source_up_if_exists` line, blank lines, and one managed block. Anything
# else is hand-written (secrets, per-task env) and must survive.
ENVRC_BEGIN='# --- herdr-task managed: skills-path (regenerated by herdr-task; do not hand-edit) ---'
ENVRC_END='# --- end herdr-task managed block ---'
envrc_is_generated() {
  local f="$1"
  grep -qxF "$ENVRC_BEGIN" "$f" || return 1
  [ -z "$(awk -v begin="$ENVRC_BEGIN" -v end="$ENVRC_END" '
    $0 == begin { skip=1; next }
    $0 == end && skip { skip=0; next }
    skip { next }
    $0 == "source_up_if_exists" { next }
    /^[[:space:]]*$/ { next }
    { print }
  ' "$f")" ]
}

if [ "$WORKSPACE_ONLY" = 1 ]; then
  :
elif [ -d "$TASK_DIR" ]; then
  # Remaining worktree directories keep the dir (and its .envrc) alive.
  remaining_dirs=0
  for d in "$TASK_DIR"/*/; do
    [ -d "$d" ] || continue
    [ -n "${would_remove[${d%/}]:-}" ] && continue
    remaining_dirs=$((remaining_dirs + 1))
  done
  if [ "$remaining_dirs" -gt 0 ]; then
    note "task dir kept -- still has $remaining_dirs worktree dir(s)"
  else
    leftovers=()
    for entry in "$TASK_DIR"/.[!.]* "$TASK_DIR"/..?* "$TASK_DIR"/*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      [ -n "${would_remove[$entry]:-}" ] && continue
      case "$(basename "$entry")" in
      .envrc)
        if envrc_is_generated "$entry"; then
          if [ "$DRY" = 1 ]; then note "would remove generated $entry"; else rm -f "$entry"; fi
        else
          leftovers+=("$entry (hand-edited .envrc)")
        fi
        ;;
      .direnv)
        if [ "$DRY" = 1 ]; then note "would remove direnv cache $entry"; else rm -rf "$entry"; fi
        ;;
      *) leftovers+=("$entry") ;;
      esac
    done
    if [ ${#leftovers[@]} -gt 0 ]; then
      note "task dir kept -- holds files herdr-task did not create:"
      for l in "${leftovers[@]}"; do echo "    $l" >&2; done
    elif [ "$DRY" = 1 ]; then
      note "would remove task dir $TASK_DIR"
    else
      rmdir "$TASK_DIR" && note "removed task dir"
    fi
  fi
fi

# --- herdr workspace ---------------------------------------------------------
# Closing the workspace closes every tab in it, so there is nothing to
# enumerate. Needs the socket, which only exists inside a herdr session.

# Resolve which session to talk to, without requiring $HERDR_SESSION.
#
# herdr injects HERDR_SESSION into the panes it owns, so anything started from
# a pane inherits it -- but a shell initialised from the profile instead (cron,
# a background agent, a plain terminal) never sees it, and the CLI then falls
# back to the "default" session, whose socket usually does not exist. Since
# `herdr session list` needs no session of its own, the name can simply be
# looked up: if exactly one session is running, that is unambiguously the one.
# More than one is a genuine ambiguity, so say so rather than guess.
HERDR_ARGS=()
resolve_session() {
  [ -n "${HERDR_SESSION:-}" ] && return 0
  local running count
  running="$(herdr session list 2>/dev/null | awk 'NR>1 && $2=="running" {print $1}')"
  count="$(grep -c . <<<"$running" || true)"
  if [ "$count" = "1" ]; then
    HERDR_ARGS=(--session "$running")
    note "herdr session: $running (auto-detected)"
    return 0
  fi
  if [ "$count" = "0" ]; then
    note "no running herdr session -- leaving the workspace alone"
  else
    note "several herdr sessions running; set HERDR_SESSION to choose:"
    while IFS= read -r s; do echo "    $s" >&2; done <<<"$running"
  fi
  return 1
}

if [ "$KEEP_WORKSPACE" = 1 ]; then
  note "workspace kept (--keep-workspace)"
elif ! resolve_session; then
  echo "  herdr --session <name> workspace list | jq -r '.result.workspaces[] | select(.label==\"$TASK\") | .workspace_id' | xargs -r herdr --session <name> workspace close" >&2
elif ! command -v jq >/dev/null 2>&1; then
  note "jq not on PATH -- close the workspace manually"
else
  # jq picks the first match itself; a trailing `head -n1` would SIGPIPE jq
  # under pipefail when several workspaces share the label.
  ws="$(herdr "${HERDR_ARGS[@]}" workspace list 2>/dev/null |
    jq -r --arg l "$TASK" '[.result.workspaces[] | select(.label==$l) | .workspace_id] | first // empty' || true)"
  if [ -z "$ws" ]; then
    note "no herdr workspace labelled '$TASK'"
  elif [ "$DRY" = 1 ]; then
    note "would close workspace $ws"
  else
    if herdr "${HERDR_ARGS[@]}" workspace close "$ws" >/dev/null 2>&1; then
      note "closed workspace $ws"
    else
      note "could not close workspace $ws"
    fi
  fi
fi

# --- summary -----------------------------------------------------------------

if [ ${#KEPT_REASONS[@]} -gt 0 ]; then
  note "kept $kept:"
  for r in "${KEPT_REASONS[@]}"; do echo "    $r" >&2; done
fi
note "done -- $removed removed, $kept kept"
