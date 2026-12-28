#!/usr/bin/env bash
# Tests for bin/herdr-task-done.sh. Each case builds a throwaway scope root --
# bare "origin" repos, their clones, task containers of linked worktrees -- and
# runs the script against it with fake gh, herdr and wif first on PATH. The
# fakes answer from JSON state files the case writes, and record what the
# script asked them to do.
#
#   tests/herdr-task-done.test.sh             # every case
#   tests/herdr-task-done.test.sh t_<name>…   # just these
#
# Needs git >= 2.31, jq and bash >= 4. Nothing outside one mktemp dir is
# touched: git reads a private global config and HOME points into the dir.

# jq programs sit in single quotes on purpose: $x there is a jq variable.
# shellcheck disable=SC2016

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT="$HERE/../bin/herdr-task-done.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/herdr-task-done-test.XXXXXX")"
T="$(cd "$T" && pwd -P)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT

export HOME="$T/home" XDG_STATE_HOME="$T/state"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name "herdr-task-done test"
git config --global user.email test@example.invalid
git config --global init.defaultBranch main
git config --global commit.gpgsign false
git config --global tag.gpgsign false
git config --global advice.detachedHead false
# Origins are local bare repos reached through url.<path>.insteadOf, so the
# configured remote URL is not a local path. Submodules need file transport.
git config --global protocol.file.allow always
unset HERDR_SESSION HERDR_TASK_ROOT GIT_DIR GIT_WORK_TREE

# --- fakes -------------------------------------------------------------------

FAKE="$T/bin"
mkdir -p "$FAKE"

# gh: default branch, PRs by head branch, and PRs by commit, from $HTD_GH_STATE
# ({"prs": [{number, state, headRefName, headRefOid, commits: [sha…],
# baseRefName (default "main")}]}). A call whose arguments match the glob
# $HTD_GH_FAIL fails, as one with an expired token or no network would.
cat >"$FAKE/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state="${HTD_GH_STATE:?}"
# shellcheck disable=SC2053 # the right-hand side is a glob on purpose
if [ -n "${HTD_GH_FAIL:-}" ] && [[ "$*" == $HTD_GH_FAIL ]]; then
  echo "fake gh: failing: $*" >&2
  exit 1
fi
jqexpr=""
args=()
while [ $# -gt 0 ]; do
  case "$1" in
  --jq) jqexpr="$2" && shift 2 ;;
  *) args+=("$1") && shift ;;
  esac
done
set -- "${args[@]}"
out() { if [ -n "$jqexpr" ]; then jq -r "$jqexpr"; else cat; fi; }
case "$1 ${2:-}" in
"repo view") jq -n '{defaultBranchRef: {name: "main"}}' | out ;;
"pr list")
  head=""
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
    --head) head="$2" && shift 2 ;;
    --state | --json | -R | --limit) shift 2 ;;
    *) shift ;;
    esac
  done
  jq --arg h "$head" '[.prs[] | select(.headRefName == $h)
    | {number, state, headRefName, headRefOid, baseRefName: (.baseRefName // "main")}]' "$state" | out
  ;;
api\ *)
  if [[ "$2" =~ /commits/([0-9a-f]+)/pulls$ ]]; then
    jq --arg s "${BASH_REMATCH[1]}" '[.prs[]
      | select(.headRefOid == $s or any((.commits // [])[]; . == $s))
      | {number, state: (if .state == "OPEN" then "open" else "closed" end),
         merged_at: (if .state == "MERGED" then "2026-12-01T00:00:00Z" else null end),
         head: {sha: .headRefOid, ref: .headRefName}, base: {ref: (.baseRefName // "main")}}]' "$state" | out
  else
    echo '{"message": "Not Found"}'
    exit 1
  fi
  ;;
*)
  echo "fake gh: unsupported: $*" >&2
  exit 1
  ;;
esac
EOF

# herdr: agents, panes and workspaces from $HTD_HERDR_STATE; a workspace close
# is logged to $HTD_HERDR_LOG and drops the workspace from the state. A call
# whose arguments match the glob $HTD_HERDR_FAIL fails, as one to an
# unreachable session would. The running sessions are $HTD_HERDR_SESSIONS
# (default "test").
cat >"$FAKE/herdr" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state="${HTD_HERDR_STATE:?}"
while [ "${1:-}" = "--session" ]; do shift 2; done
# shellcheck disable=SC2053 # the right-hand side is a glob on purpose
if [ -n "${HTD_HERDR_FAIL:-}" ] && [[ "$*" == $HTD_HERDR_FAIL ]]; then
  echo "fake herdr: failing: $*" >&2
  exit 1
fi
case "${1:-} ${2:-}" in
"agent list") jq '{result: {agents: .agents}}' "$state" ;;
"workspace list") jq '{result: {workspaces: .workspaces}}' "$state" ;;
"pane list")
  ws=""
  [ "${3:-}" = "--workspace" ] && ws="$4"
  jq --arg w "$ws" '{result: {panes: [.panes[] | select($w == "" or .workspace_id == $w)]}}' "$state"
  ;;
"workspace close")
  echo "workspace close $3" >>"${HTD_HERDR_LOG:?}"
  jq --arg w "$3" '.workspaces |= map(select(.workspace_id != $w))
    | .panes |= map(select(.workspace_id != $w)) | .agents |= map(select(.workspace_id != $w))' \
    "$state" >"$state.tmp" && mv "$state.tmp" "$state"
  ;;
"session list") printf 'NAME STATUS\n' && printf '%s running\n' ${HTD_HERDR_SESSIONS:-test} ;;
*)
  echo "fake herdr: unsupported: $*" >&2
  exit 1
  ;;
