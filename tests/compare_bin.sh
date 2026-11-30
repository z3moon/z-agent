#!/usr/bin/env bash
# Compare worktree outputs between bin at <rev> and the working tree (or <rev2>).
# Both sides run in identical temporary roots with fixed commit timestamps so hashes and byte counts match.
#
# Usage  tests/compare_bin.sh <rev> [<rev2>]
set -uo pipefail
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
[ $# -ge 1 ] && [ $# -le 2 ] || { echo "Usage: tests/compare_bin.sh <rev> [<rev2>]" >&2; exit 2; }
for r in "$@"; do
  git -C "$SRC" rev-parse -q --verify "$r^{commit}" >/dev/null || { echo "compare_bin: unknown rev $r" >&2; exit 2; }
done
OLD=$1
NEW=${2-}
T=$(mktemp -d /tmp/ctxcmp.XXXX)
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID Z_AGENT_CONTEXT Z_AGENT_STRATEGY Z_AGENT_CONFIG CTX_NO_STANDALONE_WARN CTX_LESSON_CACHE CTX_LESSON_DEADLINE
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z
CODE_PATHS="bin _template_branch_lite _template_branch_full _template_workspace _template_strategy .githooks"

# Equal-length root names ("old" and "new") keep ctx-start's reported byte count identical.
run_side() {
  local R=$T/$1 n=0 p paths=""
  mkdir -p "$R/code" "$R/out"
  if [ -n "$2" ]; then
    # Older revisions may omit optional directories like _template_strategy.
    for p in $CODE_PATHS; do
      git -C "$SRC" cat-file -e "$2:$p" 2>/dev/null && paths="$paths $p"
    done
    git -C "$SRC" cat-file -e "$2:bin" 2>/dev/null || { echo "compare_bin: missing bin in $2" >&2; exit 2; }
    git -C "$SRC" archive "$2" $paths | tar -x -C "$R/code" || { echo "compare_bin: failed to extract $2" >&2; exit 2; }
  else
    for p in $CODE_PATHS; do
      [ -e "$SRC/$p" ] && paths="$paths $p"
    done
    [ -d "$SRC/bin" ] || { echo "compare_bin: missing bin in working tree" >&2; exit 2; }
    (cd "$SRC" && cp -R $paths "$R/code/")
  fi
  local B=$R/code/bin
  export HOME=$R/home Z_AGENT_CONTEXT=$R/ctx Z_AGENT_STRATEGY=$R/strategy
  mkdir -p "$HOME" "$Z_AGENT_STRATEGY/okr"
  printf -- '---\nas_of: 2026-01-01\nreview_by: 9999-12-31\n---\n\n## Focus This Quarter\n\n- KR1 compare\n' > "$Z_AGENT_STRATEGY/STRATEGY.md"
  printf '# p\n' > "$Z_AGENT_STRATEGY/principles.md"
  printf 'KR1\n' > "$Z_AGENT_STRATEGY/okr/2026-q1.md"
  git init -q -b main "$Z_AGENT_CONTEXT" && git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
  local P=$HOME/repo A=$HOME/wt/wt-a
  git init -q -b main "$P" && mkdir -p "$P/tools" && echo x > "$P/tools/a"
  git -C "$P" add -A && git -C "$P" commit -q -m init
  git -C "$P" worktree add -q -b wt-a "$A" main
  git -C "$P" worktree add -q -b wt-b "$HOME/wt/wt-b" main

  # Record unexpected return codes so matching failures on both sides do not look like a pass.
  step() {
    local want=$1 name=$2 dir=$3 f rc got
    shift 3
    n=$((n + 1))
    f=$(printf '%s/out/%02d-%s' "$R" "$n" "$name")
    (cd "$dir" && "$@") >"$f" 2>&1
    rc=$?
    echo "rc=$rc" >>"$f"
    got=1
    [ $rc -ne 0 ] || got=0
    [ "$got" = "$want" ] || echo "$name rc=$rc (expected $want)" >>"$R/unexpected"
  }
  step 0 start-first  "$A" "$B/ctx-start" --session s-1
  step 0 start-again  "$A" "$B/ctx-start" --session s-1
  step 0 start-relay  "$A" env ANTIGRAVITY_CONVERSATION_ID=cmp-other CODEX_THREAD_ID=cmp-third "$B/ctx-start" --session s-1
  local L=$Z_AGENT_CONTEXT/workspaces/repo/_lessons
  mkdir -p "$L"
  printf -- '---\nid: L1\napplies_if:\n  - tree_has: tools/a\n---\n# l-has\n\nx\n' > "$L/L1-t.md"
  printf -- '---\nid: L2\napplies_if:\n  - tree_has: no/such\n---\n# l-gone\n\ny\n' > "$L/L2-g.md"
  step 0 status       "$A" "$B/ctx-status"
  step 0 status-sid   "$A" env ANTIGRAVITY_CONVERSATION_ID=cmp-sid "$B/ctx-status"
  step 0 workspace    "$A" "$B/ctx-workspace"
  step 0 workspace-sid "$A" env CODEX_THREAD_ID=cmp-sid "$B/ctx-workspace"
  step 0 lessons      "$A" "$B/ctx-lessons"
  step 0 lessons-main "$A" "$B/ctx-lessons" --ref main
  if [ -x "$B/str-status" ]; then
    step 0 str-status   "$A" "$B/str-status"
  else
    # Keep step numbers aligned when comparing against a revision without str-status.
    n=$((n + 1))
    printf '(not present in this revision)\n' >"$(printf '%s/out/%02d-%s' "$R" "$n" str-status)"
  fi
  step 0 session      "$A" "$B/ctx-session" s-2
  echo note >> "$Z_AGENT_CONTEXT/workspaces/repo/wt-a/HANDOFF.md"
  step 0 save         "$A" "$B/ctx-save" "cmp save"
  step 0 save-lesson  "$A" "$B/ctx-save" --lesson L1-t.md "add L1"
  step 0 promote      "$A" "$B/ctx-promote"
  step 0 init-b       "$HOME/wt/wt-b" "$B/ctx-init"
  git -C "$HOME/wt/wt-b" commit -q --allow-empty -m b1
  git -C "$P" merge -q --no-ff wt-b -m merge-b
  step 0 status-merged "$A" "$B/ctx-status"
  step 1 status-main  "$P" "$B/ctx-status"
  step 1 save-main    "$P" "$B/ctx-save"
  step 0 init-main    "$P" "$B/ctx-init"
  step 0 start-main   "$P" "$B/ctx-start" --session s-1
  step 0 impact       "$HOME" "$B/ctx-impact"
  step 0 archive      "$HOME" "$B/ctx-archive" -w repo wt-b --abandoned
  if [ -f "$B/_ctx_links.py" ]; then
    step 0 link         "$HOME" python3 "$B/_ctx_links.py" get "$A" worktree
  else
    step 0 link         "$HOME" readlink "$A/.agent-context"
  fi
  step 0 data-log     "$HOME" git -C "$Z_AGENT_CONTEXT" log --format='%h %s'
  step 0 data-tree    "$HOME" git -C "$Z_AGENT_CONTEXT" ls-tree -r HEAD
  step 0 data-status  "$HOME" git -C "$Z_AGENT_CONTEXT" status --porcelain
}

( run_side old "$OLD" ) || exit 2
( run_side new "$NEW" ) || exit 2

same=0; diff=0
for f in $( (ls "$T/old/out"; ls "$T/new/out") | sort -u); do
  o=$(sed "s#$T/old#<S>#g" "$T/old/out/$f" 2>/dev/null)
  n=$(sed "s#$T/new#<S>#g" "$T/new/out/$f" 2>/dev/null)
  if [ -f "$T/old/out/$f" ] && [ -f "$T/new/out/$f" ] && [ "$o" = "$n" ]; then
    same=$((same + 1))
  else
    diff=$((diff + 1))
    echo "DIFF $f"
    diff <(printf '%s\n' "$o") <(printf '%s\n' "$n") | sed 's/^/    /'
  fi
done
unexpected=$(cat "$T/old/unexpected" "$T/new/unexpected" 2>/dev/null | wc -l | tr -d ' ')
[ "$unexpected" -eq 0 ] || { echo "Unexpected rc:"; cat "$T/old/unexpected" "$T/new/unexpected" 2>/dev/null | sed 's/^/    /'; }
echo "compare_bin: same=$same diff=$diff unexpected=$unexpected (old=$OLD new=${NEW:-working tree})"
[ "$diff" -eq 0 ] && [ "$unexpected" -eq 0 ]
