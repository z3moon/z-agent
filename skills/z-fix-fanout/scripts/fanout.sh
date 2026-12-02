#!/usr/bin/env bash
# Creates one child worktree workspace for an issue and starts a coding agent in
# it with the rendered child prompt. Run from the parent workspace checkout.
#
#   fanout.sh --issue <url> --branch <zw/slug-iN> --title <text> [--task <text>] [--dry-run]
#   fanout.sh --task <text> --branch <zw/slug> --title <text> [--dry-run]
#   With --issue, --task carries extra user instructions for that issue.
#   Drop-in scripts in ~/.config/z-agent/fanout.d/*.sh (or Z_FANOUT_EXT_DIR) can
#   append resolver functions to FANOUT_ISSUE_RESOLVERS and agent selectors to
#   FANOUT_AGENT_SELECTORS.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
issue="" task="" branch="" title="" dry_run=0
usage() {
  echo "usage: fanout.sh (--issue <url> [--task <text>] | --task <text>) --branch <name> --title <text> [--dry-run]" >&2
  exit 2
}
while [ $# -gt 0 ]; do
  case "$1" in
    --issue) [ $# -ge 2 ] || usage; issue="$2"; shift 2 ;;
    --task) [ $# -ge 2 ] || usage; task="$2"; shift 2 ;;
    --branch) [ $# -ge 2 ] || usage; branch="$2"; shift 2 ;;
    --title) [ $# -ge 2 ] || usage; title="$2"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
{ [ -n "$issue" ] || [ -n "$task" ]; } && [ -n "$branch" ] && [ -n "$title" ] || usage

die() { echo "fix-fanout: $*" >&2; exit 1; }
# Single-quotes a word for the interactive shell the backend types into.
q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

FANOUT_ISSUE_RESOLVERS=()
FANOUT_AGENT_SELECTORS=()
ext_dir="${Z_FANOUT_EXT_DIR:-$HOME/.config/z-agent/fanout.d}"
if [ -d "$ext_dir" ]; then
  for ext in "$ext_dir"/*.sh; do
    [ -f "$ext" ] && [ -r "$ext" ] || continue
    # shellcheck source=/dev/null
    . "$ext"
  done
fi

# Issue kind decides the branch suffix, the trailer, and how the child reads it.
num="" suffix="" trailer="" fetch="" tail=""
if [ -z "$issue" ]; then
  fetch="This task was provided as plain text without an issue link. The \`Original Task\` section at the end of this file is the source text, and \"issue\" below refers to this task."
elif [[ "$issue" =~ (^|//)github\.com/[^/[:space:]]+/[^/[:space:]]+/issues/([0-9]+)(/|[?#][^[:space:]]*)?$ ]]; then
  num="${BASH_REMATCH[2]}" suffix="i" trailer="Fixes #${BASH_REMATCH[2]}"
  fetch="\`gh issue view $issue --comments\`"
else
  resolved=0
  if [ "${#FANOUT_ISSUE_RESOLVERS[@]}" -gt 0 ]; then
    for fn in "${FANOUT_ISSUE_RESOLVERS[@]}"; do
      num="" suffix="" trailer="" fetch=""
      if "$fn" "$issue"; then
        resolved=1
        break
      fi
    done
  fi
  [ "$resolved" = 1 ] || die "unsupported issue link: $issue"
  [ -n "$fetch" ] || die "issue resolver did not set fetch for: $issue"
fi
[ -z "${suffix}${num}" ] || tail="-${suffix}${num}"

# With an issue, the text is extra instructions rather than the task itself.
task_header="Original Task"
if [ -n "$issue" ] && [ -n "$task" ]; then
  task_header="Additional User Instructions"
  fetch="$fetch. Also follow the \`$task_header\` section at the end of this file, which takes precedence over the issue body."
fi
if [ -n "$tail" ]; then
  [[ "$branch" == *"$tail" ]] || die "branch must look like zw/<kebab-slug>${tail}, got $branch"
  branch_head="${branch%"$tail"}"
else
  branch_head="$branch"
fi
[[ "$branch_head" =~ ^zw/[a-z0-9]+(-[a-z0-9]+)*$ ]] ||
  die "branch must look like zw/<kebab-slug>${tail}, got $branch"
if [ -n "$trailer" ]; then
  trailer_rule="Use \`$trailer\` as the commit trailer."
elif [ -n "$issue" ]; then
  trailer_rule="No commit trailer is required for this issue."
else
  trailer_rule="No linked issue, so do not add a bug trailer."
fi

# Lives outside this skill because z-task-relay shares it.
core="$here/../../../prompts/task-core.md"
[ -r "$core" ] || die "missing $core"

git rev-parse --show-toplevel >/dev/null 2>&1 || die "not inside a git checkout"
git show-ref --verify --quiet "refs/heads/$branch" && die "branch already exists: $branch"
base="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || echo origin/main)"
base="${base#origin/}"
git show-ref --verify --quiet "refs/heads/$base" || die "local base branch missing: $base"

# First matching selector or built-in agent wins; model and effort follow tool settings.
agent=()
if [ "${#FANOUT_AGENT_SELECTORS[@]}" -gt 0 ]; then
  for fn in "${FANOUT_AGENT_SELECTORS[@]}"; do
    agent=()
    if "$fn" && [ "${#agent[@]}" -gt 0 ]; then
      break
    fi
    agent=()
  done
fi
if [ "${#agent[@]}" -eq 0 ]; then
  if command -v claude >/dev/null 2>&1; then agent=(claude --dangerously-skip-permissions)
  elif command -v codex >/dev/null 2>&1; then agent=(codex --dangerously-bypass-approvals-and-sandbox)
  else die "no agent found (claude, codex)"
  fi
fi

if [ "${HERDR_ENV:-}" = 1 ]; then mux=herdr
elif [ -n "${ORCA_WORKTREE_ID:-}${ORCA_TERMINAL_HANDLE:-}${ORCA_PANE_KEY:-}" ]; then mux=orca
else die "not running inside herdr or orca"
fi
# shellcheck source=/dev/null
. "$here/backends/$mux.sh"

echo "mux=$mux base=$base branch=$branch agent=${agent[0]##*/} trailer=${trailer:-none}"
if [ "$dry_run" = 1 ]; then
  echo "dry-run, nothing created"
  exit 0