esac
EOF

cat >"$FAKE/wif" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"${HTD_WIF_LOG:?}"
EOF

chmod +x "$FAKE"/*
export PATH="$FAKE:$PATH"

# --- fixtures ----------------------------------------------------------------

# [<row>]: a fresh scope root for the calling case (and table row): $C holds
# origins/ and the state files, $ROOT is the scope root with .worktrees-herdr/
# under it.
new_case() {
  CASE="${FUNCNAME[1]}${1:+-$1}"
  C="$T/$CASE"
  ROOT="$C/root"
  mkdir -p "$C/origins" "$ROOT/.worktrees-herdr"
  export HTD_GH_STATE="$C/gh.json" HTD_HERDR_STATE="$C/herdr.json"
  export HTD_HERDR_LOG="$C/herdr.log" HTD_WIF_LOG="$C/wif.log"
  echo '{"prs": []}' >"$HTD_GH_STATE"
  echo '{"workspaces": [], "panes": [], "agents": []}' >"$HTD_HERDR_STATE"
  : >"$HTD_HERDR_LOG"
  : >"$HTD_WIF_LOG"
}

origin_url() { echo "https://example.invalid/$CASE/$1.git"; }

# <name>: a bare origin, and its clone at $ROOT/<name> with one commit on main.
mk_repo() {
  git init -q --bare "$C/origins/$1.git"
  git config --global "url.$C/origins/$1.git.insteadOf" "$(origin_url "$1")"
  git clone -q "$(origin_url "$1")" "$ROOT/$1" 2>/dev/null
  git -C "$ROOT/$1" commit -q --allow-empty -m base
  git -C "$ROOT/$1" push -q origin main
}

# <task> <repo> <branch> [<dir>]: a linked worktree of <repo> on a new branch
# from origin/main, at .worktrees-herdr/<task>/<dir>. Prints its path.
mk_wt() {
  local d="$ROOT/.worktrees-herdr/$1/${4:-$2}"
  mkdir -p "$ROOT/.worktrees-herdr/$1"
  git -C "$ROOT/$2" worktree add -q -b "$3" "$d" origin/main 2>/dev/null
  echo "$d"
}

# <dir> <word>: commit a new file in <dir>. Prints the new HEAD.
commit_in() {
  echo "$2" >"$1/file-$2"
  git -C "$1" add -A
  git -C "$1" commit -qm "$2"
  git -C "$1" rev-parse HEAD
}

# <dir> <sha>: delete the loose object <sha> from <dir>'s repo, as a corrupt
# object store would. A fetch still succeeds; walking history through it fails.
lose_object() {
  rm -f "$(git -C "$1" rev-parse --path-format=absolute --git-path objects)/${2:0:2}/${2:2}"
}

# <tool>…: a $PATH on which none of these tools is found. Each dir that holds
# one is replaced by a dir of links to everything else it holds.
path_without() {
  local d t f s out=""
  local -a dirs=()
  IFS=: read -r -a dirs <<<"$PATH"
  for d in "${dirs[@]}"; do
    for t in "$@"; do
      [ -e "$d/$t" ] || continue
      s="$T/path-without/$(IFS=,; echo "$*")$d"
      if [ ! -d "$s" ]; then
        mkdir -p "$s"
        for f in "$d"/*; do
          case " $* " in *" ${f##*/} "*) continue ;; esac
          ln -s "$f" "$s/"
        done
      fi
      d="$s"
      break
    done
    out="${out:+$out:}$d"
  done
  echo "$out"
}

