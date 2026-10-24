#!/usr/bin/env bash
# herdr-dispatch — start and drive named agents in a herdr-task workspace.
#
#   herdr-dispatch <task> <repo> --prompt-file <path>
#   herdr-dispatch <task> <repo> --prompt "<text>"
#   herdr-dispatch <task> --fanout <dir>     # <dir>/<repo>.md -> that repo's agent
#   herdr-dispatch <task> --status
#
#   herdr-dispatch pipe-fees-1 canopy --prompt-file ./prompts/canopy.md
#   herdr-dispatch pipe-fees-1 --fanout ./prompts --permission-mode acceptEdits
#
# Complements herdr-task, which builds the workspace, worktrees and tabs but
# deliberately starts no agents (see docs/README-herdr.md). This starts one
# named agent per repo tab and submits a prompt to it. herdr-task only opens a
# tab for the first repo, so a repo without a tab gets one created here, on
# demand, as long as its worktree exists under the task dir.
#
# Agents are named "<task>-<repo>" because herdr agent names are session-global
# while tab labels are only workspace-unique; two concurrent tasks would
# otherwise collide on "canopy".
#
# Guards two failure modes seen in practice:
#
#   * Silent prompt drop. `herdr agent prompt` can return success while the
#     agent TUI discards the text — observed when prompting within ~15s of
#     `agent start`, while status already reads "idle". Detected by watching
#     state_change_seq across the submission, and retried.
#   * Blocked on permissions. Agents launch in manual mode and stop at the
#     first permission prompt. Pick a posture with --permission-mode; the
#     default means a human approves in each tab. This script will not answer
#     permission prompts for you — that is a decision, not a mechanism.
#
# Results come back as PRs and tracker updates, never as scraped terminal text.
# --status reports liveness so you know when to go and look; it is not a way to
# collect work. `herdr agent read` is for diagnosis when an agent is stuck.

set -euo pipefail

die() { echo "herdr-dispatch: $*" >&2; exit 1; }
note() { echo "herdr-dispatch: $*" >&2; }

usage() {
  sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

PROMPT=""
PROMPT_FILE=""
FANOUT=""
STATUS=0
KIND="claude"
PERM=""
SETTLE="${HERDR_DISPATCH_SETTLE:-8}"   # seconds after start before first prompt
TRIES="${HERDR_DISPATCH_TRIES:-3}"     # submission attempts before giving up

args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --prompt) PROMPT="${2:?--prompt needs text}"; shift 2 ;;
    --prompt-file) PROMPT_FILE="${2:?--prompt-file needs a path}"; shift 2 ;;
    --fanout) FANOUT="${2:?--fanout needs a directory}"; shift 2 ;;
    --status) STATUS=1; shift ;;
    --kind) KIND="${2:?--kind needs an agent kind}"; shift 2 ;;
    --permission-mode) PERM="${2:?--permission-mode needs a mode}"; shift 2 ;;
    -h | --help) usage 0 ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) args+=("$1"); shift ;;
  esac
done
set -- "${args[@]:-}"

[ $# -ge 1 ] || die "usage: herdr-dispatch <task> ...  (see --help)"
TASK="$1"; shift
REPO="${1:-}"

command -v herdr >/dev/null 2>&1 || die "herdr not on PATH"
command -v jq >/dev/null 2>&1 || die "jq not on PATH"
[ -n "${HERDR_SESSION:-}" ] ||
  die "not inside a herdr session (\$HERDR_SESSION unset). Run this from a herdr pane."

# --- workspace / tab resolution ---------------------------------------------

ws="$(herdr workspace list 2>/dev/null |
  jq -r --arg l "$TASK" '[.result.workspaces[] | select(.label==$l) | .workspace_id] | first // empty')"
[ -n "$ws" ] || die "no workspace labelled '$TASK' — run: herdr-task $TASK <repo>..."

# Scope root, resolved the way herdr-task does (--root / $HERDR_TASK_ROOT, else
# derived from cwd), so a missing tab can be created at the repo's worktree.
ROOT="${HERDR_TASK_ROOT:-}"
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
TASK_DIR="$ROOT/.worktrees-herdr/$TASK"

tab_for_repo() {
  # Tab labels are "N:<repo>", where N mirrors herdr's own tab number (see
  # herdr-task) and can change when a tab is recreated; match on the repo part
  # so the number never has to be known here. (No `head -n1` downstream of jq:
  # under pipefail an early exit SIGPIPEs the producer. jq picks the first.)
  herdr tab list --workspace "$ws" 2>/dev/null |
    jq -r --arg r "$1" '[.result.tabs[] | select((.label | sub("^[0-9]+:";"")) == $r) | .tab_id] | first // empty'
}

pane_of_tab() {
  herdr pane list 2>/dev/null |
    jq -r --arg t "$1" '[.result.panes[] | select(.tab_id==$t) | .pane_id] | first // empty'
}

pane_for_repo() {
  local tid
  tid="$(tab_for_repo "$1")"
  [ -n "$tid" ] || return 1
  pane_of_tab "$tid"
}

