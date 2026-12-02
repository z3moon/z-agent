# Sourced by fanout.sh. herdr nests a worktree workspace under --workspace
# and accepts only the repo's primary checkout workspace there, so calls from
# a linked worktree nest the child under that workspace.

# herdr prints its JSON error on stderr, so it is already visible.
hd() { herdr "$@" || die "herdr $1 $2 failed (error above)"; }

# Runs in a command substitution, which drops set -e, so failures exit explicitly.
mux_source_ws() { # prints the primary checkout workspace ID, opening it if needed
  local out ws path
  [ -n "${HERDR_WORKSPACE_ID:-}" ] || die "HERDR_WORKSPACE_ID is not set"
  out="$(hd worktree list --workspace "$HERDR_WORKSPACE_ID")" || exit 1
  ws="$(jq -r '.result.source.source_workspace_id // empty' <<<"$out")" || exit 1
  if [ -z "$ws" ]; then
    path="$(jq -r '.result.source.source_checkout_path // empty' <<<"$out")" || exit 1
    [ -n "$path" ] || die "herdr reported no primary checkout: $out"
    echo "fix-fanout: opening $path in herdr to hold the child" >&2
    out="$(hd workspace create --cwd "$path" --no-focus)" || exit 1
    ws="$(jq -r '.result.workspace.workspace_id // empty' <<<"$out")" || exit 1
    [ -n "$ws" ] || die "herdr returned no workspace: $out"
  fi
  printf '%s\n' "$ws"
}

mux_create() { # <branch> <base>; sets WT and MUX_PANE
  local out ws
  ws="$(mux_source_ws)"
  out="$(hd worktree create --workspace "$ws" --branch "$1" --base "$2" --no-focus)"
  WT="$(jq -r '.result.worktree.path // empty' <<<"$out")"
  MUX_PANE="$(jq -r '.result.root_pane.pane_id // empty' <<<"$out")"
  [ -n "$MUX_PANE" ] || die "herdr returned no root pane: $out"
}

mux_launch() { # <shell command line>
  hd pane run "$MUX_PANE" "$1" >/dev/null
}