jq_state() {
  local f="$1"
  shift
  jq "$@" "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}

# <number> <OPEN|MERGED|CLOSED> <head branch> <head sha> [<commit sha>…]
pr() {
  local commits
  commits="$(printf '%s\n' "${@:5}" | jq -R . | jq -sc 'map(select(length > 0))')"
  jq_state "$HTD_GH_STATE" --argjson n "$1" --arg s "$2" --arg b "$3" --arg h "$4" --argjson c "$commits" \
    '.prs += [{number: $n, state: $s, headRefName: $b, headRefOid: $h, commits: $c}]'
}

# <number> <base branch>: PR <number> targets <base>, not main.
pr_base() {
  jq_state "$HTD_GH_STATE" --argjson n "$1" --arg b "$2" '.prs |= map(if .number == $n then .baseRefName = $b else . end)'
}

# <id> <label>
ws() {
  jq_state "$HTD_HERDR_STATE" --arg i "$1" --arg l "$2" '.workspaces += [{workspace_id: $i, label: $l}]'
}

# <workspace id> <pane id> <cwd> [<agent status>]: a pane; with a status other
# than "unknown", an agent in it too.
pane() {
  jq_state "$HTD_HERDR_STATE" --arg w "$1" --arg p "$2" --arg c "$3" --arg s "${4:-unknown}" \
    '.panes += [{workspace_id: $w, pane_id: $p, cwd: $c, agent_status: $s}]
     | if $s == "unknown" then . else .agents += [{workspace_id: $w, pane_id: $p, cwd: $c,
         agent_status: $s, agent: "claude", terminal_title_stripped: "test agent"}] end'
}

# Run the script from <dir> (default: outside the scope root). Sets OUT and RC.
# HERDR_SESSION is "test" unless $HTD_SESSION says otherwise (empty: the
# script has to find the session itself).
htd_in() {
  local dir="$1"
  shift
  set +e
  OUT="$(cd "$dir" && env HERDR_SESSION="${HTD_SESSION-test}" "$SCRIPT" "$@" --root "$ROOT" 2>&1)"
  RC=$?
  set -e
}
htd() { htd_in "$C" "$@"; }

# --- assertions ----------------------------------------------------------------

fail() {
  echo "  FAIL ($CASE): $*"
  # shellcheck disable=SC2001 # indent every line of the captured output
  sed 's/^/    | /' <<<"$OUT"
  return 1
}
has() { grep -qF -- "$1" <<<"$OUT" || fail "output lacks: $1"; }
lacks() { ! grep -qF -- "$1" <<<"$OUT" || fail "output has: $1"; }
gone() { [ ! -e "$1" ] || fail "still exists: $1"; }
present() { [ -e "$1" ] || fail "missing: $1"; }
rc_is() { [ "$RC" = "$1" ] || fail "exit $RC, want $1"; }
closed() { grep -qxF "workspace close $1" "$HTD_HERDR_LOG" || fail "workspace $1 not closed"; }
not_closed() { ! grep -qxF "workspace close $1" "$HTD_HERDR_LOG" || fail "workspace $1 closed"; }
branch_gone() { ! git -C "$ROOT/$1" rev-parse --verify --quiet "refs/heads/$2" >/dev/null || fail "branch $2 still in $1"; }

# --- cases: the rules that already held ----------------------------------------

t_level_worktree_closes_everything() {
  new_case
  mk_repo r
  local wt
  wt="$(mk_wt t1 r t1)"
  ws w1 t1
  pane w1 w1:p1 "$ROOT/.worktrees-herdr/t1"
  htd t1
  rc_is 0
  gone "$wt"
  gone "$ROOT/.worktrees-herdr/t1"
  branch_gone r t1
  closed w1
  grep -qF -- "mark --stream t1 -s closed" "$HTD_WIF_LOG" || fail "wif stream not closed"
}

t_dry_run_changes_nothing() {
  new_case
  mk_repo r
  local wt detached
  wt="$(mk_wt t1 r t1)"
  detached="$(mk_wt t1 r t1-detached d)"
  git -C "$detached" checkout -q --detach
  ws w1 t1
  htd t1 --dry-run
  rc_is 0
  present "$wt"
  present "$detached"
  has "would remove worktree r and delete branch 't1'"
  has "would remove worktree d (detached HEAD; no branch to delete)"
  not_closed w1
}

# An untracked file is uncommitted work, whatever status config would hide
# it. Each row: what holds the file, and whether status hides untracked files.
t_dirty_worktree_kept() {
  local row wt
  for row in worktree worktree-untracked-hidden clone-untracked-hidden; do
    new_case "$row"
    mk_repo r
    case "$row" in
    clone-*) wt="$(mk_clone t1 r r)" ;;
    *) wt="$(mk_wt t1 r t1)" ;;
    esac
    [ "$row" = worktree ] || git -C "$wt" config status.showUntrackedFiles no
    echo x >"$wt/scratch"
    htd t1
    present "$wt/scratch"
    has "r: "
    has "uncommitted changes: 1 path(s), e.g. scratch"
  done
}

t_open_pr_kept() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  git -C "$wt" push -q origin t1
  pr 5 OPEN t1 "$sha"
  # A gh that fails cannot show there is no open PR; being pushed does not
  # make the branch removable then.
  HTD_GH_FAIL='*' htd t1
  present "$wt"
  has "r: gh failed -- cannot check open PRs"
  # Nor can a gh that is not there.
  PATH="$(path_without gh)" htd t1
  present "$wt"
  has "r: gh not on PATH -- cannot check open PRs"
  htd t1
  present "$wt"
  has "open PR #5 still has this branch as head"
}

t_merged_pr_at_head_removed() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  pr 6 MERGED t1 "$sha"
  htd t1
  gone "$wt"
  branch_gone r t1
}

t_pushed_branch_removed() {
  new_case
  mk_repo r
  local wt
  wt="$(mk_wt t1 r t1)"
  commit_in "$wt" one >/dev/null
  git -C "$wt" push -q origin t1
  htd t1
  gone "$wt"
  has "(pushed); removable"
}

t_unpushed_commits_kept() {
  new_case
  mk_repo r
  local wt
  wt="$(mk_wt t1 r t1)"
  commit_in "$wt" one >/dev/null
  htd t1
  present "$wt"
  has "1 commit(s) ahead of origin/main with no MERGED PR at this head"
}

t_live_agent_worktree_kept() {
  new_case
  mk_repo r
  local wt
  wt="$(mk_wt t1 r t1)"
  ws w1 t1
  pane w1 w1:p2 "$wt" idle
  # An unreadable agent list cannot show that no agent is working there.
  HTD_HERDR_FAIL='agent list' htd t1
  present "$wt"
  has "r: cannot read the herdr agent list"
  not_closed w1
  # Nor can one that several running sessions leave unchosen.
  HTD_SESSION='' HTD_HERDR_SESSIONS='test other' htd t1
  present "$wt"
  has "r: cannot read the herdr agent list"
  # Nor one whose session cannot be found because the session list fails.
  HTD_SESSION='' HTD_HERDR_FAIL='session list' htd t1
  present "$wt"
  has "r: cannot read the herdr agent list"
  # Nor one with no jq to read it. The fake gh needs jq too, so gh goes.
  PATH="$(path_without jq gh)" htd t1
  present "$wt"
  has "r: cannot read the herdr agent list"
  htd t1
  present "$wt"
  has "live agent in this worktree: w1:p2 (idle, test agent)"
  not_closed w1
}

