#!/usr/bin/env bash
# agentfiles-link.sh — wire a repo to an agentfiles scope for harness-neutral
# agent routing.
#
# cursor-agent has no user-level rules file and no config env var (see
# agentfiles/harness/cursor.md): it only reads AGENTS.md / CLAUDE.md / .cursor
# at the repo root. Claude Code has a global hook but still benefits from an
# explicit per-repo scope lock. pi (pi.dev) reads repo-root AGENTS.md
# natively, so the same link serves it too (agentfiles/harness/pi.md). This
# links:
#
#   AGENTS.md -> ~/agentfiles/scopes/<scope>/AGENTS.md
#   CLAUDE.md -> AGENTS.md            (relative; follows whatever AGENTS.md is)
#
# and adds both to .git/info/exclude so they stay local — never shown in git
# status, never accidentally committed into a team repo.
#
# Usage:
#   agentfiles-link.sh <scope> [repo-dir]     # repo-dir defaults to cwd
#
# Scopes are any directory under ~/agentfiles/scopes (forestrie | justgames |
# personal). Safe + idempotent: re-points its own symlinks, and refuses to
# clobber a real AGENTS.md/CLAUDE.md a repo already tracks.
set -euo pipefail

AGENTFILES="${AGENTFILES:-$HOME/agentfiles}"

die() { echo "agentfiles-link: $*" >&2; exit 1; }

[ $# -ge 1 ] || die "usage: agentfiles-link.sh <scope> [repo-dir]"
SCOPE="$1"
REPO="${2:-$PWD}"

SRC="$AGENTFILES/scopes/$SCOPE/AGENTS.md"
[ -f "$SRC" ] || die "unknown scope '$SCOPE' (no $SRC)"
[ -d "$REPO" ] || die "repo dir not found: $REPO"

# Operate at the git work-tree root when inside one.
if git -C "$REPO" rev-parse --show-toplevel >/dev/null 2>&1; then
  REPO="$(git -C "$REPO" rev-parse --show-toplevel)"
fi
cd "$REPO"

link_one() {
  local target="$1" dest="$2"
  if [ -L "$dest" ]; then
    ln -sfn "$target" "$dest"
    echo "  relinked $dest -> $target"
    return 0
  fi
  if [ -e "$dest" ]; then
    echo "  skip $dest (real file — repo tracks its own; not overwriting)" >&2
    return 1
  fi
  ln -s "$target" "$dest"
  echo "  linked $dest -> $target"
}

echo "wiring scope '$SCOPE' in $REPO"
if link_one "$SRC" "AGENTS.md"; then
  # Only route CLAUDE.md when AGENTS.md is our symlink.
  link_one "AGENTS.md" "CLAUDE.md" || true
else
  echo "  (leaving CLAUDE.md alone; repo owns AGENTS.md)"
fi

# Keep the links out of git status (local-only, not committed).
if git rev-parse --git-dir >/dev/null 2>&1; then
  gitdir="$(git rev-parse --git-dir)"
  excl="$gitdir/info/exclude"
  mkdir -p "$gitdir/info"
  for f in AGENTS.md CLAUDE.md; do
    if [ -L "$f" ]; then
      grep -qxF "/$f" "$excl" 2>/dev/null || echo "/$f" >> "$excl"
    fi
  done
fi

echo "done."
