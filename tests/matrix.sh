#!/usr/bin/env bash
# Run tests/run across four combinations (system bash vs bash 3.2, session ID env set vs unset).
# The combinations share one job queue, so at most CTX_TEST_JOBS test files run at once.
# Keeps per-combination logs on failure and prints their directory.
#
# Usage  tests/matrix.sh
#   CTX_BASH32  Path to bash 3.2 (default /tmp/b32bin/bash; exits 2 if missing).
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
[ $# -eq 0 ] || { echo "Usage: tests/matrix.sh (no arguments; set bash 3.2 path via CTX_BASH32)" >&2; exit 2; }
B32="${CTX_BASH32:-/tmp/b32bin/bash}"
[ -x "$B32" ] || { echo "tests/matrix: bash 3.2 not found ($B32). Set path via CTX_BASH32." >&2; exit 2; }
# tests/run itself runs on bash 3.2 so its own code stays covered there.
exec "$B32" "$SRC/tests/run" --matrix