ensure_tab() { # <repo> -> echoes pane id; creates the tab at the repo's worktree when missing
  local repo="$1" tid pane num wt
  tid="$(tab_for_repo "$repo")"
  if [ -z "$tid" ]; then
    wt="$TASK_DIR/$repo"
    [ -e "$wt/.git" ] ||
      die "no tab '$repo' in workspace '$TASK' and no worktree at $wt — run: herdr-task $TASK $repo"
    tid="$(herdr tab create --workspace "$ws" --cwd "$wt" --label "$repo" --no-focus 2>/dev/null |
      jq -r '.result.tab.tab_id // empty')"
    [ -n "$tid" ] || die "could not create a tab for '$repo' in workspace '$TASK'"
    # Mirror herdr's own tab number into the label, as herdr-task does, so the
    # label names the prefix+N key that selects it.
    num="$(herdr tab list --workspace "$ws" 2>/dev/null |
      jq -r --arg t "$tid" '[.result.tabs[] | select(.tab_id==$t) | .number] | first // empty')"
    [ -z "$num" ] || herdr tab rename "$tid" "$num:$repo" >/dev/null 2>&1 || true
    note "tab '$repo': created at $wt${num:+ (prefix+$num)}"
  fi
  pane="$(pane_of_tab "$tid")"
  [ -n "$pane" ] || die "tab '$repo' has no pane"
  echo "$pane"
}

agent_field() { # <name> <jq-field>
  herdr agent get "$1" 2>/dev/null | jq -r ".result.agent.$2 // empty"
}

# --- status ------------------------------------------------------------------

if [ "$STATUS" = 1 ]; then
  herdr agent list 2>/dev/null | jq -r --arg p "$TASK-" '
    .result.agents[]
    | select((.pane_id != null) and (.cwd != null))
    | "\(.pane_id)\t\(.agent_status)\t\(.cwd)"' |
    while IFS=$'\t' read -r pane st cwd; do
      case "$cwd" in
        */.worktrees-herdr/"$TASK"|*/.worktrees-herdr/"$TASK"/*)
          printf '%-8s %-9s %s\n' "$pane" "$st" "${cwd##*/}" ;;
      esac
    done
  exit 0
fi

# --- start an agent, settled and named --------------------------------------

ensure_agent() { # <repo> -> echoes agent name
  local repo="$1" name="$TASK-$1" pane st
  st="$(agent_field "$name" agent_status || true)"
  if [ -n "$st" ]; then
    note "agent '$name': already running ($st)"
    echo "$name"; return 0
  fi

  pane="$(ensure_tab "$repo")" || exit 1

  if [ -n "$PERM" ]; then
    herdr agent start "$name" --kind "$KIND" --pane "$pane" -- \
      --permission-mode "$PERM" >/dev/null ||
      die "failed to start agent '$name' on $pane"
    note "agent '$name': started on $pane (permission-mode $PERM)"
  else
    herdr agent start "$name" --kind "$KIND" --pane "$pane" >/dev/null ||
      die "failed to start agent '$name' on $pane"
    note "agent '$name': started on $pane (manual permissions — will block for approval)"
  fi

  # `idle` is reported before the TUI can accept input; wait, then settle.
  herdr agent wait "$name" --until idle --timeout 120000 >/dev/null 2>&1 || true
  sleep "$SETTLE"
  echo "$name"
}

# --- submit, verifying the text was actually accepted ------------------------

submit() { # <agent-name> <text>
  local name="$1" text="$2" before after st i j
  for ((i = 1; i <= TRIES; i++)); do
    before="$(agent_field "$name" state_change_seq)"
    herdr agent prompt "$name" "$text" >/dev/null 2>&1 || true
    for ((j = 0; j < 15; j++)); do
      sleep 1
      after="$(agent_field "$name" state_change_seq)"
      if [ -n "$after" ] && [ -n "$before" ] && [ "$after" != "$before" ]; then
        st="$(agent_field "$name" agent_status)"
        note "agent '$name': prompt accepted (seq $before->$after, status $st)"
        return 0
      fi
    done
    note "agent '$name': no state change on attempt $i/$TRIES — retrying"
    sleep 4
  done
  die "agent '$name': prompt DROPPED after $TRIES attempts (seq never advanced)"
}

# --- fan out over a prompt directory ----------------------------------------

if [ -n "$FANOUT" ]; then
  [ -d "$FANOUT" ] || die "--fanout: not a directory: $FANOUT"
  shopt -s nullglob
  found=0
  for f in "$FANOUT"/*.md "$FANOUT"/*.txt; do
    repo="$(basename "${f%.*}")"
    if [ -z "$(tab_for_repo "$repo")" ] && [ ! -e "$TASK_DIR/$repo/.git" ]; then
      note "skip '$repo': no tab and no worktree under $TASK_DIR"; continue
    fi
    name="$(ensure_agent "$repo")" || exit 1     # die() inside $(...) only leaves the subshell
    submit "$name" "$(cat "$f")"
    found=$((found + 1))
  done
  [ "$found" -gt 0 ] || die "--fanout: no <repo>.md files matched a tab in '$TASK'"
  note "dispatched $found agent(s); watch with: herdr-dispatch $TASK --status"
  exit 0
fi

# --- single repo -------------------------------------------------------------

[ -n "$REPO" ] || die "need a <repo>, or --fanout <dir>, or --status"
if [ -n "$PROMPT_FILE" ]; then
  [ -f "$PROMPT_FILE" ] || die "--prompt-file: not found: $PROMPT_FILE"
  PROMPT="$(cat "$PROMPT_FILE")"
fi
[ -n "$PROMPT" ] || die "need --prompt or --prompt-file"

name="$(ensure_agent "$REPO")" || exit 1         # die() inside $(...) only leaves the subshell
submit "$name" "$PROMPT"
note "watch with: herdr-dispatch $TASK --status"
