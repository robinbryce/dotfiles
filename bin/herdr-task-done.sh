#!/usr/bin/env bash
# herdr-task-done — tear down a task-scoped herdr workspace created by
# herdr-task: remove each repo's worktree, delete the task branch, drop the task
# dir, and close the herdr workspace.
#
#   herdr-task-done <task-name>
#   herdr-task-done <task-name> --dry-run
#   herdr-task-done <task-name> --approve "<evidence>"   # then run it plain
#   herdr-task-done --all [--except <task|workspace>,…] [--dry-run]
#   herdr-task-done <task-name> --park <dir>   # park: open PRs at local HEAD do not keep it
#
# Refuses to remove anything that still holds work, and says why. Re-runnable:
# repos already torn down are simply absent. To discard everything regardless,
# use herdr-task-force-clean instead.
#
# Closing out FROM INSIDE the session (the natural place to be sure everything
# is accounted for) works: the run does everything it safely can now, and hands
# its own worktree, the task dir, the wif stream and the workspace to a
# detached reaper that waits for the session's agent to exit. Evidence the
# session had but git cannot see (e.g. "these commits are the head of open PR
# #35 under another branch name") is recorded with --approve, so the later,
# outside run can act on it.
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
#   * The workspace is found by its label (the task name, a leading `*`
#     allowed) or because every one of its panes sits inside the task dir, so
#     a renamed workspace is still found. One with any pane outside the task
#     dir is never closed, --force included: that pane is another task's work.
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
#       headRefOid of a pull request MERGED into the default branch, or GitHub
#       lists its HEAD in such a pull request under any branch name (at or
#       below that PR's head).
#   Anything else is reported and left alone.
#
# A worktree is ALSO removable when its HEAD is reachable from any pushed
# remote branch (the content is on origin, whatever the branch is called; every
# remote is fetched by name, its whole branch namespace with --prune, so a
# branch deleted on GitHub no longer counts, and a remote that is a local path
# never does), or
# when an approval marker (.closeout.json, written by --approve) names its
# exact HEAD. Neither overrides a dirty tree, an OPEN PR, or a live agent.
#
# A standalone clone in the task dir (not a linked worktree) is deleted only
# when that loses nothing its remotes hold: clean, no worktrees of its own, no
# commit -- branch, detached HEAD, stash, tag or notes -- off every remote ref,
# no local-only tag, no local-path remote, pristine submodules, and no local
# branch that is an open PR's head. Otherwise it is kept with every reason
# listed.
#
# A worktree that is the cwd of a live herdr agent is never removed under it
# (that breaks the session), nor is the task dir while an agent sits at its
# root, and the workspace is not closed while a live agent remains in the
# container. Run from inside the container, those steps are deferred to a
# detached reaper instead of refused. An agent list that cannot be read keeps
# all three: it cannot show there is no agent. Several herdr sessions with
# none chosen, a session list that cannot be read, or no jq to parse the
# list, count as unreadable.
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
# Every git call below names its repo with -C. An inherited GIT_DIR would
# override that and make any directory look like the top of that repo.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR

die() {
  echo "herdr-task-done: $*" >&2
  exit 1
}
note() { echo "herdr-task-done: $*" >&2; }

usage() {
  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

Options:
  --root <path>     scope root (default: derived from cwd, or $HERDR_TASK_ROOT)
  --dry-run         report what would happen; change nothing
  --force           remove even when a repo is reported unsafe (implies branch -D)
  --keep-branches   remove worktrees but leave every branch in place
  --keep-workspace  leave the herdr workspace open
  --close-workspace close the workspace even though worktrees or clones were
                    kept (by default it stays open while anything is kept)
  --all             run every container under .worktrees-herdr, one at a time,
                    then summarise (refuses --force, --approve; needs a
                    reachable herdr session)
  --except <list>   with --all: comma-separated task names or workspace labels
                    to leave alone; a workspace protects every container it
                    has a pane in; an item that names neither stops the sweep
  --workspace-only  skip worktrees and the task dir; only close the workspace
                    (used by herdr-task-force-clean after it has done the rest)
  --approve <text>  record an approval marker for every worktree kept only for
                    unmerged commits, with <text> as the evidence; change nothing
  --park <dir>      the container is being parked into <dir> (absolute, holds
                    AGENTS.md): an OPEN PR whose head equals the local HEAD no
                    longer keeps a worktree or clone (the PR head is the remote
                    home); a different head still does. The wif stream is
                    marked parked (backing park:<dir>) instead of closed.
  --no-wif          do not close the wif stream
  --reap            (internal) wait until no live agent remains in the
                    container, then proceed; spawned detached by an inside run
  --wait <seconds>  how long --reap waits for agents (default 7200)
  -h, --help        this
EOF
  exit "${1:-0}"
}

ROOT="${HERDR_TASK_ROOT:-}"
DRY=0
FORCE=0
KEEP_BRANCHES=0
KEEP_WORKSPACE=0
CLOSE_WORKSPACE=0
ALL=0
EXCEPT=""
WORKSPACE_ONLY=0
APPROVE=""
NO_WIF=0
PARK=
REAP=0
WAIT="${HERDR_TASK_DONE_WAIT:-7200}"
SELF="$0"
if command -v readlink >/dev/null 2>&1; then
  SELF="$(readlink -f "$0" 2>/dev/null || echo "$0")"
fi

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
  --close-workspace) CLOSE_WORKSPACE=1 && shift ;;
  --all) ALL=1 && shift ;;
  --except)
    EXCEPT="${2:?--except needs a comma-separated list}"
    shift 2
    ;;
  --workspace-only) WORKSPACE_ONLY=1 && shift ;;
  --approve)
    APPROVE="${2:?--approve needs the evidence text}"
    shift 2
    ;;
  --no-wif) NO_WIF=1 && shift ;;
  --park)
    PARK="${2:?--park needs a directory}"
    shift 2
    ;;
  --reap) REAP=1 && shift ;;
  --wait)
    WAIT="${2:?--wait needs seconds}"
    shift 2
    ;;
  -h | --help) usage 0 ;;
  -*) die "unknown option: $1 (see --help)" ;;
  *)
    args+=("$1")
    shift
    ;;
  esac
done
set -- "${args[@]:-}"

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