fi

command -v jq >/dev/null 2>&1 || die "jq is required"
mux_create "$branch" "$base"   # sets WT
[ -n "${WT:-}" ] && [ -d "$WT" ] || die "backend did not report a worktree path"
[ "$(git -C "$WT" branch --show-current)" = "$branch" ] ||
  die "worktree $WT is not on $branch (the backend may have renamed it)"
git -C "$WT" rev-parse --abbrev-ref '@{upstream}' >/dev/null 2>&1 &&
  die "$branch unexpectedly has an upstream"

# The git dir keeps the prompt out of the work tree and goes away with it.
prompt_file="$(git -C "$WT" rev-parse --absolute-git-dir)/fix-fanout-prompt.md"
# Single-pass replacement so braces in one value are not expanded by later fields.
python3 - "$here/../child_prompt.md" "$prompt_file" \
  "${issue:-Text task}" "$title" "$WT" "$branch" "$base" "$fetch" "$trailer_rule" <<'PY'
import re, sys
src, dst = sys.argv[1], sys.argv[2]
keys = ("ISSUE_URL", "TITLE", "WT", "BRANCH", "BASE", "FETCH", "TRAILER_RULE")
mapping = dict(zip(keys, sys.argv[3:]))
with open(src, encoding="utf-8") as f:
    text = f.read()
out = re.sub(r"\{([A-Z_]+)\}", lambda m: mapping.get(m.group(1), m.group(0)), text)
with open(dst, "w", encoding="utf-8") as f:
    f.write(out)
PY
{ printf '\n'; cat "$core"; } >>"$prompt_file"
# Appended after substitution so braces in the task text stay literal.
[ -z "$task" ] || printf '\n## %s\n\n%s\n' "$task_header" "$task" >>"$prompt_file"

cmd=""
for w in "${agent[@]}"; do cmd="$cmd $(q "$w")"; done
cmd="${cmd# } $(q "Instructions from the fix-fanout parent session. Read this file first and follow it from start to finish: $prompt_file")"
mux_launch "$cmd"
echo "launched: $WT"
