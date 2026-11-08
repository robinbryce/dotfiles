#!/usr/bin/env bash
# herdr-task-refresh — fast-forward every repo worktree in a herdr-task
# container to its default branch (see herdr-task.sh, docs/README-herdr.md).
#
#   herdr-task-refresh [<container-dir>]
#   herdr-task-refresh                      # the container you are standing in
#   herdr-task-refresh ~/Dev/justgames/code/.worktrees-herdr/ops
#
# For a STANDING container (a long-running ops vantage point rather than a
# finite task) this is the maintenance step: fetch, then `merge --ff-only` each
# worktree onto origin/HEAD. It never rebases, never merges non-trivially and
# never touches the remote.
#
# A repo carrying commits of its own is reported as HELD, one whose dirty tree
# blocks the fast-forward as BLOCKED; either makes the exit status 1.
# That is the point: on a standing container the branch is meant to stay
# commit-free, so HELD means either uncommitted scratch (move it to the
# container root, which is not a repo) or commits that belong in a task
# container of their own -- `wif tangent --as <task>`, `herdr-task <task> ...`,
# then cherry-pick them across. Fixing it by rebasing the standing branch would
# hide exactly the drift this is here to surface.
#
# Lockfile churn inside a fast-forward is called out per repo, because the
# install it implies is not something git will do for you. So is generated,
# gitignored codegen when the repo declares it (flip-oracle: `bun run
# sync:market-plugins`) -- a fast-forward can never update it.
#
# Reinstall through the repo's PINNED toolchain -- `mise install` once, then
# `mise exec -- <pnpm|bun> install`. An ambient package manager ignores
# mise.toml and package.json's packageManager, and a version that disagrees
# with the committed lockfile will rewrite it: that churn is the tool's, not
# the repo's, and it reads as drift that isn't there.
#
# Exit: 0 every repo is at its default branch; 1 anything was HELD, BLOCKED or failed.

set -uo pipefail

usage() {
  # Header comment block == the help text (same convention as herdr-task.sh):
  # line 2 to the first blank line, so it cannot drift out of sync.
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

case "${1:-}" in
-h | --help) usage 0 ;;
-*)
  echo "herdr-task-refresh: unknown option: $1 (see --help)" >&2
  exit 2
  ;;
esac

DIR="${1:-$PWD}"
cd "$DIR" 2>/dev/null || {
  echo "herdr-task-refresh: no such directory: $DIR" >&2
  exit 2
}
CONTAINER="$(pwd -P)"
echo "container: $CONTAINER"

# Lockfiles whose change inside a fast-forward means "reinstall before you
# trust a run from this worktree".
LOCKS='(^|/)(bun\.lock|bun\.lockb|pnpm-lock\.yaml|package-lock\.json|yarn\.lock|go\.sum|Cargo\.lock)$'

rc=0
found=0
for d in */; do
  wt="${d%/}"
  # Worktree ROOTS only: a plain subdirectory would otherwise resolve to
  # whatever repo encloses the container, and a scratch dir is not a repo.
  top="$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null)" || continue
  [ "$(cd "$wt" && pwd -P)" = "$(cd "$top" && pwd -P)" ] || continue
  found=$((found + 1))

  def="$(git -C "$wt" symbolic-ref -q --short refs/remotes/origin/HEAD)" || def=""
  if [ -z "$def" ]; then
    for cand in origin/main origin/master; do
      git -C "$wt" rev-parse --verify -q "$cand" >/dev/null 2>&1 && def="$cand" && break
    done
  fi
  if [ -z "$def" ]; then
    printf 'NO DEFAULT  %-16s no origin/HEAD, origin/main or origin/master\n' "$wt"
    rc=1
    continue
  fi

  if ! git -C "$wt" fetch --quiet --prune origin 2>/dev/null; then
    printf 'FETCH FAIL  %-16s could not reach origin\n' "$wt"
    rc=1
    continue
  fi

  # Ahead is checked BEFORE merging, not inferred from the merge. `merge
  # --ff-only` SUCCEEDS while the branch is merely ahead -- the remote is
  # already an ancestor, so git calls it "already up to date" -- and the drift
  # would then stay invisible until main happened to move too. On a standing
  # container a commit here is the thing we exist to catch, so catch it now.
  ahead="$(git -C "$wt" rev-list --count "$def..HEAD" 2>/dev/null || echo '?')"
  dirty="$(git -C "$wt" status --porcelain --untracked-files=no 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$ahead" != "0" ]; then
    printf 'HELD        %-16s ahead %s, dirty %s -- commits on this branch\n' "$wt" "$ahead" "$dirty"
    rc=1
    continue
  fi

  before="$(git -C "$wt" rev-parse --short HEAD)"
  if git -C "$wt" merge --ff-only --quiet "$def" 2>/dev/null; then
    after="$(git -C "$wt" rev-parse --short HEAD)"
    if [ "$before" = "$after" ]; then
      printf 'up to date  %-16s %s (%s)\n' "$wt" "$after" "$def"
    else
      printf 'ff          %-16s %s -> %s (%s)\n' "$wt" "$before" "$after" "$def"
      changed="$(git -C "$wt" diff --name-only "$before" "$after" 2>/dev/null)"
      if grep -qE "$LOCKS" <<<"$changed"; then
        # Through the repo's PINNED toolchain, not an ambient one: an unpinned
        # pnpm/bun silently ignores mise.toml and packageManager, and then
        # rewrites the lockfile it was supposed to honour.
        printf '            %-16s ^ lockfile changed -- reinstall: mise exec -- <pnpm|bun> install\n' ""
      fi
      # Generated, gitignored codegen: a fast-forward can never update it, and a
      # stale bundle fails at import time rather than here. Only flip-oracle
      # declares one today; keyed off the npm script so it stays self-checking.
      # INGESTION_SPORTS is the real dependency (the script fails closed without
      # it); Doppler is just where this scope keeps it.
      if [ -f "$wt/package.json" ] && grep -q '"sync:market-plugins"' "$wt/package.json" 2>/dev/null; then
        printf '            %-16s ^ regenerate codegen: bun run sync:market-plugins (needs INGESTION_SPORTS,\n' ""
        printf '            %-16s   e.g. doppler run -c dev -p flip-oracle -- bun run sync:market-plugins)\n' ""
      fi
    fi
    # Dirt is worth saying even when the fast-forward was clean -- on a standing
    # container it is drift. BLOCKED already names its own dirty count.
    [ "$dirty" = "0" ] || printf '            %-16s ^ %s dirty tracked file(s)\n' "" "$dirty"
  else
    # Not ahead, so the only thing that can block a fast-forward is a dirty
    # tree overlapping the incoming change.
    printf 'BLOCKED     %-16s dirty %s -- local changes block the fast-forward\n' "$wt" "$dirty"
    rc=1
  fi
done

[ "$found" -gt 0 ] || {
  echo "herdr-task-refresh: no git worktrees directly under $CONTAINER" >&2
  exit 2
}
exit "$rc"
