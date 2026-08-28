#!/usr/bin/env bash
# herdr-task — spin up a task-scoped herdr workspace that spans several repos,
# each on its own git worktree of a shared task branch. The tmuxinator
# replacement for multi-repo work (see docs/README-herdr.md).
#
#   herdr-task <task-name> <repo>...
#   herdr-task mmr-profile canopy arbor univocity
#
# Each <repo> is also tried as a named collection: if $HERDR_REPOS_<REPO> (repo
# upper-cased, dashes -> underscores) is set, its words are used in place of
# the literal name. Define these in the scope's .envrc, e.g.
#   HERDR_REPOS_ALL="devdocs canopy arbor univocity forestrie-cli"
#   herdr-task mmr-profile all
#
# Produces, in the ambient herdr session:
#   workspace "<task>"
#     tab "1:root"   -> <scope-root>/.worktrees-herdr/<task>          (overview)
#     tab "N:<repo>" -> <scope-root>/.worktrees-herdr/<task>/<repo>   (per repo)
# with each repo checked out on branch "<task>" in its own worktree. Tabs are
# numbered -- root is always 1, repos take the next free slot -- so herdr's
# prefix+N tab-select binding is intuitive; numbers are stable across re-runs.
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

BASE=""
ROOT="${HERDR_TASK_ROOT:-}"

usage() {
  sed -n '2,34p' "$0" | sed 's/^# \{0,1\}//'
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
    # shellcheck disable=SC2206 -- intentional word-splitting of the collection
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
  [ -n "$root_tab" ] && herdr tab rename "$root_tab" 1:root >/dev/null 2>&1 || true
else
  note "workspace  : $ws (reused)"
fi

# --- one tab per repo --------------------------------------------------------

existing_tabs="$(herdr tab list --workspace "$ws" 2>/dev/null |
  jq -r '.result.tabs[].label')"
existing_names="$(sed -E 's/^[0-9]+://' <<<"$existing_tabs")"

# Tab numbers must stay stable across re-runs (so prefix+N muscle memory
# doesn't shift under you), but the repo set can change between runs -- so
# track which numbers are already taken and hand each new tab the lowest free
# one >= 2 (1 is root), rather than assuming a contiguous 2..N run.
declare -A taken_nums
while IFS= read -r label; do
  n="${label%%:*}"
  [[ "$n" =~ ^[0-9]+$ ]] && taken_nums[$n]=1
done <<<"$existing_tabs"
next_tab_num() {
  # Sets $NEXT_TAB_NUM rather than echoing: echo would force a command
  # substitution, which runs this function in a subshell and silently
  # discards its update to taken_nums, letting later calls reuse a number.
  local n=2
  while [ -n "${taken_nums[$n]:-}" ]; do n=$((n + 1)); done
  taken_nums[$n]=1
  NEXT_TAB_NUM=$n
}

first_repo_tab=""
for repo in "${ok_repos[@]}"; do
  if grep -qxF "$repo" <<<"$existing_names"; then
    tid="$(herdr tab list --workspace "$ws" 2>/dev/null |
      jq -r --arg r "$repo" '.result.tabs[] | select((.label | sub("^[0-9]+:";"")) == $r) | .tab_id' | head -n1)"
    note "tab '$repo': reused"
  else
    next_tab_num
    label="$NEXT_TAB_NUM:$repo"
    tid="$(herdr tab create --workspace "$ws" --cwd "$TASK_DIR/$repo" --label "$label" --no-focus 2>/dev/null |
      jq -r '.result.tab.tab_id')"
    note "tab '$repo': created ($label)"
  fi
  [ -z "$first_repo_tab" ] && first_repo_tab="$tid"
done

# --- land the user in it -----------------------------------------------------

herdr workspace focus "$ws" >/dev/null 2>&1 || true
[ -n "$first_repo_tab" ] && herdr tab focus "$first_repo_tab" >/dev/null 2>&1 || true

note "done -> workspace '$TASK' (${#ok_repos[@]} repo tabs)"