# <repo> <sub>: repo r gains submodule sub at lib/sub, pushed to main.
add_submodule() {
  git -C "$ROOT/$1" submodule add -q "$(origin_url "$2")" "lib/$2" 2>/dev/null
  git -C "$ROOT/$1" commit -qm "add $2"
  git -C "$ROOT/$1" push -q origin main
}

t_uninitialised_submodules_removed() {
  new_case
  mk_repo sub
  mk_repo r
  add_submodule r sub
  local wt
  wt="$(mk_wt t1 r t1)"
  htd t1
  rc_is 0
  gone "$wt"
}

# --- cases: gaps found closing out .worktrees-herdr on 2026-12-02 ---------------

# "Pushed" means on a remote now, and a remote that is not just another local
# copy. Each row pushes the branch somewhere that no longer counts. clone-*
# rows hold the commit in a standalone clone instead.
t_not_pushed_now_kept() {
  local row wt sha
  for row in deleted-on-origin deleted-on-second-remote local-path-remote local-path-origin \
    origin-unreachable narrowed-fetch-refspec skip-fetch-all clone-unconfigured-remote \
    clone-unreadable-history; do
    new_case "$row"
    mk_repo r
    case "$row" in
    clone-*) wt="$(mk_clone t1 r)" ;;
    *) wt="$(mk_wt t1 r t1)" ;;
    esac
    sha="$(commit_in "$wt" one)"
    case "$row" in
    clone-unreadable-history)
      # Nothing can walk past the lost commit to show it is on a remote.
      commit_in "$wt" two >/dev/null
      lose_object "$wt" "$sha"
      ;;
    deleted-on-origin | narrowed-fetch-refspec)
      # Deleted on the remote; the clone's origin/t1 is now a stale tracking ref.
      git -C "$wt" push -q origin t1
      # A fetch refspec that maps main only: prune never looks at origin/t1.
      [ "$row" = deleted-on-origin ] ||
        git -C "$wt" config remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main'
      git -C "$C/origins/r.git" update-ref -d refs/heads/t1
      ;;
    deleted-on-second-remote | skip-fetch-all)
      git init -q --bare "$C/origins/fork.git"
      git config --global "url.$C/origins/fork.git.insteadOf" "$(origin_url fork)"
      git -C "$wt" remote add fork "$(origin_url fork)"
      git -C "$wt" push -q fork t1
      # fetch --all passes over this remote, so fork/t1 is never pruned.
      [ "$row" != skip-fetch-all ] || git -C "$wt" config remote.fork.skipFetchAll true
      git -C "$C/origins/fork.git" update-ref -d refs/heads/t1
      ;;
    clone-unconfigured-remote)
      # Left behind by a remote whose config was removed: nothing fetches it.
      git -C "$wt" update-ref refs/remotes/old/main HEAD
      ;;
    local-path-remote)
      git init -q --bare "$C/copy.git"
      git -C "$wt" remote add copy "$C/copy.git"
      git -C "$wt" push -q copy t1
      ;;
    local-path-origin)
      git -C "$wt" remote set-url origin "$C/origins/r.git"
      git -C "$wt" push -q origin t1
      ;;
    origin-unreachable)
      # origin/t1 is left behind, but nothing can say it is still there.
      git -C "$wt" push -q origin t1
      mv "$C/origins/r.git" "$C/origins/r.git.gone"
      ;;
    esac
    htd t1
    present "$wt"
    case "$row" in
    clone-unreadable-history) has "r-clone: standalone clone kept -- cannot list its commits" ;;
    clone-*) has "r-clone: standalone clone kept -- commits on no remote ref" ;;
    *)
      lacks "(pushed)"
      has "no MERGED PR at this head"
      ;;
    esac
    [ "$row" != origin-unreachable ] || has "(fetch failed, so remote branches were not checked)"
  done
}

t_merged_under_another_branch_name_removed() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r local-name)"
  sha="$(commit_in "$wt" one)"
  pr 7 MERGED their-name "$sha"
  htd t1
  gone "$wt"
  has "merged PR #7 (at its head)"
}

t_inside_a_merged_pr_removed() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  pr 8 MERGED other 0123456789abcdef0123456789abcdef01234567 "$sha"
  htd t1
  gone "$wt"
  has "merged PR #8 (HEAD inside it)"
}

# A PR merged into a stacked or feature branch has not reached the default
# branch, whichever way it is found. Each row: how the PR holds HEAD.
t_merged_into_another_base_kept() {
  local row wt sha
  for row in branch-name commit-at-head commit-inside; do
    new_case "$row"
    mk_repo r
    wt="$(mk_wt t1 r t1)"
    sha="$(commit_in "$wt" one)"
    case "$row" in
    branch-name) pr 6 MERGED t1 "$sha" ;;
    commit-at-head) pr 6 MERGED other "$sha" ;;
    commit-inside) pr 6 MERGED other 0123456789abcdef0123456789abcdef01234567 "$sha" ;;
    esac
    pr_base 6 stack
    htd t1
    present "$wt"
    lacks "removable"
    has "no MERGED PR at this head"
  done
}