# --- herdr session (needed early now: live-agent checks) ---------------------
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
HERDR_OK=0
# Several sessions running and none chosen, or a session list that cannot be
# read: agents may well exist, but whose list to read cannot be told.
HERDR_UNREADABLE=0
resolve_session() {
  if [ -n "${HERDR_SESSION:-}" ]; then
    HERDR_OK=1
    return 0
  fi
  local list running count
  if ! list="$(herdr session list 2>/dev/null)"; then
    HERDR_UNREADABLE=1
    note "cannot read the herdr session list -- live agents cannot be ruled out"
    return 1
  fi
  running="$(awk 'NR>1 && $2=="running" {print $1}' <<<"$list")"
  count="$(grep -c . <<<"$running" || true)"
  if [ "$count" = "1" ]; then
    HERDR_ARGS=(--session "$running")
    HERDR_OK=1
    note "herdr session: $running (auto-detected)"
    return 0
  fi
  if [ "$count" = "0" ]; then
    note "no running herdr session -- cannot see live agents; leaving the workspace alone"
  else
    HERDR_UNREADABLE=1
    note "several herdr sessions running; set HERDR_SESSION to choose:"
    while IFS= read -r s; do echo "    $s" >&2; done <<<"$running"
  fi
  return 1
}
if command -v herdr >/dev/null 2>&1; then resolve_session || true; fi

