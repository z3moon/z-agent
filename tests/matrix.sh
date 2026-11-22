#!/usr/bin/env bash
# Run tests/run across four combinations (system bash vs bash 3.2, session ID env set vs unset).
# Keeps per-combination logs on failure and prints their directory.
#
# Usage  tests/matrix.sh
#   CTX_BASH32  Path to bash 3.2 (default /tmp/b32bin/bash; exits 2 if missing).
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
[ $# -eq 0 ] || { echo "Usage: tests/matrix.sh (no arguments; set bash 3.2 path via CTX_BASH32)" >&2; exit 2; }
B32="${CTX_BASH32:-/tmp/b32bin/bash}"
[ -x "$B32" ] || { echo "tests/matrix: bash 3.2 not found ($B32). Set path via CTX_BASH32." >&2; exit 2; }
T=$(mktemp -d /tmp/ctxmatrix.XXXX)
# Prepend a bin dir with bash 3.2 so tests/run and test scripts pick it up via PATH.
mkdir "$T/b32" && ln -s "$B32" "$T/b32/bash"
SET=""
[ -n "${ANTIGRAVITY_CONVERSATION_ID:-}${CODEX_THREAD_ID:-}${CLAUDE_CODE_SESSION_ID:-}" ] || SET="ANTIGRAVITY_CONVERSATION_ID=tests-matrix"
failed=0
for p in "$PATH" "$T/b32:$PATH"; do
  ver=$(PATH=$p bash -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}"')
  for e in set unset; do
    log="$T/bash-$ver-env-$e.log"
    if [ $e = set ]; then
      env PATH="$p" $SET "$SRC/tests/run" >"$log" 2>&1
    else
      env -u ANTIGRAVITY_CONVERSATION_ID -u CODEX_THREAD_ID -u CLAUDE_CODE_SESSION_ID PATH="$p" "$SRC/tests/run" >"$log" 2>&1
    fi
    rc=$?
    sum=$(grep '^Total ' "$log" | tail -n 1)
    printf 'matrix: bash %-7s env %-5s rc=%d  %s\n' "$ver" "$e" "$rc" "${sum:-(no total line)}"
    [ $rc -eq 0 ] || failed=$((failed + 1))
  done
done
if [ $failed -ne 0 ]; then
  echo "matrix: $failed combination(s) failed. Logs in $T"
  exit 1
fi
rm -rf "$T"
echo "matrix: all four combinations passed"
