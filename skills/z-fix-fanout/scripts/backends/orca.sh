# Sourced by fanout.sh. Written from the Orca CLI reference and not yet run
# against a live Orca. Outside Orca terminals on Linux, bare orca is the GNOME
# screen reader, so prefer orca-ide there.

if [ -n "${ORCA_CLI_COMMAND:-}" ]; then ORCA="$ORCA_CLI_COMMAND"
elif [ "$(command -v orca 2>/dev/null)" = /usr/bin/orca ] && command -v orca-ide >/dev/null 2>&1; then ORCA=orca-ide
else ORCA=orca
fi

oc() { "$ORCA" "$@" || die "orca $1 $2 failed (error above)"; }

mux_create() { # <branch> <base>; sets WT
  local out
  out="$(oc worktree create --name "${1//\//-}" --branch "$1" --base-branch "$2" \
    --parent-worktree current --setup inherit --json)"
  WT="$(jq -r '.result.worktree.path // empty' <<<"$out")"
  [ -n "$(jq -r '.result.worktree.parentWorktreeId // empty' <<<"$out")" ] ||
    echo "fix-fanout: warning, orca did not record a parent worktree" >&2
}

mux_launch() { # <shell command line>
  oc terminal create --worktree "path:$WT" --title fix-fanout --command "$1" --json >/dev/null
}