t_open_pr_under_another_name_does_not_lift() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  pr 9 OPEN other "$sha"
  htd t1
  present "$wt"
  has "no MERGED PR at this head"
}

t_refused_removal_keeps_going() {
  new_case
  mk_repo r
  local a b cl
  a="$(mk_wt t1 r a-locked a)"
  b="$(mk_wt t1 r b-level b)"
  git -C "$ROOT/r" worktree lock "$a"
  # A clone rm -rf cannot finish: an ignored cache with a read-only dir.
  cl="$(mk_clone t1 r a-clone)"
  echo cache/ >>"$cl/.git/info/exclude"
  mkdir -p "$cl/cache/ro"
  echo x >"$cl/cache/ro/f"
  chmod 0555 "$cl/cache/ro"
  htd t1
  rc_is 0
  present "$a"
  gone "$b"
  has "a: git refused to remove it"
  has "a-clone: could not delete the clone"
  chmod -R u+w "$cl"
}

# Each row: what the branch did with its initialised submodule. One that
# git-rm's it leaves the git dir under modules, its core.worktree naming the
# deleted path; that must not stop the check.
t_pristine_submodules_removed() {
  local row wt
  for row in initialised dropped-by-branch; do
    new_case "$row"
    mk_repo sub
    mk_repo r
    add_submodule r sub
    wt="$(mk_wt t1 r t1)"
    git -C "$wt" submodule update -q --init 2>/dev/null
    if [ "$row" = dropped-by-branch ]; then
      git -C "$wt" rm -q lib/sub
      git -C "$wt" commit -qm "drop sub"
      git -C "$wt" push -q origin t1
    fi
    htd t1 --dry-run
    has "would remove worktree r"
    has "submodules clean"
    htd t1
    rc_is 0
    gone "$wt"
  done
}

# Removing the worktree (or deleting a clone) deletes its submodule git dirs
# whole, so each row puts work no remote has somewhere in one, with the
# submodule's HEAD still at the recorded commit and its tree clean. The
# superproject branch is pushed where the row moves the recorded commit.
# clone-* rows hold the submodule in a standalone clone instead.
t_submodule_holding_work_kept() {
  local row wt sm s sha
  for row in stash local-branch deinit deinit-named-objects branch-drops-submodule local-tag \
    stale-tracking-ref unconfigured-remote-ref unreadable-history clone-stash clone-orphaned-modules \
    clone-embedded-git-dir; do
    new_case "$row"
    # Named lib/objects, its git dir is modules/lib/objects: an object store's name.
    s=sub
    [ "$row" != deinit-named-objects ] || s=objects
    mk_repo "$s"
    mk_repo r
    add_submodule r "$s"
    case "$row" in
    clone-*) wt="$(mk_clone t1 r)" ;;
    *) wt="$(mk_wt t1 r t1)" ;;
    esac
    sm="$wt/lib/$s"
    git -C "$wt" submodule update -q --init 2>/dev/null
    case "$row" in
    stash | clone-stash)
      echo wip >"$sm/wip"
      git -C "$sm" stash push -q -u -m wip
      ;;
    local-branch | deinit | deinit-named-objects | branch-drops-submodule | unreadable-history | \
      clone-orphaned-modules | clone-embedded-git-dir)
      if [ "$row" = clone-embedded-git-dir ]; then
        # `submodule add` of a path that already holds a clone keeps its git
        # dir there, not under modules.
        sm="$wt/lib/emb"
        git clone -q "$(origin_url "$s")" "$sm" 2>/dev/null
        git -C "$wt" submodule add -q "$(origin_url "$s")" lib/emb 2>/dev/null
        git -C "$wt" commit -qm "add emb"
        git -C "$wt" push -q origin main
        [ -d "$sm/.git" ] || fail "lib/emb has no embedded git dir"
      fi
      git -C "$sm" checkout -q -b local
      sha="$(commit_in "$sm" local)"
      if [ "$row" = unreadable-history ]; then
        # Nothing can walk past the lost commit to show it is on a remote.
        commit_in "$sm" two >/dev/null
        lose_object "$sm" "$sha"
      fi
      git -C "$sm" checkout -q -
      case "$row" in
      local-branch | unreadable-history | clone-embedded-git-dir) ;;
      branch-drops-submodule)
        # git rm deletes the work tree; the git dir stays under modules,
        # its core.worktree naming the deleted path.
        git -C "$wt" rm -q "lib/$s"
        git -C "$wt" commit -qm "drop $s"
        git -C "$wt" push -q origin t1
        ;;
      *) git -C "$wt" submodule deinit -q -f "lib/$s" ;;
      esac
      if [ "$row" = clone-orphaned-modules ]; then
        # The superproject drops the submodule and the clone follows: its
        # checkout has no submodule left, but .git/modules still holds one.
        git -C "$ROOT/r" rm -q lib/sub
        git -C "$ROOT/r" commit -qm "drop sub"
        git -C "$ROOT/r" push -q origin main
        git -C "$wt" pull -q 2>/dev/null
      fi
      ;;
    local-tag | stale-tracking-ref | unconfigured-remote-ref)
      commit_in "$sm" moved >/dev/null
      if [ "$row" = local-tag ]; then
        git -C "$sm" tag v-local
      elif [ "$row" = stale-tracking-ref ]; then
        git -C "$sm" push -q origin HEAD:refs/heads/feat
        git -C "$C/origins/sub.git" update-ref -d refs/heads/feat
      else
        # Left behind by a remote whose config was removed: nothing fetches it.
        git -C "$sm" update-ref refs/remotes/old/feat HEAD
      fi
      git -C "$wt" commit -qam "move sub"
      git -C "$wt" push -q origin t1
      ;;
    esac
    htd t1
    present "$wt"
    case "$row" in
    clone-*) has "r-clone: standalone clone kept -- submodules not pristine" ;;
    *) has "r: submodules not pristine" ;;
    esac
  done
}