# Live agents whose cwd is under <dir>: "<pane> (<status>, <title>)<TAB>cwd"
# per line -- the pane id is what you close to let a kept worktree go (agents
# carry no name). Empty when herdr is not installed or no session is running:
# then no herdr agent can exist. Fails when the agent list cannot be read --
# several sessions and none chosen, a session list that fails, no jq to parse
# it, or the session's list unreadable: that cannot show there is none, so
# callers keep.
NO_AGENT_LIST="cannot read the herdr agent list -- a live agent cannot be ruled out"
live_agents_under() {
  if [ "$HERDR_OK" != 1 ]; then
    [ "$HERDR_UNREADABLE" != 1 ] || return 1
    return 0
  fi
  command -v jq >/dev/null 2>&1 || return 1
  local json
  json="$(herdr "${HERDR_ARGS[@]}" agent list 2>/dev/null)" || return 1
  jq -r --arg d "$1" '(.result.agents // error("no agent list"))[]
      | select(((.cwd // "") == $d) or ((.cwd // "") | startswith($d + "/")))
      | "\(.pane_id // "-") (\(.agent_status // "?")\((.terminal_title_stripped // "")[0:40]
          | if . == "" then "" else ", " + . end))\t\(.cwd)"' <<<"$json" 2>/dev/null
}

agents_oneline() { tr '\t' ' ' <<<"$1" | paste -sd ';' - ; }

# Workspaces that belong to this task, one id per line: labelled with the task
# name (a leading `*` allowed), or with every pane inside the task dir -- a
# workspace renamed after herdr-task made it.
task_workspaces() {
  {
    herdr "${HERDR_ARGS[@]}" workspace list 2>/dev/null |
      jq -r --arg l "$TASK" '.result.workspaces[]? | select(.label == $l or .label == ("*" + $l)) | .workspace_id'
    herdr "${HERDR_ARGS[@]}" pane list 2>/dev/null |
      jq -r --arg d "$TASK_DIR" 'def inside: . == $d or startswith($d + "/");
        [.result.panes[]? | select(.workspace_id != null)] | group_by(.workspace_id)[]
        | select(all(.[]; (.cwd // "") | inside)) | .[0].workspace_id'
  } | awk 'NF && !seen[$0]++' || true
}

# Panes of workspace <ws> whose cwd is outside the task dir: closing the
# workspace would end whatever runs there, and that is not this task's to end.
# Fails when the pane list cannot be read, which proves nothing about where
# the panes are.
panes_outside() {
  local json
  json="$(herdr "${HERDR_ARGS[@]}" pane list --workspace "$1" 2>/dev/null)" || return 1
  jq -r --arg d "$TASK_DIR" '(.result.panes // error("no pane list"))[]
      | select((.cwd // "") as $c | ($c == $d or ($c | startswith($d + "/"))) | not)
      | "\(.pane_id) (\(.agent_status // "-")) \(.cwd // "-")"' <<<"$json" 2>/dev/null
}

# --- --all: every container under .worktrees-herdr -----------------------------
# One run per container, each a separate invocation of this script so every
# rule above applies unchanged. The batch itself deletes nothing and keeps the
# caller's cwd, so a container hosting the caller still defers to a reaper.

# Containers --except protects, one per line: each listed name (a leading `*`
# ignored), and every container in which a workspace so labelled has a pane --
# naming a workspace means "leave alone whatever it is working in". Dies when
# a herdr list cannot be read, or an item names no container and no
# workspace: either way the sweep would go on to remove what the caller
# meant to protect.
excepted_tasks() {
  local -a items=() names=()
  local i n wsj pj labels ids
  IFS=',' read -r -a items <<<"$EXCEPT"
  for i in "${items[@]}"; do
    # Trim the ends only: a workspace label may hold spaces.
    i="${i#"${i%%[![:space:]]*}"}"
    i="${i%"${i##*[![:space:]]}"}"
    i="${i#\*}"
    [ -z "$i" ] || names+=("$i")
  done
  [ ${#names[@]} -gt 0 ] || return 0
  if ! wsj="$(herdr "${HERDR_ARGS[@]}" workspace list 2>/dev/null)" ||
    ! jq -e '.result.workspaces | arrays' <<<"$wsj" >/dev/null 2>&1; then
    die "--except: cannot read the herdr workspace list"
  fi
  if ! pj="$(herdr "${HERDR_ARGS[@]}" pane list 2>/dev/null)" ||
    ! jq -e '.result.panes | arrays' <<<"$pj" >/dev/null 2>&1; then
    die "--except: cannot read the herdr pane list"
  fi
  for n in "${names[@]}"; do
    if [[ "$n" != */* ]] && [ -d "$ROOT/.worktrees-herdr/$n" ]; then continue; fi
    jq -e --arg n "$n" 'any(.result.workspaces[]; (.label // "" | ltrimstr("*")) == $n)' <<<"$wsj" >/dev/null ||
      die "--except: '$n' names no container under $ROOT/.worktrees-herdr and no herdr workspace"
  done
  printf '%s\n' "${names[@]}"
  labels="$(printf '%s\n' "${names[@]}" | jq -R . | jq -sc .)"
  ids="$(jq -c --argjson l "$labels" '[.result.workspaces[]
    | select((.label // "" | ltrimstr("*")) as $x | any($l[]; . == $x)) | .workspace_id]' <<<"$wsj")"
  jq -r --argjson ids "$ids" --arg r "$ROOT/.worktrees-herdr/" '.result.panes[]
    | select(.workspace_id as $w | any($ids[]; . == $w)) | (.cwd // "") | select(startswith($r))
    | ltrimstr($r) | split("/")[0]' <<<"$pj"
}

if [ -n "$PARK" ]; then
  [ "$ALL" != 1 ] || die "--all refuses --park: a park record belongs to one task"
  case "$PARK" in /*) ;; *) die "--park needs an absolute path, got: $PARK" ;; esac
  [ -f "$PARK/AGENTS.md" ] || die "--park $PARK has no AGENTS.md (not a park record dir)"
fi

if [ "$ALL" = 1 ]; then
  [ -z "${1:-}" ] || die "--all takes no task name"
  [ "$FORCE" != 1 ] || die "--all refuses --force: force one task at a time"
  [ -z "$APPROVE" ] || die "--all refuses --approve: evidence belongs to one task"
  [ "$REAP" != 1 ] && [ "$WORKSPACE_ONLY" != 1 ] || die "--all refuses --reap and --workspace-only"
  # Without herdr no child sees a live agent and --except resolves no
  # workspace label, so one sweep would remove worktrees under every running
  # agent, the ones the caller named to protect included.
  if [ "$HERDR_OK" != 1 ] || ! command -v jq >/dev/null 2>&1 ||
    ! herdr "${HERDR_ARGS[@]}" agent list 2>/dev/null | jq -e '.result.agents' >/dev/null 2>&1; then
    die "--all needs a reachable herdr session and jq, to see live agents and resolve --except workspace labels; set HERDR_SESSION"
  fi
  # Each child resolves the session afresh. Hand it this one: a child that
  # finds a second session started mid-sweep would otherwise see no agents.
  export HERDR_SESSION="${HERDR_SESSION:-${HERDR_ARGS[1]}}"
  pass=(--root "$ROOT")
  [ "$DRY" = 1 ] && pass+=(--dry-run)
  [ "$KEEP_BRANCHES" = 1 ] && pass+=(--keep-branches)
  [ "$KEEP_WORKSPACE" = 1 ] && pass+=(--keep-workspace)
  [ "$CLOSE_WORKSPACE" = 1 ] && pass+=(--close-workspace)
  [ "$NO_WIF" = 1 ] && pass+=(--no-wif)
  except_tasks="$(excepted_tasks)" || exit 1
  summary=()
  failed=0
  for d in "$ROOT/.worktrees-herdr"/*/; do
    [ -d "$d" ] || continue
    t="$(basename "$d")"
    if grep -qxF -- "$t" <<<"$except_tasks"; then
      note "skip $t (--except)"
      continue
    fi
    echo "=== $t" >&2
    if out="$("$SELF" "$t" "${pass[@]}" 2>&1)"; then rc=0; else rc=$?; fi
    grep -vE '^herdr-task-done: (scope root|task dir) +:' <<<"$out" >&2 || true
    last="$(awk '/^herdr-task-done: done -- / {l = $0; sub(/^herdr-task-done: done -- /, "", l)} END {print l}' <<<"$out")"
    if [ "$rc" = 0 ]; then
      summary+=("$t: ${last:-?}")
    else
      summary+=("$t: FAILED (exit $rc)")
      failed=$((failed + 1))
    fi
  done
  note "--all summary:"
  for s in "${summary[@]}"; do echo "    $s" >&2; done
  [ "$failed" = 0 ] || exit 1
  exit 0
fi
[ -z "$EXCEPT" ] || die "--except needs --all"

# --- the task ------------------------------------------------------------------

[ $# -ge 1 ] && [ -n "${1:-}" ] || die "usage: herdr-task-done <task-name> (see --help)"
TASK="$1"

[[ "$TASK" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] ||
  die "task name '$TASK' must be lowercase kebab-case"

TASK_DIR="$ROOT/.worktrees-herdr/$TASK"
MARKER="$TASK_DIR/.closeout.json"
note "scope root : $ROOT"
note "task dir   : $TASK_DIR"
[ "$DRY" = 1 ] && note "mode       : DRY RUN (nothing will be changed)"
[ -n "$APPROVE" ] && note "mode       : APPROVE (record evidence; nothing removed)"

# Are we running from inside the container we are about to take down? Then our
# own worktree (and the workspace) cannot go yet -- see the reaper below.
INSIDE=0
cwd_phys="$(pwd -P 2>/dev/null || true)"
case "$cwd_phys" in
"$TASK_DIR" | "$TASK_DIR"/*) INSIDE=1 ;;
esac
# Never let this process itself sit in a directory it may delete.
cd "$ROOT"

# --- reaper: wait for the session that spawned us to leave -------------------
if [ "$REAP" = 1 ]; then
  note "reap       : waiting up to ${WAIT}s for live agents to leave $TASK_DIR"
  waited=0
  while :; do
    la="$(live_agents_under "$TASK_DIR")" || la="($NO_AGENT_LIST)"
    [ -n "$la" ] || break
    if [ "$waited" -ge "$WAIT" ]; then
      die "reap: gave up after ${WAIT}s; still live: $(agents_oneline "$la")"
    fi
    note "reap       : $(date -u +%H:%M:%S) still live after ${waited}s: $(agents_oneline "$la")"
    sleep 10
    waited=$((waited + 10))
  done
  note "reap       : no live agent in the container after ${waited}s -- proceeding"
  INSIDE=0
fi

# --- approval marker (B3) -----------------------------------------------------
# {task, approved_at, session, evidence, repos: {<repo>: <HEAD sha>}}. Written
# by --approve for worktrees kept only for unmerged commits; honoured by a plain
# run when the recorded sha is still the HEAD.
marker_sha() { # <repo> -> recorded sha or ""
  [ -f "$MARKER" ] || return 0
  jq -r --arg r "$1" '.repos[$r] // empty' "$MARKER" 2>/dev/null || true
}
marker_desc() {
  [ -f "$MARKER" ] || return 0
  jq -r '"approved \(.approved_at) by session \((.session // "") | if . == "" then "-" else . end): \(.evidence)"' "$MARKER" 2>/dev/null || true
}
declare -A approve_sha=()

HAVE_GH=0
command -v gh >/dev/null 2>&1 && HAVE_GH=1
[ "$HAVE_GH" = 1 ] || note "gh not on PATH -- cannot check pull requests; a branch ahead of its default branch, and a standalone clone with any branch, will be kept"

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

# "uncommitted changes: N path(s), e.g. a, b, c" from `git status --porcelain`.
# Every dirty check below passes --untracked-files=all --ignore-submodules=none:
# porcelain otherwise follows status.showUntrackedFiles and the submodule
# ignore settings, and a repo set to hide untracked files reads as clean.
dirty_summary() {
  echo "uncommitted changes: $(awk 'END {print NR}' <<<"$1") path(s), e.g. $(awk 'NR <= 3 {print substr($0, 4)}' <<<"$1" | paste -sd, - | sed 's/,/, /g')"
}

# Fetch every configured remote of a repo (named by the git options given:
# -C <dir>, or --git-dir=<dir>) by name over its whole branch namespace, and
# print a --remotes=<r>/* for each one that is not a local path: the only refs
# that say what is pushed now. Fails when any fetch fails. `fetch --all
# --prune` is not enough: it skips a remote set to skipFetchAll, and prunes
# only the refs a narrowed fetch refspec maps, so a branch deleted upstream
# lingers. A refs/remotes/<x>/ whose remote is no longer configured is never
# fetched, so it is never trusted either (`--not --remotes` trusts them all).
# Submodule repos are each fetched by submodules_pristine, never recursively.
# A config that cannot be read is not "no remotes": that fails too.
fetch_remotes() {
  local key url r remotes rc=0
  remotes="$(git "$@" config --get-regexp '^remote\..*\.url$' 2>/dev/null)" || rc=$?
  # Exit 1 is "no remote configured"; anything else is git failing.
  [ "$rc" = 0 ] || [ "$rc" = 1 ] || return 1
  while read -r key url; do
    [ -n "$key" ] || continue
    r="${key#remote.}"
    r="${r%.url}"
    git "$@" fetch --prune --quiet --no-recurse-submodules "$r" "+refs/heads/*:refs/remotes/$r/*" \
      2>/dev/null || return 1
    case "$url" in /* | .* | \~* | file:*) ;; *) echo "--remotes=$r/*" ;; esac
  done <<<"$remotes"
}

# True when the repo at git dir <gd> holds no commit -- branch, detached HEAD,
# stash, tag or notes -- off the remote refs fetch_remotes trusts. A rev-list
# that fails (a broken ref, a missing object) prints nothing, and that is not
# "nothing unpushed": it fails too. The work tree is named as the git dir
# itself: a branch that git-rm's a submodule deletes its work tree but leaves
# core.worktree naming it, and every git call then dies on the missing path.
gitdir_pushed() {
  local trusted out
  local -a trust=()
  trusted="$(fetch_remotes --git-dir="$1" --work-tree="$1")" || return 1
  [ -z "$trusted" ] || mapfile -t trust <<<"$trusted"
  out="$(git --git-dir="$1" --work-tree="$1" rev-list --max-count=1 --all \
    --not ${trust[@]+"${trust[@]}"} 2>/dev/null)" || return 1
  [ -z "$out" ]
}

# True when deleting the submodule repos of <dir> loses nothing their remotes
# hold. Removing the worktree with --force (or rm -rf of a clone) deletes every
# git dir under <git dir>/modules whole -- initialised, uninitialised or
# deinit'd -- so each one, after a pruning fetch, must have no commit off its
# remote refs: no branch, detached HEAD, stash, tag or notes of its own. Every
# initialised submodule must also sit at the commit the superproject records,
# with a clean tree. git's blanket refusal to remove a worktree whose git dir
# holds submodule repos then protects nothing.
submodules_pristine() {
  local st mods m gd
  st="$(git -C "$1" submodule status --recursive 2>/dev/null)" || return 1
  if grep -q '^[+U]' <<<"$st"; then return 1; fi
  mods="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)/modules"
  if [ -d "$mods" ]; then
    # Every git dir at any depth (submodule names nest: lib/sub, a/modules/b),
    # found by its object store. Never -prune on the name: a submodule named
    # lib/objects has its git dir at modules/lib/objects, and pruning there
    # hides its store, modules/lib/objects/objects. The HEAD test drops dirs
    # that only bear the name.
    while IFS= read -r m; do
      m="${m%/objects}"
      [ -f "$m/HEAD" ] || continue
      gitdir_pushed "$m" || return 1
    done < <(find "$mods" -type d -name objects)
  fi
  [ -z "$(git -C "$1" submodule foreach --recursive --quiet \
    'git status --porcelain --untracked-files=all --ignore-submodules=none' 2>/dev/null)" ] || return 1
  # The same for any initialised submodule whose git dir is not under modules.
  while IFS= read -r gd; do
    case "$gd" in "$mods"/*) continue ;; esac
    gitdir_pushed "$gd" || return 1
  done < <(git -C "$1" submodule foreach --recursive --quiet 'git rev-parse --absolute-git-dir' 2>/dev/null)
}

# Why the standalone clone <dir> cannot be deleted, one reason per line; empty
# when deleting it loses nothing its remotes hold. Unlike a linked worktree, a
# clone owns its stash, tags, notes, submodule repos and any worktrees of its
# own, and it goes with rm -rf: no git check stands behind the deletion. What
# is lost even then -- reflog-only commits and ignored files -- is what
# removing a worktree and deleting its branch loses too.
clone_blockers() {
  local c="$1" local_tags trusted
  local -a trust=()
  if ! trusted="$(fetch_remotes -C "$c")"; then
    echo "fetch failed -- cannot judge"
    return 0
  fi
  [ -z "$trusted" ] || mapfile -t trust <<<"$trusted"
  local dirty
  dirty="$(git -C "$c" status --porcelain --untracked-files=all --ignore-submodules=none 2>/dev/null || true)"
  if [ -n "$dirty" ]; then
    dirty_summary "$dirty"
  fi
  if [ "$(git -C "$c" worktree list --porcelain | grep -c '^worktree ')" != 1 ]; then
    echo "has linked worktrees of its own"
  fi
  # --all is every local ref and HEAD: branches, a detached HEAD, the stash,
  # tags and notes. Reachability, not branch names, so a branch with no
  # upstream passes when its commits are on some remote branch. A rev-list
  # that fails (a broken ref, a missing object) prints nothing: that is not
  # "nothing unpushed".
  local unpushed
  if ! unpushed="$(git -C "$c" rev-list --max-count=1 --all --not ${trust[@]+"${trust[@]}"} 2>/dev/null)"; then
    echo "cannot list its commits (a broken ref or missing object) -- cannot judge"
  elif [ -n "$unpushed" ]; then
    echo "commits on no remote ref (a branch, the stash, a tag or notes)"
  fi
  local_tags="$(comm -23 <(git -C "$c" tag | sort) \
    <(git -C "$c" ls-remote --tags origin 2>/dev/null | sed -E 's#.*refs/tags/##; s#\^\{\}$##' | sort -u) |
    paste -sd' ' -)"
  if [ -n "$local_tags" ]; then
    echo "local-only tags: $local_tags"
  fi
  # A remote that is a local path is only another local copy.
  if git -C "$c" config --get-regexp '^remote\..*\.url$' 2>/dev/null |
    awk '$2 ~ /^(\/|\.|~|file:)/' | grep . >/dev/null; then
    echo "a remote is a local path"
  fi
  # Ungated: a submodule the checkout no longer has (dropped upstream, or a
  # branch without it) still leaves its git dir under modules, and rm -rf
  # takes that too.
  if ! submodules_pristine "$c"; then
    echo "submodules not pristine: dirty, off their recorded commits, or holding commits no remote has"
  fi
  # Work in flight, as for a worktree: a branch that is an OPEN PR's head.
  # Without gh, as with a failing one, nothing shows there is none.
  if [ "$HAVE_GH" != 1 ]; then
    if [ -n "$(git -C "$c" for-each-ref --count=1 --format=x refs/heads 2>/dev/null)" ]; then
      echo "gh not on PATH -- cannot check open PRs"
    fi
  else
    local b open
    while IFS= read -r b; do
      [ -n "$b" ] || continue
      # A failing gh is not "no PRs": it cannot show there is no open one.
      if ! open="$(cd "$c" && gh pr list --head "$b" --state all --json number,state,headRefOid \
        --jq '.[] | select(.state == "OPEN") | "\(.number) \(.headRefOid)"' </dev/null 2>/dev/null)"; then
        echo "gh failed -- cannot check open PRs"
        break
      fi
      [ -n "$open" ] || continue
      if [ -n "$PARK" ]; then
        # Parking: an open PR at this branch's own head is the remote home.
        local lsha pn poid differs=""
        lsha="$(git -C "$c" rev-parse --verify --quiet "refs/heads/$b" 2>/dev/null || true)"
        while read -r pn poid; do
          [ -n "$pn" ] || continue
          if [ "$poid" != "$lsha" ]; then
            differs="$pn $poid"
            break
          fi
        done <<<"$open"
        [ -z "$differs" ] || echo "open PR #${differs%% *} head $(cut -c1-7 <<<"${differs#* }") differs from local HEAD $(cut -c1-7 <<<"$lsha") (branch $b)"
      else
        echo "open PR $(awk '{printf "%s#%s", (n++ ? ", " : ""), $1}' <<<"$open") has its branch $b as head"
      fi
    done < <(git -C "$c" for-each-ref --format='%(refname:short)' refs/heads)
  fi
  return 0
}

kept=0
removed=0
declare -a KEPT_REASONS=()
declare -a deferred=()
# Worktree dirs a dry run would have removed. The task-dir pass below reads
# the disk, where they are still present, so it consults this instead --
# otherwise a dry run on a fully clean task reports the dir as kept while the
# real run removes it.
declare -A would_remove=()
# Per checkout: "ok" once fetch_remotes has succeeded this run, "failed" when
# it could not. B1 below trusts remote-tracking branches only after "ok".
declare -A FETCHED=()

for wt in "${worktrees[@]:-}"; do
  [ -n "$wt" ] || continue
  name="$(basename "$wt")"

  common="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  # A plain directory inside some other repo (the scope root is often one)
  # resolves to that repo. Its state says nothing about this directory, so
  # only a directory that is the top of its own working tree, and holds its
  # own .git (a clone's dir, a linked worktree's file), is judged.
  if [ -z "$common" ] || [ ! -e "$wt/.git" ] ||
    [ "$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null || true)" != "$(cd "$wt" && pwd -P)" ]; then
    KEPT_REASONS+=("$name: not a git worktree -- left alone")
    kept=$((kept + 1))
    continue
  fi
  main="$(dirname "$common")"

  # A standalone clone: its git dir is its own common dir. `git worktree list`
  # names every repo's main working tree, so the registration check below
  # would pass and `worktree remove` then refuse it. It goes only when
  # clone_blockers finds nothing, and never through a symlink.
  if [ "$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)" = "$common" ]; then
    if [ -L "$wt" ]; then
      KEPT_REASONS+=("$name: a symlink to a clone -- left alone")
      kept=$((kept + 1))
      continue
    fi
    blockers="$(clone_blockers "$wt")"
    if ! live="$(live_agents_under "$(cd "$wt" && pwd -P)")"; then
      [ "$FORCE" = 1 ] || blockers="$NO_AGENT_LIST${blockers:+$'\n'$blockers}"
      live=""
    fi
    if [ -n "$live" ] && [ "$FORCE" != 1 ]; then
      if [ "$INSIDE" = 1 ] && [ -z "$blockers" ]; then
        deferred+=("$wt")
        note "$name: standalone clone hosts this session -- deferred to the reaper"
        continue
      fi
      blockers="live agent in this clone: $(agents_oneline "$live")${blockers:+$'\n'$blockers}"
    fi
    if [ -n "$APPROVE" ]; then
      continue
    fi
    if [ -n "$blockers" ] && [ "$FORCE" != 1 ]; then
      KEPT_REASONS+=("$name: standalone clone kept -- $(paste -sd';' - <<<"$blockers" | sed 's/;/; /g')")
      kept=$((kept + 1))
      continue
    fi
    [ -n "$blockers" ] && note "$name: $(paste -sd';' - <<<"$blockers") -- deleting the clone anyway (--force)"
    if [ "$DRY" = 1 ]; then
      if [ -n "$blockers" ]; then
        note "would delete standalone clone $name"
      else
        note "would delete standalone clone $name (nothing in it is missing from its remotes)"
      fi
      would_remove[$wt]=1
    else
      # As for a refused worktree removal: keep it and carry on. Dying here
      # left every later worktree, the task dir and the workspace untouched.
      if ! err="$(rm -rf "$wt" 2>&1)"; then
        KEPT_REASONS+=("$name: could not delete the clone: $(tr '\n' ' ' <<<"$err" | sed -E 's/ +$//')")
        kept=$((kept + 1))
        continue
      fi
      note "deleted standalone clone $name"
    fi
    removed=$((removed + 1))
    continue
  fi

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

  # 1. uncommitted work, named: an untracked plan dir is often the only copy.
  dirty="$(git -C "$wt" status --porcelain --untracked-files=all --ignore-submodules=none 2>/dev/null || true)"
  if [ -n "$dirty" ]; then
    reason="$(dirty_summary "$dirty")"
  fi

  # 2/3. pull-request state, and whether anything is unmerged. A detached HEAD
  # has no branch to look up PRs for, so it is only removable when level with
  # the default branch.
  if [ -z "$reason" ]; then
    # Pruned: a branch deleted on GitHub otherwise lingers as origin/<b>, and
    # B1 would call a worktree "pushed" whose only copy is about to go. Every
    # remote, by name: B1 looks at every remote, so every remote's branches
    # must be current, whatever its fetch refspec or skipFetchAll says.
    if [ -z "${FETCHED[$main]:-}" ]; then
      if fetch_remotes -C "$main" >/dev/null; then
        FETCHED[$main]=ok
      else
        FETCHED[$main]=failed
      fi
    fi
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
        # A failing gh (expired token, rate limit, no network) is not "no
        # PRs": it cannot show there is no open one, and B1 below would then
        # remove a pushed branch that is still in flight.
        if ! prs="$(cd "$main" && gh pr list --head "$branch" --state all \
          --json number,state,headRefOid,baseRefName \
          --jq '.[] | "\(.state) \(.number) \(.headRefOid) \(.baseRefName)"' 2>/dev/null)"; then
          reason="gh failed -- cannot check open PRs"
        elif open_pr="$(awk '$1=="OPEN" {print; exit}' <<<"$prs")" && [ -n "$open_pr" ] && [ -z "$PARK" ]; then
          reason="open PR #$(awk '{print $2}' <<<"$open_pr") still has this branch as head"
        elif [ -n "$PARK" ] && [ -n "$open_pr" ]; then
          # Parking: an open PR at exactly our HEAD is the remote home.
          park_diff="$(awk -v h="$head_sha" '$1=="OPEN" && $3 != h {print; exit}' <<<"$prs")"
          if [ -n "$park_diff" ]; then
            reason="open PR #$(awk '{print $2}' <<<"$park_diff") head $(awk '{print substr($3,1,7)}' <<<"$park_diff") differs from local HEAD ${head_sha:0:7}"
          fi
        elif [ "$ahead" != "0" ]; then
          # Merged into the default branch: one merged into a stacked or
          # feature branch has not landed, and that branch may yet go.
          if ! awk -v h="$head_sha" -v b="$base" '$1 == "MERGED" && $3 == h && $4 == b {f = 1} END {exit !f}' <<<"$prs"; then
            reason="$ahead commit(s) ahead of origin/$base with no MERGED PR at this head"
          fi
        fi
      elif [ "$ahead" != "0" ]; then
        # As with a failing gh, nothing shows that no OPEN PR has this branch
        # as head. So this reason is not the unmerged class below: being
        # pushed, or an approval marker, does not lift it.
        reason="gh not on PATH -- cannot check open PRs ($ahead commit(s) ahead of $base)"
      fi

      # The unmerged-commits class of reason -- the only one evidence can lift.
      unmerged=0
      case "$reason" in
      *"commit(s) ahead of origin/"*) unmerged=1 ;;
      esac
      if [ "$unmerged" = 1 ] && [ "$HAVE_GH" = 1 ]; then
        # The PR may carry another branch name: a worktree cut from a checkout
        # sitting on that branch, or a renamed PR branch. GitHub's commit-to-PR
        # index finds it, squash merges and deleted branches included. Only a
        # PR MERGED into the default branch lifts the reason; an open one is
        # still in flight.
        merged_pr="$( (cd "$main" && gh api "repos/{owner}/{repo}/commits/$head_sha/pulls" 2>/dev/null) |
          jq -r --arg h "$head_sha" --arg b "$base" 'map(select(.merged_at != null and .base.ref == $b)) | first // empty
            | "#\(.number) (\(if .head.sha == $h then "at its head" else "HEAD inside it" end))"' \
            2>/dev/null || true)"
        if [ -n "$merged_pr" ]; then
          note "$name: $reason -- but merged PR $merged_pr; removable"
          reason=""
          unmerged=0
        fi
      fi
      if [ "$unmerged" = 1 ]; then
        # B1: on a remote under ANY branch name -> the content is not only here.
        # A remote that is a local path is only another local copy.
        on_remote=""
        if [ "${FETCHED[$main]:-}" = ok ]; then
          while read -r key url; do
            case "$url" in /* | .* | \~* | file:*) continue ;; esac
            key="${key#remote.}"
            on_remote="$(git -C "$main" for-each-ref --contains "$head_sha" \
              --format='%(refname:lstrip=2)' "refs/remotes/${key%.url}/" 2>/dev/null |
              awk '!/\/HEAD$/ && !f {print; f = 1}' || true)"
            [ -z "$on_remote" ] || break
          done < <(git -C "$main" config --get-regexp '^remote\..*\.url$' 2>/dev/null || true)
        else
          reason="$reason (fetch failed, so remote branches were not checked)"
        fi
        if [ -n "$on_remote" ]; then
          note "$name: $reason -- but HEAD is on $on_remote (pushed); removable"
          reason=""
        elif [ -n "$APPROVE" ]; then
          approve_sha[$name]="$head_sha"
        elif [ "$(marker_sha "$name")" = "$head_sha" ]; then
          note "$name: $reason -- $(marker_desc); removable"
          reason=""
        elif [ -n "$(marker_sha "$name")" ]; then
          reason="$reason (approval marker is for $(marker_sha "$name" | cut -c1-12), HEAD moved to ${head_sha:0:12})"
        fi
      fi
    fi
  fi

  # git refuses to remove a worktree whose git dir holds submodule repos,
  # clean or not ("working trees containing submodules cannot be moved or
  # removed"). When they are pristine, --force is the only way past that
  # refusal, and it is used for nothing else.
  sub_force=0
  if [ -z "$reason" ] && [ -d "$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)/modules" ]; then
    if submodules_pristine "$wt"; then
      sub_force=1
    else
      reason="submodules not pristine: dirty, off their recorded commits, or holding commits no remote has"
    fi
  fi

  # B2: a live agent is working in this worktree. From inside the container
  # that is (at least) us: defer to the reaper. From outside: keep, and say who.
  if ! live="$(live_agents_under "$wt_phys")"; then
    [ "$FORCE" = 1 ] || reason="$NO_AGENT_LIST${reason:+; $reason}"
    live=""
  fi
  if [ -n "$live" ] && [ "$FORCE" != 1 ]; then
    if [ "$INSIDE" = 1 ]; then
      if [ -z "$reason" ]; then
        deferred+=("$wt")
        note "$name: hosts this session -- deferred to the reaper"
        continue
      fi
    else
      reason="live agent in this worktree: $(agents_oneline "$live")${reason:+; $reason}"
    fi
  fi

  if [ -n "$APPROVE" ]; then
    continue
  fi

  if [ -n "$reason" ] && [ "$FORCE" != 1 ]; then
    KEPT_REASONS+=("$name: $reason")
    kept=$((kept + 1))
    continue
  fi
  [ -n "$reason" ] && note "$name: $reason -- removing anyway (--force)"

  [ "$sub_force" = 1 ] && note "$name: submodules clean at their recorded commits -- removing with --force past git's submodule refusal"

  if [ "$DRY" = 1 ]; then
    if [ -z "$branch" ]; then
      note "would remove worktree $name (detached HEAD; no branch to delete)"
    elif [ "$KEEP_BRANCHES" = 1 ]; then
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
  if [ "$FORCE" = 1 ] || [ "$sub_force" = 1 ]; then remove_flags+=(--force); fi
  # A refusal (locked, or anything git still objects to) keeps this one and
  # moves on: dying here left every later worktree, the task dir and the
  # workspace untouched.
  if ! err="$(git -C "$main" worktree remove "${remove_flags[@]}" "$wt" 2>&1)"; then
    KEPT_REASONS+=("$name: git refused to remove it: $(tr '\n' ' ' <<<"$err" | sed -E 's/^(fatal|error): //; s/ +$//')")
    kept=$((kept + 1))
    continue
  fi
  if [ "$KEEP_BRANCHES" != 1 ] && [ -n "$branch" ]; then
    # -D, not -d: see the header. The PR check above is what makes this safe.
    git -C "$main" branch -D "$branch" >/dev/null 2>&1 ||
      note "$name: worktree removed; branch '$branch' could not be deleted"
  fi
  git -C "$main" worktree prune 2>/dev/null || true
  note "removed $name"
  removed=$((removed + 1))
done

# --- approve: write the marker and stop ---------------------------------------

if [ -n "$APPROVE" ]; then
  if [ ${#approve_sha[@]} -eq 0 ]; then
    note "nothing to approve: no worktree is kept only for unmerged commits"
    if [ ${#KEPT_REASONS[@]} -gt 0 ]; then
      note "kept for other reasons (not approvable):"
      for r in "${KEPT_REASONS[@]}"; do echo "    $r" >&2; done
    fi
    exit 0
  fi
  [ -d "$TASK_DIR" ] || die "task dir missing; nothing to approve"
  repos_json="{}"
  for n in "${!approve_sha[@]}"; do
    repos_json="$(jq -c --arg n "$n" --arg h "${approve_sha[$n]}" '.[$n] = $h' <<<"$repos_json")"
    note "approve    : $n @ ${approve_sha[$n]:0:12}"
  done
  if [ "$DRY" = 1 ]; then
    note "would write $MARKER"
  else
    jq -n --arg t "$TASK" --arg a "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg s "${CLAUDE_SESSION_ID:-}" \
      --arg e "$APPROVE" --argjson r "$repos_json" \
      '{task: $t, approved_at: $a, session: $s, evidence: $e, repos: $r}' >"$MARKER"
    note "wrote      : $MARKER"
  fi
  if [ "$INSIDE" = 1 ]; then
    note "next       : herdr-task-done $TASK   (from inside: your own worktree is swept after you exit)"
  else
    note "next       : herdr-task-done $TASK"
  fi
  exit 0
fi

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

TASK_DIR_GONE=0
if [ "$WORKSPACE_ONLY" = 1 ]; then
  TASK_DIR_GONE=1
elif [ -d "$TASK_DIR" ]; then
  # Remaining worktree directories keep the dir (and its .envrc) alive.
  remaining_dirs=0
  for d in "$TASK_DIR"/*/; do
    [ -d "$d" ] || continue
    [ -n "${would_remove[${d%/}]:-}" ] && continue
    remaining_dirs=$((remaining_dirs + 1))
  done
  if [ "$remaining_dirs" -gt 0 ]; then
    if [ ${#deferred[@]} -gt 0 ] && [ "$remaining_dirs" -eq ${#deferred[@]} ]; then
      note "task dir kept for now -- only the deferred worktree(s) remain"
    else
      note "task dir kept -- still has $remaining_dirs worktree dir(s)"
    fi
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
      .closeout.json)
        if [ "$DRY" = 1 ]; then note "would remove approval marker $entry"; else rm -f "$entry"; fi
        ;;
      *) leftovers+=("$entry") ;;
      esac
    done
    # An agent whose cwd is the task dir itself (a session started at the
    # container root) would be left standing in a deleted directory.
    root_agents_read=1
    root_agents="$(live_agents_under "$TASK_DIR")" || root_agents_read=0
    if [ ${#leftovers[@]} -gt 0 ]; then
      note "task dir kept -- holds files herdr-task did not create:"
      for l in "${leftovers[@]}"; do echo "    $l" >&2; done
      # A kept item like a kept worktree: it keeps the workspace open too.
      KEPT_REASONS+=("task dir: holds ${#leftovers[@]} file(s) herdr-task did not create (listed above)")
      kept=$((kept + 1))
    elif [ "$root_agents_read" = 0 ] && [ "$FORCE" != 1 ]; then
      note "task dir kept -- $NO_AGENT_LIST"
    elif [ -n "$root_agents" ] && [ "$FORCE" != 1 ]; then
      if [ "$INSIDE" = 1 ]; then
        deferred+=("$TASK_DIR")
        note "task dir deferred to the reaper -- this session has its cwd in it"
      else
        note "task dir kept -- agent(s) have their cwd in it: $(agents_oneline "$root_agents")"
      fi
    elif [ "$DRY" = 1 ]; then
      note "would remove task dir $TASK_DIR"
      TASK_DIR_GONE=1
    else
      rmdir "$TASK_DIR" && note "removed task dir" && TASK_DIR_GONE=1
    fi
  fi
fi

# --- herdr workspace ---------------------------------------------------------
# Closing the workspace closes every tab in it, so there is nothing to
# enumerate. Needs the socket, which only exists inside a herdr session.

live_all_read=1
live_all="$(live_agents_under "$TASK_DIR")" || live_all_read=0
if [ "$KEEP_WORKSPACE" = 1 ]; then
  note "workspace kept (--keep-workspace)"
elif [ ${#deferred[@]} -gt 0 ]; then
  note "workspace kept for now -- closed by the reaper once this session has left"
elif [ "$live_all_read" = 0 ] && [ "$FORCE" != 1 ]; then
  note "workspace kept -- $NO_AGENT_LIST"
elif [ -n "$live_all" ] && [ "$FORCE" != 1 ]; then
  note "workspace kept -- live agent(s) in the container: $(agents_oneline "$live_all")"
elif [ "$kept" -gt 0 ] && [ "$CLOSE_WORKSPACE" != 1 ]; then
  # Something is still here to finish or decide on; its tabs are the way in.
  note "workspace kept -- $kept kept item(s) in the task dir (--close-workspace to close it anyway)"
elif [ "$HERDR_OK" != 1 ]; then
  echo "  herdr --session <name> workspace list | jq -r '.result.workspaces[] | select(.label==\"$TASK\" or .label==\"*$TASK\") | .workspace_id' | xargs -r herdr --session <name> workspace close" >&2
elif ! command -v jq >/dev/null 2>&1; then
  note "jq not on PATH -- close the workspace manually"
else
  workspaces="$(task_workspaces)"
  [ -n "$workspaces" ] ||
    note "no herdr workspace for '$TASK' (labelled with it, or with every pane inside the task dir)"
  for ws in $workspaces; do
    if ! outside="$(panes_outside "$ws")"; then
      note "workspace $ws kept -- could not read its panes, so one outside the task dir cannot be ruled out"
    elif [ -n "$outside" ]; then
      # Even under --force: those panes are another task's work.
      note "workspace $ws kept -- it has pane(s) outside the task dir: $(paste -sd';' - <<<"$outside" | sed 's/;/; /g')"
    elif [ "$DRY" = 1 ]; then
      note "would close workspace $ws"
    else
      [ -z "$live_all" ] || note "closing workspace $ws over live agent(s) (--force): $(agents_oneline "$live_all")"
      if herdr "${HERDR_ARGS[@]}" workspace close "$ws" >/dev/null 2>&1; then
        note "closed workspace $ws"
      else
        note "could not close workspace $ws"
      fi
    fi
  done
fi

# --- wif stream (B5) -----------------------------------------------------------
# Once the task dir is gone (or force-clean has done the rest) the stream is
# archived. "no stream" is not a failure.

if [ "$NO_WIF" = 1 ]; then
  :
elif [ ${#deferred[@]} -gt 0 ]; then
  :                                   # the reaper closes it with the task dir
elif [ "$TASK_DIR_GONE" = 1 ] && command -v wif >/dev/null 2>&1; then
  if [ -n "$PARK" ]; then
    if [ "$DRY" = 1 ]; then
      note "would mark wif stream $TASK parked (park:$PARK)"
    elif wif_out="$(cd "$ROOT" && wif mark --stream "$TASK" -s parked --backing "park:$PARK" 2>&1)"; then
      note "wif        : stream $TASK parked"
    else
      note "wif        : $(tr '\n' ' ' <<<"$wif_out")"
    fi
  elif [ "$DRY" = 1 ]; then
    note "would close wif stream $TASK"
  elif wif_out="$(cd "$ROOT" && wif mark --stream "$TASK" -s closed 2>&1)"; then
    note "wif        : stream $TASK closed"
  else
    note "wif        : $(tr '\n' ' ' <<<"$wif_out")"
  fi
fi

# --- reaper (B4) ------------------------------------------------------------------
# We are inside the container: our own worktree, the task dir, the stream and
# the workspace are still here. A detached re-run waits for every agent in the
# container (this session included) to leave, then finishes the job.

if [ ${#deferred[@]} -gt 0 ] && [ "$DRY" != 1 ]; then
  log_dir="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-task"
  mkdir -p "$log_dir"
  log="$log_dir/$TASK.reap.log"
  reap_args=("$TASK" --root "$ROOT" --reap --wait "$WAIT")
  [ "$KEEP_BRANCHES" = 1 ] && reap_args+=(--keep-branches)
  [ "$KEEP_WORKSPACE" = 1 ] && reap_args+=(--keep-workspace)
  [ "$CLOSE_WORKSPACE" = 1 ] && reap_args+=(--close-workspace)
  [ "$NO_WIF" = 1 ] && reap_args+=(--no-wif)
  [ -n "$PARK" ] && reap_args+=(--park "$PARK")
  echo "=== $(date -u +%Y-%m-%dT%H:%M:%SZ) reaper spawned by pid $$ (cwd was $cwd_phys)" >>"$log"
  # Detach properly. A plain `( nohup … & )` leaves the forked subshell alive
  # holding our stdout/stderr, so a caller that pipes this script's output
  # (`herdr-task-done x 2>&1 | grep …`, as an agent does) blocks until the
  # reaper finishes -- measured. perl's double fork + setsid releases every
  # inherited descriptor; the `exec … &` form is the fallback without perl.
  if command -v perl >/dev/null 2>&1; then
    (cd "$ROOT" && REAP_LOG="$log" perl -MPOSIX -e '
      fork and exit 0; POSIX::setsid(); fork and exit 0;
      open(STDIN, "<", "/dev/null"); open(STDOUT, ">>", $ENV{REAP_LOG}); open(STDERR, ">>&", \*STDOUT);
      exec @ARGV' "$SELF" "${reap_args[@]}")
  else
    (cd "$ROOT" && exec nohup "$SELF" "${reap_args[@]}" >>"$log" 2>&1 </dev/null) &
  fi
  note "deferred   : $(for d in "${deferred[@]}"; do basename "$d"; done | tr '\n' ' ')-- own worktree, task dir, stream and workspace"
  note "reaper     : spawned; it waits for this session's agent to exit (log: $log)"
  note "next       : EXIT THIS SESSION. The rest is swept within ~10s of the last agent leaving."
elif [ ${#deferred[@]} -gt 0 ]; then
  note "would defer $(for d in "${deferred[@]}"; do basename "$d"; done | tr '\n' ' ')to a detached reaper (dry run)"
fi

# --- summary -----------------------------------------------------------------

if [ ${#KEPT_REASONS[@]} -gt 0 ]; then
  note "kept $kept:"
  for r in "${KEPT_REASONS[@]}"; do echo "    $r" >&2; done
fi
note "done -- $removed removed, $kept kept${deferred[0]:+, ${#deferred[@]} deferred}"