# <task> <repo> [<dir>] [<url>]: a full clone of <repo> in the task dir.
mk_clone() {
  local d="$ROOT/.worktrees-herdr/$1/${3:-$2-clone}"
  mkdir -p "$ROOT/.worktrees-herdr/$1"
  git clone -q "${4:-$(origin_url "$2")}" "$d" 2>/dev/null
  echo "$d"
}

t_disposable_clone_deleted() {
  new_case
  mk_repo r
  local cl
  cl="$(mk_clone t1 r)"
  htd t1 --dry-run
  present "$cl"
  has "would delete standalone clone r-clone"
  htd t1
  rc_is 0
  gone "$cl"
  gone "$ROOT/.worktrees-herdr/t1"
}

t_clone_with_unpushed_commit_kept_and_worktree_beside_it_goes() {
  new_case
  mk_repo r
  local cl wt
  cl="$(mk_clone t1 r a-clone)"
  commit_in "$cl" local >/dev/null
  wt="$(mk_wt t1 r t1 b-wt)"
  # Forcing past the blockers it has just listed, a dry run must not claim
  # the clone loses nothing.
  htd t1 --force --dry-run
  has "would delete standalone clone a-clone"
  lacks "nothing in it is missing"
  htd t1
  rc_is 0
  present "$cl"
  gone "$wt"
  has "a-clone: standalone clone kept -- commits on no remote ref"
}

t_clone_with_stash_kept() {
  new_case
  mk_repo r
  local cl
  cl="$(mk_clone t1 r)"
  echo wip >"$cl/wip"
  git -C "$cl" stash push -q -u -m wip
  htd t1
  present "$cl"
  has "commits on no remote ref"
}

t_clone_with_live_agent_kept() {
  new_case
  mk_repo r
  local cl
  cl="$(mk_clone t1 r)"
  ws w1 t1
  pane w1 w1:p2 "$cl" idle
  # An unreadable agent list cannot show that no agent is working there.
  HTD_HERDR_FAIL='agent list' htd t1
  present "$cl"
  has "r-clone: standalone clone kept -- cannot read the herdr agent list"
  htd t1
  present "$cl"
  has "r-clone: standalone clone kept -- live agent in this clone: w1:p2 (idle, test agent)"
  not_closed w1
}

t_clone_with_local_tag_kept() {
  new_case
  mk_repo r
  local cl
  cl="$(mk_clone t1 r)"
  git -C "$cl" tag v-local
  htd t1
  present "$cl"
  has "local-only tags: v-local"
}

t_clone_with_its_own_worktree_kept() {
  new_case
  mk_repo r
  local cl
  cl="$(mk_clone t1 r)"
  git -C "$cl" worktree add -q "$C/elsewhere" -b elsewhere 2>/dev/null
  htd t1
  present "$cl"
  has "has linked worktrees of its own"
}

t_clone_holding_an_open_pr_branch_kept() {
  new_case
  mk_repo r
  local cl sha
  cl="$(mk_clone t1 r)"
  git -C "$cl" checkout -q -b feature
  sha="$(commit_in "$cl" one)"
  git -C "$cl" push -q origin feature
  pr 11 OPEN feature "$sha"
  pr 3 MERGED old-work 89abcdef0123456789abcdef0123456789abcdef
  HTD_GH_FAIL='*' htd t1
  present "$cl"
  has "r-clone: standalone clone kept -- gh failed -- cannot check open PRs"
  PATH="$(path_without gh)" htd t1
  present "$cl"
  has "r-clone: standalone clone kept -- gh not on PATH -- cannot check open PRs"
  htd t1
  present "$cl"
  has "open PR #11 has its branch feature as head"
}

t_clone_whose_remote_is_unreachable_kept() {
  new_case
  mk_repo r
  local cl
  cl="$(mk_clone t1 r)"
  mv "$C/origins/r.git" "$C/origins/r.git.gone"
  htd t1
  present "$cl"
  has "r-clone: standalone clone kept -- fetch failed -- cannot judge"
}

t_clone_of_a_local_path_kept() {
  new_case
  mk_repo r
  local cl
  cl="$(mk_clone t1 r r-clone "$C/origins/r.git")"
  htd t1
  present "$cl"
  has "a remote is a local path"
}

# A plain directory in the task dir resolves to whatever repo encloses it.
# That repo's state says nothing about the directory, so it is never deleted,
# --force included. Each row: <setup>; the run's extra arguments.
t_plain_dir_in_the_task_dir_left_alone() {
  local row notes
  for row in repo-root repo-root-force git-dir-exported; do
    new_case "$row"
    notes="$ROOT/.worktrees-herdr/t1/notes"
    mkdir -p "$notes"
    echo keep >"$notes/only-copy.md"
    case "$row" in
    repo-root | repo-root-force)
      # The scope root is itself a repo that ignores everything under it.
      git init -q "$ROOT"
      echo '*' >"$ROOT/.git/info/exclude"
      ;;
    git-dir-exported)
      # The caller's environment names some other repo's git dir.
      git init -q "$C/other"
      echo '*' >"$C/other/.git/info/exclude"
      ;;
    esac
    case "$row" in
    *-force) htd t1 --force ;;
    git-dir-exported) GIT_DIR="$C/other/.git" htd t1 ;;
    *) htd t1 ;;
    esac
    present "$notes/only-copy.md"
    has "notes: not a git worktree -- left alone"
  done
}

t_task_dir_kept_under_an_agent_at_its_root() {
  new_case
  mk_repo r
  local wt
  wt="$(mk_wt t1 r t1)"
  ws w1 t1
  pane w1 w1:p1 "$ROOT/.worktrees-herdr/t1" idle
  htd t1
  rc_is 0
  gone "$wt"
  present "$ROOT/.worktrees-herdr/t1"
  has "task dir kept -- agent(s) have their cwd in it"
  not_closed w1
  # With nothing else left to keep it, an unreadable agent list keeps the
  # task dir and the workspace, and the reaper waits on it.
  HTD_HERDR_FAIL='agent list' htd t1
  rc_is 0
  present "$ROOT/.worktrees-herdr/t1"
  has "task dir kept -- cannot read the herdr agent list"
  has "workspace kept -- cannot read the herdr agent list"
  not_closed w1
  HTD_HERDR_FAIL='agent list' htd t1 --reap --wait 0
  rc_is 1
  has "reap: gave up after 0s"
  present "$ROOT/.worktrees-herdr/t1"
  not_closed w1
  ! grep -qF -- "mark --stream t1" "$HTD_WIF_LOG" || fail "wif stream closed under a live agent"
}

t_inside_run_at_the_root_defers_the_task_dir() {
  new_case
  mk_repo r
  mk_wt t1 r t1 >/dev/null
  pane w1 w1:p1 "$ROOT/.worktrees-herdr/t1" working
  htd_in "$ROOT/.worktrees-herdr/t1" t1 --dry-run
  rc_is 0
  has "would defer t1 to a detached reaper"
}

t_workspace_with_a_pane_outside_the_task_kept() {
  new_case
  mk_repo r
  local wt
  wt="$(mk_wt t1 r t1)"
  ws w1 t1
  pane w1 w1:p1 "$ROOT/.worktrees-herdr/t1"
  # An unreadable pane list cannot show that no pane is outside.
  HTD_HERDR_FAIL='pane list --workspace*' htd t1
  gone "$wt"
  not_closed w1
  has "workspace w1 kept -- could not read its panes"
  pane w1 w1:p2 "$ROOT/.worktrees-herdr/other/r" idle
  htd t1
  not_closed w1
  has "workspace w1 kept -- it has pane(s) outside the task dir: w1:p2"
  htd t1 --workspace-only --force
  not_closed w1
}

t_starred_and_renamed_workspaces_closed() {
  new_case
  mk_repo r
  mk_wt t1 r t1 >/dev/null
  ws w1 "*t1"
  pane w1 w1:p1 "$ROOT/.worktrees-herdr/t1"
  ws w2 renamed
  pane w2 w2:p1 "$ROOT/.worktrees-herdr/t1"
  pane w2 w2:p2 "$ROOT/.worktrees-herdr/t1/r"
  ws w3 elsewhere
  pane w3 w3:p1 "$ROOT/r"
  htd t1
  closed w1
  closed w2
  not_closed w3
}

# The workspace is the way back into whatever the task dir still holds. Each
# row: what is kept.
t_workspace_kept_while_anything_is_kept() {
  local row wt keep
  for row in dirty-worktree leftover-file hand-edited-envrc; do
    new_case "$row"
    mk_repo r
    wt="$(mk_wt t1 r t1)"
    case "$row" in
    dirty-worktree)
      keep="$wt"
      echo x >"$wt/scratch"
      ;;
    leftover-file)
      keep="$ROOT/.worktrees-herdr/t1/notes.md"
      echo notes >"$keep"
      ;;
    hand-edited-envrc)
      keep="$ROOT/.worktrees-herdr/t1/.envrc"
      echo 'export TASK_SECRET=1' >"$keep"
      ;;
    esac
    ws w1 t1
    pane w1 w1:p1 "$ROOT/.worktrees-herdr/t1"
    htd t1
    not_closed w1
    has "workspace kept -- 1 kept item(s) in the task dir"
    htd t1 --close-workspace
    present "$keep"
    closed w1
  done
}

t_all_skips_listed_tasks_and_workspaces() {
  new_case
  mk_repo r
  local t
  for t in a b c d; do mk_wt "$t" r "$t" >/dev/null; done
  # A workspace named in --except protects every container it has a pane in.
  # Its label may hold a space; the space after a comma is not part of it.
  ws w9 "*the code"
  pane w9 w9:p1 "$ROOT/r"
  pane w9 w9:p2 "$ROOT/.worktrees-herdr/c" idle
  htd --all --except "b, the code" --dry-run
  rc_is 0
  has "=== a"
  has "=== d"
  has "skip b (--except)"
  has "skip c (--except)"
  present "$ROOT/.worktrees-herdr/a/r"
  # The sweep finds the session once and hands it to every child: a child
  # left to find it again is blind once a second session has started.
  HTD_SESSION='' htd --all --except "b, the code" --dry-run
  rc_is 0
  [ "$(grep -c '(auto-detected)' <<<"$OUT")" = 1 ] || fail "session resolved more than once"
  htd --all --except "b, the code"
  rc_is 0
  gone "$ROOT/.worktrees-herdr/a"
  gone "$ROOT/.worktrees-herdr/d"
  present "$ROOT/.worktrees-herdr/b/r"
  present "$ROOT/.worktrees-herdr/c/r"
}

t_all_refuses_per_task_flags() {
  new_case
  mk_repo r
  mk_wt a r a >/dev/null
  htd --all --force
  rc_is 1
  has "--all refuses --force"
  htd --all --approve "evidence"
  rc_is 1
  htd a --except b
  rc_is 1
  has "--except needs --all"
  # Without herdr no child sees a live agent and no label resolves.
  HTD_HERDR_FAIL='*' htd --all --except code
  rc_is 1
  has "--all needs a reachable herdr session"
  # An --except that cannot be resolved protects nothing it names.
  ws w9 code
  HTD_HERDR_FAIL='workspace list' htd --all --except code
  rc_is 1
  has "--except: cannot read the herdr workspace list"
  HTD_HERDR_FAIL='pane list' htd --all --except code
  rc_is 1
  has "--except: cannot read the herdr pane list"
  htd --all --except a,nosuch
  rc_is 1
  has "--except: 'nosuch' names no container"
  present "$ROOT/.worktrees-herdr/a/r"
}

# --- cases: --park ---------------------------------------------------------------

# <dir>: a park record dir holding AGENTS.md.
mk_park() { mkdir -p "$1" && echo "# park record" >"$1/AGENTS.md"; }

# An open PR whose head is the worktree HEAD no longer keeps it under --park;
# the wif stream is marked parked. A different head still keeps it; without
# --park the same PR keeps it as before.
t_park_open_pr_at_head_removed() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  git -C "$wt" push -q origin t1
  pr 5 OPEN t1 "$sha"
  mk_park "$C/park"
  htd t1 --park "$C/park"
  rc_is 0
  gone "$wt"
  gone "$ROOT/.worktrees-herdr/t1"
  grep -qF -- "mark --stream t1 -s parked --backing park:$C/park" "$HTD_WIF_LOG" || fail "wif stream not parked"
  has "wif        : stream t1 parked"
}

t_park_open_pr_head_differs_kept() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  git -C "$wt" push -q origin t1
  pr 5 OPEN t1 0123456789abcdef0123456789abcdef01234567
  mk_park "$C/park"
  htd t1 --park "$C/park"
  present "$wt"
  has "open PR #5 head 0123456 differs from local HEAD ${sha:0:7}"
  ! grep -qF -- "-s parked" "$HTD_WIF_LOG" || fail "wif stream parked with work kept"
}

t_park_absent_open_pr_still_kept() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  git -C "$wt" push -q origin t1
  pr 5 OPEN t1 "$sha"
  htd t1
  present "$wt"
  has "open PR #5 still has this branch as head"
}

t_park_refuses_bad_dir() {
  new_case
  mk_repo r
  mk_wt t1 r t1 >/dev/null
  htd t1 --park relative/dir
  rc_is 1
  has "--park needs an absolute path"
  mkdir -p "$C/empty"
  htd t1 --park "$C/empty"
  rc_is 1
  has "has no AGENTS.md"
  mk_park "$C/park"
  htd --all --park "$C/park"
  rc_is 1
  has "--all refuses --park"
}

t_park_dry_run_prints_would_mark() {
  new_case
  mk_repo r
  local wt sha
  wt="$(mk_wt t1 r t1)"
  sha="$(commit_in "$wt" one)"
  git -C "$wt" push -q origin t1
  pr 5 OPEN t1 "$sha"
  mk_park "$C/park"
  htd t1 --park "$C/park" --dry-run
  rc_is 0
  present "$wt"
  has "would mark wif stream t1 parked (park:$C/park)"
  [ ! -s "$HTD_WIF_LOG" ] || fail "wif called in a dry run"
}

t_park_clone_open_pr_at_head() {
  new_case
  mk_repo r
  local cl sha
  cl="$(mk_clone t1 r)"
  git -C "$cl" checkout -q -b feature
  sha="$(commit_in "$cl" one)"
  git -C "$cl" push -q origin feature
  pr 11 OPEN feature "$sha"
  mk_park "$C/park"
  htd t1 --park "$C/park"
  rc_is 0
  gone "$cl"
  pr 12 OPEN feature 0123456789abcdef0123456789abcdef01234567
  # a second, different open PR on the same branch keeps it
  cl="$(mk_clone t2 r)"
  git -C "$cl" checkout -q -b feature
  commit_in "$cl" two >/dev/null
  git -C "$cl" push -q -f origin feature
  htd t2 --park "$C/park"
  present "$cl"
  has "open PR #"
  has "differs from local HEAD"
}

# --- runner --------------------------------------------------------------------

if [ $# -gt 0 ]; then
  cases=("$@")
else
  mapfile -t cases < <(declare -F | awk '$3 ~ /^t_/ {print $3}')
fi
passed=0
failed=()
for t in "${cases[@]}"; do
  set +e
  ("$t") >"$T/$t.log" 2>&1
  rc=$?
  set -e
  if [ "$rc" = 0 ]; then
    passed=$((passed + 1))
    echo "ok   $t"
  else
    failed+=("$t")
    echo "FAIL $t"
    sed 's/^/     /' "$T/$t.log"
  fi
done
echo "${passed} passed, ${#failed[@]} failed"
[ ${#failed[@]} -eq 0 ]
