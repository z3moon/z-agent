#!/usr/bin/env bash
# End-to-end tests for z-sync, _ctx_sync.py, _ctx_sync_timer.py, and hook alert integration.
#
# Usage  tests/test_sync.sh
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
REPO="${CTX_TEST_REPO:-$SRC}"
ZSYNC="$REPO/bin/z-sync"
REMIND="$REPO/bin/ctx-remind"
START="$REPO/bin/ctx-start"

S=$(mktemp -d /tmp/zsynctest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT

unset CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
export HOME="$S/home"
export Z_SYNC_CONFIG="$S/cfg/sync.json"
export Z_SYNC_STATE_DIR="$S/state"
export Z_SYNC_EXT_DIR="$S/sync.d"
export Z_SYNC_NO_JITTER=1
export Z_SYNC_LOCK_TIMEOUT=0.5
mkdir -p "$HOME" "$S/cfg" "$S/state" "$S/sync.d"

# Ensure git has an identity inside the isolated HOME.
git config --global user.name "Test User"
git config --global user.email "test@example.com"
git config --global init.defaultBranch main

pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
assert_eq() {
  if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got '$1', want '$2')"; fi
}
assert_contains() {
  if printf '%s' "$1" | grep -Fq -- "$2"; then ok "$3"; else bad "$3 (missing '$2' in '$1')"; fi
}
assert_not_contains() {
  if printf '%s' "$1" | grep -Fq -- "$2"; then bad "$3 (unexpected '$2')"; else ok "$3"; fi
}

make_pair() {
  local name="$1"
  git init --bare -q "$S/${name}-remote.git"
  git clone -q "$S/${name}-remote.git" "$S/${name}-a"
  (cd "$S/${name}-a" && echo "base" > f.txt && git add f.txt && git commit -q -m "init" && git push -q -u origin main)
  git clone -q "$S/${name}-remote.git" "$S/${name}-b"
}

reset_sync() {
  rm -rf "$S/cfg/sync.json" "$S/state" "$S/sync.d"
  mkdir -p "$S/cfg" "$S/state" "$S/sync.d"
}

status_field() {
  local path="$1" field="$2"
  python3 - "$ZSYNC" "$path" "$field" <<'PY'
import json, os, subprocess, sys
out = subprocess.check_output([sys.executable, sys.argv[1], "status", "--json"], encoding="utf-8")
data = json.loads(out)
target = os.path.realpath(sys.argv[2])
for r in data["repos"]:
    if os.path.realpath(os.path.expanduser(r["path"])) == target:
        v = r.get(sys.argv[3], "")
        print(json.dumps(v) if isinstance(v, (list, dict, bool)) else str(v))
        sys.exit(0)
sys.exit(1)
PY
}

# 1. Config defaults and CLI add/edit/remove
out="$(python3 "$ZSYNC" config --show)"
assert_contains "$out" '"max_per_tick": 10' "default max_per_tick is 10"
assert_contains "$out" '"max_interval": "1h"' "default max_interval is 1h"
assert_contains "$out" '"backoff_threshold": 3' "default backoff_threshold is 3"
assert_contains "$out" '"mode": "ff"' "default mode is ff"
assert_contains "$out" '"push": false' "default push is false"

make_pair basic
out="$(python3 "$ZSYNC" add "$S/basic-a")"
assert_contains "$out" "added " "add repo succeeds"
out="$(python3 "$ZSYNC" edit "$S/basic-a" --mode notify --interval 5m)"
assert_contains "$out" "mode=notify" "edit updates mode"
assert_contains "$out" "interval=5m" "edit updates interval"

# 2. notify / fetch / ff / ahead / push / up-to-date
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "up-to-date" "initial status up-to-date"

(cd "$S/basic-b" && echo "r1" >> f.txt && git commit -q -am "r1" && git push -q)
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "behind" "notify sees behind"
assert_eq "$(wc -l < "$S/basic-a/f.txt" | tr -d ' ')" "1" "notify does not mutate working tree"

python3 "$ZSYNC" edit "$S/basic-a" --mode fetch >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "behind" "fetch keeps status behind"
assert_eq "$(wc -l < "$S/basic-a/f.txt" | tr -d ' ')" "1" "fetch does not mutate working tree"

python3 "$ZSYNC" edit "$S/basic-a" --mode ff >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "up-to-date" "ff advances to up-to-date"
assert_eq "$(wc -l < "$S/basic-a/f.txt" | tr -d ' ')" "2" "ff updates working tree"

# 3. blocked-dirty preserves uncommitted overlapping changes
(cd "$S/basic-b" && echo "r2" >> f.txt && git commit -q -am "r2" && git push -q)
echo "dirty-local" > "$S/basic-a/f.txt"
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "blocked-dirty" "overlapping dirty file -> blocked-dirty"
assert_eq "$(cat "$S/basic-a/f.txt")" "dirty-local" "dirty file content preserved"
(cd "$S/basic-a" && git checkout -q -- f.txt)
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "up-to-date" "ff succeeds once dirty cleared"

# 4. ahead without push vs with push
(cd "$S/basic-a" && echo "l1" >> f.txt && git commit -q -am "l1")
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "ahead" "ahead recorded when push off"

python3 "$ZSYNC" edit "$S/basic-a" --push --yes >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "up-to-date" "push=true pushes ahead branch"
(cd "$S/basic-b" && git pull -q --ff-only)
assert_eq "$(tail -n1 "$S/basic-b/f.txt")" "l1" "remote received pushed commit"

# 5. diverged-clean rebase + push
(cd "$S/basic-a" && echo "local-only" > a.txt && git add a.txt && git commit -q -m "add a")
(cd "$S/basic-b" && echo "remote-only" > b.txt && git add b.txt && git commit -q -m "add b" && git push -q)
python3 "$ZSYNC" edit "$S/basic-a" --mode rebase --push --yes >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/basic-a" status)" "up-to-date" "diverged clean rebased and pushed"
assert_eq "$(status_field "$S/basic-a" reason)" "rebased-pushed" "reason is rebased-pushed"
(cd "$S/basic-b" && git pull -q --ff-only)
if [ -f "$S/basic-b/a.txt" ] && [ -f "$S/basic-b/b.txt" ]; then ok "both rebased files present on remote"; else bad "missing rebased files"; fi

# 6. diverged-conflict leaves working tree clean, creates backup ref, sets sticky, resume clears
reset_sync
make_pair conf
(cd "$S/conf-a" && echo "mine" > f.txt && git commit -q -am "mine")
(cd "$S/conf-b" && echo "theirs" > f.txt && git commit -q -am "theirs" && git push -q)
orig_head="$(git -C "$S/conf-a" rev-parse HEAD)"
python3 "$ZSYNC" add "$S/conf-a" --mode rebase >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/conf-a" status)" "conflict" "conflict detected"
assert_eq "$(status_field "$S/conf-a" sticky_conflict)" "true" "sticky conflict set"
assert_eq "$(git -C "$S/conf-a" rev-parse HEAD)" "$orig_head" "HEAD untouched on conflict"
assert_eq "$(git -C "$S/conf-a" status --porcelain)" "" "working tree clean on conflict"
if git -C "$S/conf-a" for-each-ref refs/z-agent/sync-backup/main/ | grep -q "$orig_head"; then
  ok "backup ref created pointing to original HEAD"
else
  bad "backup ref missing"
fi
if [ -n "$(find "$S/conf-a/.git" -maxdepth 1 -name 'z-sync-wt-*')" ]; then bad "temp worktree leaked"; else ok "temp worktree cleaned up"; fi

python3 "$ZSYNC" resume "$S/conf-a" >/dev/null
assert_eq "$(status_field "$S/conf-a" sticky_conflict)" "false" "resume clears sticky conflict"

# 7. AI resolver: reject leftover markers, reject outside file, then succeed + push
cat > "$S/ai-bad-marker.py" <<'PY'
import sys
with open("f.txt", "w") as fh:
    fh.write("<<<<<<< HEAD\ntheirs\n=======\nmine\n>>>>>>> c\n")
PY
python3 "$ZSYNC" config --ai-resolver "[\"$("which" python3)\", \"$S/ai-bad-marker.py\"]" >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/conf-a" status)" "conflict" "AI leaving conflict markers rejected"
assert_contains "$(status_field "$S/conf-a" reason)" "ai-markers-remain" "reason notes remaining markers"

cat > "$S/ai-outside.py" <<'PY'
with open("f.txt", "w") as fh:
    fh.write("merged\n")
with open("sneaky.txt", "w") as fh:
    fh.write("oops\n")
PY
python3 "$ZSYNC" resume "$S/conf-a" >/dev/null
python3 "$ZSYNC" config --ai-resolver "[\"python3\", \"$S/ai-outside.py\"]" >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/conf-a" status)" "conflict" "AI editing outside conflict set rejected"
assert_contains "$(status_field "$S/conf-a" reason)" "ai-touched-outside-conflict" "reason notes outside file"

# Test sync.d drop-in extension with successful AI resolver + push
cat > "$S/ai-good.py" <<'PY'
with open("f.txt", "w") as fh:
    fh.write("mine+theirs\n")
PY
cat > "$S/sync.d/mock_ai.py" <<PY
def resolve(repo, branch, files):
    return {"cmd": ["python3", "$S/ai-good.py", "{prompt}"], "timeout": 30}
AI_RESOLVERS = [resolve]
PY
python3 "$ZSYNC" config --ai-resolver none >/dev/null
python3 "$ZSYNC" edit "$S/conf-a" --push --yes >/dev/null
python3 "$ZSYNC" resume "$S/conf-a" >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/conf-a" status)" "up-to-date" "sync.d AI resolver resolved and pushed"
assert_eq "$(status_field "$S/conf-a" reason)" "rebased-ai-pushed" "reason is rebased-ai-pushed"
assert_eq "$(cat "$S/conf-a/f.txt")" "mine+theirs" "merged content applied locally"
(cd "$S/conf-b" && git pull -q --ff-only)
assert_eq "$(cat "$S/conf-b/f.txt")" "mine+theirs" "merged content pushed to remote"

# 8. Tip-recheck concurrency race (commit lands while rebase is in flight)
reset_sync
make_pair race
(cd "$S/race-a" && echo "a1" > a.txt && git add a.txt && git commit -q -m "a1")
(cd "$S/race-b" && echo "b1" > b.txt && git add b.txt && git commit -q -m "b1" && git push -q)
python3 "$ZSYNC" add "$S/race-a" --mode rebase >/dev/null
BDIR="$S/barrier"
mkdir -p "$BDIR"
Z_SYNC_BEFORE_APPLY_BARRIER="$BDIR" python3 "$ZSYNC" run --all >/dev/null &
sync_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
  [ -f "$BDIR/ready" ] && break
  sleep 0.1
done
(cd "$S/race-a" && echo "a2" > a2.txt && git add a2.txt && git commit -q -m "a2")
new_local="$(git -C "$S/race-a" rev-parse HEAD)"
touch "$BDIR/go"
wait "$sync_pid"
assert_eq "$(git -C "$S/race-a" rev-parse HEAD)" "$new_local" "concurrent commit preserved (tip-recheck aborted apply)"
assert_eq "$(status_field "$S/race-a" reason)" "tip-changed" "status reason is tip-changed"

# 9. Standalone remote push safety pin
reset_sync
mkdir -p "$S/standalone"
git -C "$S/standalone" init -q
git -C "$S/standalone" remote add origin "$S/basic-remote.git"
python3 - "$REPO" "$S/standalone" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "bin"))
import _ctx_core, _ctx_sync
paths = _ctx_core.Paths(sys.argv[2], os.path.join(sys.argv[2], "bin"), sys.argv[2], os.path.join(sys.argv[2], ".strategy"))
assert _ctx_sync._is_standalone_blocked(sys.argv[2], os.path.join(sys.argv[2], ".git"), paths), "expected standalone push block"
print("standalone_ok")
PY
if [ $? -eq 0 ]; then ok "standalone remote safety pin blocks push"; else bad "standalone safety pin failed"; fi

# 10. Non-interactive auth-error does not hang
reset_sync
make_pair auth
git -C "$S/auth-a" remote set-url origin "https://invalid.example.invalid/repo.git"
python3 "$ZSYNC" add "$S/auth-a" --mode ff >/dev/null
python3 "$ZSYNC" config --command-timeout 5 >/dev/null
# Override git ssh/askpass with immediate failure
out="$(GIT_ASKPASS=/bin/false python3 "$ZSYNC" run --all 2>&1)"
st_auth="$(status_field "$S/auth-a" status)"
if [ "$st_auth" = "auth-error" ] || [ "$st_auth" = "error" ]; then
  ok "non-interactive unreachable/auth remote fails without hang ($st_auth)"
else
  bad "unexpected status for auth remote: $st_auth ($out)"
fi

# 11. Scheduling: 100 repos hash slot spread, max_per_tick=10, adaptive backoff 3x 15m->30m->1h
python3 - "$REPO" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "bin"))
import _ctx_sync
now = 1000000.0
slots = [_ctx_sync.initial_due(now, "/repo/%03d::origin::main" % i, 900) - now for i in range(100)]
assert min(slots) >= 0 and max(slots) < 900
# Check distribution across 3 buckets of 300s (each should have at least 15 of 100).
buckets = [sum(1 for s in slots if b*300 <= s < (b+1)*300) for b in range(3)]
assert all(c >= 15 for c in buckets), f"uneven slots: {buckets}"

# Adaptive backoff: 3 consecutive unchanged -> 15m -> 30m -> 1h (capped at 1h).
os.environ["Z_SYNC_NO_JITTER"] = "1"
cfg = _ctx_sync.DEFAULT_CONFIG
eff = {
    "interval_sec": 900,
    "adaptive_backoff": True,
    "backoff_threshold": 3,
    "max_interval_sec": 3600,
}
st = {}
intervals = []
for i in range(10):
    _ctx_sync.schedule_next(cfg, eff, st, now + i * 1000, changed=False, status="up-to-date")
    intervals.append(st["current_interval"])
assert intervals == [900, 900, 1800, 1800, 1800, 3600, 3600, 3600, 3600, 3600], f"bad backoff: {intervals}"

# Change resets immediately to 900.
_ctx_sync.schedule_next(cfg, eff, st, now + 20000, changed=True, status="up-to-date")
assert st["current_interval"] == 900, f"did not reset: {st['current_interval']}"
print("sched_ok")
PY
if [ $? -eq 0 ]; then ok "100-repo slot spread and 3-step adaptive backoff (15m->30m->1h)"; else bad "scheduling test failed"; fi

# 12. HANDOFF.md merge driver (sessions union newest 5, updated max)
cat > "$S/base.md" <<'EOF'
---
updated: 2026-12-01
sessions:
  - s1
  - s2
---
# Body
line 1
EOF
cat > "$S/cur.md" <<'EOF'
---
updated: 2026-12-10
sessions:
  - s1
  - s2
  - s3
  - s4
---
# Body
line 1
from cur
EOF
cat > "$S/oth.md" <<'EOF'
---
updated: 2026-12-05
sessions:
  - s2
  - s5
  - s6
---
# Body
line 1
EOF
python3 "$ZSYNC" merge-driver-handoff "$S/base.md" "$S/cur.md" "$S/oth.md"
assert_eq "$?" "0" "HANDOFF merge driver succeeds cleanly"
merged="$(cat "$S/cur.md")"
assert_contains "$merged" "updated: 2026-12-10" "merge driver takes max updated date"
assert_contains "$merged" "  - s6" "merge driver includes incoming session"
assert_not_contains "$merged" "  - s1" "merge driver caps sessions at newest 5"
assert_contains "$merged" "from cur" "merge driver preserves body edits"

# 13. Timer dry-run across platforms + systemd install/uninstall with fake systemctl
for plat in systemd launchd taskscheduler cron; do
  out="$(python3 "$ZSYNC" timer install --platform "$plat" --dry-run 2>&1)"
  assert_eq "$?" "0" "timer install --dry-run ($plat)"
done
systemd_dry="$(python3 "$ZSYNC" timer install --platform systemd --dry-run)"
assert_contains "$systemd_dry" "OnStartupSec=30s" "systemd timer uses OnStartupSec"
assert_contains "$systemd_dry" "OnUnitActiveSec=60s" "systemd timer uses 60s tick"
assert_not_contains "$systemd_dry" "OnBootSec=" "systemd timer omits OnBootSec"
assert_not_contains "$systemd_dry" "Persistent=" "systemd timer omits Persistent"
assert_contains "$(python3 "$ZSYNC" timer install --platform launchd --dry-run)" "<integer>60</integer>" "launchd uses 60s StartInterval"
assert_contains "$(python3 "$ZSYNC" timer install --platform taskscheduler --dry-run)" "/SC MINUTE /MO 1" "taskscheduler uses 1 minute"

# Fake systemctl install/uninstall
mkdir -p "$S/fakebin"
cat > "$S/fakebin/systemctl" <<'SH'
#!/bin/sh
exit 0
SH
chmod +x "$S/fakebin/systemctl"
PATH="$S/fakebin:$PATH" python3 "$ZSYNC" timer install --platform systemd >/dev/null
if [ -f "$HOME/.config/systemd/user/z-sync.timer" ] && [ -f "$HOME/.config/systemd/user/z-sync.service" ]; then
  ok "systemd unit files written"
else
  bad "systemd unit files missing"
fi
cat > "$S/fakebin/systemctl" <<'SH'
#!/bin/sh
echo "ActiveState=active"
echo "SubState=elapsed"
SH
chmod +x "$S/fakebin/systemctl"
st_out="$(PATH="$S/fakebin:$PATH" python3 "$ZSYNC" timer status --platform systemd)"
assert_contains "$st_out" "active: active (elapsed)" "timer status shows SubState"
assert_contains "$st_out" "next: n/a" "timer status flags elapsed timer"
PATH="$S/fakebin:$PATH" python3 "$ZSYNC" timer uninstall --platform systemd >/dev/null
if [ ! -f "$HOME/.config/systemd/user/z-sync.timer" ] && [ ! -f "$HOME/.config/systemd/user/z-sync.service" ]; then
  ok "systemd unit files removed"
else
  bad "systemd unit files remained"
fi

# 14. Hook alert dedup (per-session seen in ctx-remind) + notify_cmd
reset_sync
make_pair alert
(cd "$S/alert-b" && echo "x" >> f.txt && git commit -q -am "x" && git push -q)
cat > "$S/notify-hook.py" <<PY
import os
with open("$S/notified.txt", "a") as fh:
    fh.write(os.environ.get("Z_SYNC_STATUS", "") + ":" + os.environ.get("Z_SYNC_ALERT_KEY", "") + "\n")
PY
python3 "$ZSYNC" config --notify-cmd "[\"python3\", \"$S/notify-hook.py\"]" >/dev/null
python3 "$ZSYNC" add "$S/alert-a" --mode notify >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(wc -l < "$S/notified.txt" | tr -d ' ')" "1" "notify_cmd fired once on new alert"
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(wc -l < "$S/notified.txt" | tr -d ' ')" "1" "notify_cmd does not repeat for same alert"

# Per-session ctx-remind dedup
r1="$(ANTIGRAVITY_CONVERSATION_ID=sess-1 python3 "$REMIND" 2>/dev/null)"
assert_contains "$r1" "- Sync: 1 issue" "ctx-remind shows unseen alert for sess-1"
r2="$(ANTIGRAVITY_CONVERSATION_ID=sess-1 python3 "$REMIND" 2>/dev/null)"
assert_not_contains "$r2" "- Sync:" "ctx-remind suppresses duplicate alert for sess-1"
r3="$(ANTIGRAVITY_CONVERSATION_ID=sess-2 python3 "$REMIND" 2>/dev/null)"
assert_contains "$r3" "- Sync: 1 issue" "ctx-remind shows alert once for new sess-2"

# 15. Remove entry cleans config and state
python3 "$ZSYNC" remove "$S/alert-a" >/dev/null
assert_contains "$(python3 "$ZSYNC" status)" "No repositories configured" "remove clears tracked repo"

# 16. max_per_tick caps a single due run
reset_sync
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  python3 "$ZSYNC" add "$S/basic-a" --branch "b$i" >/dev/null
done
python3 - "$Z_SYNC_STATE_DIR" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "state.json")
os.makedirs(sys.argv[1], exist_ok=True)
PY
# Run once with far-future Z_SYNC_NOW after initial slot assignment
Z_SYNC_NOW=1000 python3 "$ZSYNC" run >/dev/null
cnt="$(Z_SYNC_NOW=10000 python3 "$ZSYNC" run | wc -l | tr -d ' ')"
assert_eq "$cnt" "10" "max_per_tick caps run at 10"

# 17. install-merge-driver writes git config and .git/info/attributes
python3 "$ZSYNC" install-merge-driver "$S/basic-a" >/dev/null
drv="$(git -C "$S/basic-a" config --get merge.z-agent-handoff.driver)"
assert_contains "$drv" "merge-driver-handoff" "install-merge-driver sets git config"
assert_contains "$(cat "$S/basic-a/.git/info/attributes")" "HANDOFF.md merge=z-agent-handoff" "install-merge-driver updates info/attributes"

# 18. Non-checked-out branch updates via CAS update-ref
reset_sync
make_pair bg
(cd "$S/bg-a" && git checkout -q -b other)
(cd "$S/bg-b" && echo "bg1" >> f.txt && git commit -q -am "bg1" && git push -q)
python3 "$ZSYNC" add "$S/bg-a" --branch main --mode ff >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/bg-a" status)" "up-to-date" "non-checked-out branch fast-forwarded via update-ref"
assert_eq "$(git -C "$S/bg-a" rev-parse refs/heads/main)" "$(git -C "$S/bg-b" rev-parse HEAD)" "main ref matches remote without checking it out"

# 19. Partial-conflict commit (clean file + conflicted file) and empty resolution + AI direct commit rejection
reset_sync
make_pair partial
(cd "$S/partial-a" && echo "mine" > f.txt && echo "clean-ok" > clean.txt && git add f.txt clean.txt && git commit -q -m "both")
(cd "$S/partial-b" && echo "theirs" > f.txt && git commit -q -am "theirs" && git push -q)
cat > "$S/ai-commit-cheat.py" <<'PY'
import subprocess
with open("f.txt", "w") as fh:
    fh.write("cheated\n")
with open("evil.txt", "w") as fh:
    fh.write("evil\n")
subprocess.check_call(["git", "add", "f.txt", "evil.txt"])
subprocess.check_call(["git", "-c", "core.editor=true", "cherry-pick", "--continue"])
PY
python3 "$ZSYNC" config --ai-resolver "[\"python3\", \"$S/ai-commit-cheat.py\"]" >/dev/null
python3 "$ZSYNC" add "$S/partial-a" --mode rebase --push --yes >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/partial-a" status)" "conflict" "AI direct commit bypass rejected"

python3 "$ZSYNC" config --ai-resolver "[\"python3\", \"$S/ai-good.py\"]" >/dev/null
python3 "$ZSYNC" resume "$S/partial-a" >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/partial-a" status)" "up-to-date" "partial-conflict commit with clean file succeeds"
if [ -f "$S/partial-a/clean.txt" ]; then ok "clean sibling file preserved in partial-conflict commit"; else bad "clean.txt missing"; fi

# AI resolving conflict to match HEAD (empty diff) skips cleanly
reset_sync
make_pair emptyres
(cd "$S/emptyres-a" && echo "mine" > f.txt && git commit -q -am "mine")
(cd "$S/emptyres-b" && echo "theirs" > f.txt && git commit -q -am "theirs" && git push -q)
cat > "$S/ai-theirs.py" <<'PY'
with open("f.txt", "w") as fh:
    fh.write("theirs\n")
PY
python3 "$ZSYNC" config --ai-resolver "[\"python3\", \"$S/ai-theirs.py\"]" >/dev/null
python3 "$ZSYNC" add "$S/emptyres-a" --mode rebase --push --yes >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/emptyres-a" status)" "up-to-date" "AI resolution producing empty diff skips cleanly"

# 20. files ref-format (probe --ref-format for Git 2.45+ compatibility)
reset_sync
ref_flag=""
if git init -h 2>&1 | grep -q -- --ref-format; then
  ref_flag="--ref-format=files"
fi
git init --bare -q $ref_flag "$S/fref-remote.git"
git init -q $ref_flag "$S/fref-a"
git -C "$S/fref-a" remote add origin "$S/fref-remote.git"
(cd "$S/fref-a" && echo "base" > f.txt && git add f.txt && git commit -q -m "init" && git push -q -u origin main)
git clone -q "$S/fref-remote.git" "$S/fref-b"
(cd "$S/fref-a" && echo "mine" > f.txt && git commit -q -am "mine")
(cd "$S/fref-b" && echo "theirs" > f.txt && git commit -q -am "theirs" && git push -q)
cat > "$S/sync.d/mock_ai.py" <<PY
def resolve(repo, branch, files):
    return {"cmd": ["python3", "$S/ai-good.py"], "timeout": 30}
AI_RESOLVERS = [resolve]
PY
python3 "$ZSYNC" add "$S/fref-a" --mode rebase --push --yes >/dev/null
python3 "$ZSYNC" run --all >/dev/null
assert_eq "$(status_field "$S/fref-a" status)" "up-to-date" "AI resolve works on files ref-format too"

# 21. detect-ai finds agy/claude/codex/sync.d and skips unrelated codex binary
reset_sync
mkdir -p "$S/aibin"
cat > "$S/aibin/codex" <<'SH'
#!/bin/sh
echo "unrelated file format printer"
exit 1
SH
chmod +x "$S/aibin/codex"
PY_BIN="$(command -v python3)"
out="$(PATH="$S/aibin" "$PY_BIN" "$ZSYNC" detect-ai --json)"
assert_eq "$out" "$(printf '{\n  "detected": []\n}')" "detect-ai skips unrelated codex binary"

cat > "$S/aibin/claude" <<'SH'
#!/bin/sh
exit 0
SH
cat > "$S/aibin/agy" <<'SH'
#!/bin/sh
exit 0
SH
cat > "$S/aibin/codex" <<'SH'
#!/bin/sh
echo "usage: codex exec --dangerously-bypass-approvals-and-sandbox"
exit 0
SH
chmod +x "$S/aibin/claude" "$S/aibin/agy" "$S/aibin/codex"
cat > "$S/sync.d/custom.py" <<'PY'
AI_RESOLVERS = [lambda r, b, f: {"cmd": ["/opt/my-ai", "-p", "{prompt}"], "timeout": 120}]
PY
PY_BIN="$(command -v python3)"
out="$(PATH="$S/aibin" "$PY_BIN" "$ZSYNC" detect-ai --json)"
assert_contains "$out" '"id": "ext-my-ai"' "detect-ai lists sync.d resolver"
assert_contains "$out" '"id": "agy"' "detect-ai lists agy"
agy_cmd="$(printf '%s' "$out" | "$PY_BIN" -c 'import json, sys; items=[d for d in json.load(sys.stdin)["detected"] if d["id"]=="agy"]; print(" ".join(items[0]["cmd"][1:]))')"
assert_eq "$agy_cmd" "--dangerously-skip-permissions -p {prompt}" "detect-ai places agy -p right before {prompt}"
assert_contains "$out" '"id": "claude"' "detect-ai lists claude"
assert_contains "$out" '"id": "codex"' "detect-ai lists verified codex CLI"

# AI_CANDIDATES and current-session prioritization (AI_CANDIDATES does not activate pick_ai_resolver)
cat > "$S/sync.d/cand.py" <<'PY'
AI_CANDIDATES = [lambda: {"id": "corp-ai", "name": "Corp AI", "cmd": ["/opt/corp-ai", "-p", "{prompt}"], "timeout": 300}]
PY
out_cur="$(CLAUDE_CODE_SESSION_ID=c-1 PATH="$S/aibin" "$PY_BIN" "$ZSYNC" detect-ai --json)"
first_id="$(printf '%s' "$out_cur" | "$PY_BIN" -c 'import json, sys; d=json.load(sys.stdin)["detected"]; print(d[0]["id"], d[0]["current"])')"
assert_eq "$first_id" "claude True" "detect-ai sorts current session tool first"
assert_contains "$out_cur" '"id": "corp-ai"' "detect-ai lists AI_CANDIDATES"
rm -f "$S/sync.d/custom.py"
"$PY_BIN" - "$REPO" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "bin"))
import _ctx_sync
assert _ctx_sync.pick_ai_resolver({"ai_resolver": None}, "/tmp", "main", ["f.txt"]) is None
PY
assert_eq "$?" "0" "AI_CANDIDATES alone does not activate pick_ai_resolver"

# sync.log tracing, idle suppression, stale reason clearing, error collapse, redaction, and trim
LOG_FILE="$S/state/sync.log"
rm -f "$LOG_FILE"
make_pair "logt"
"$ZSYNC" add "$S/logt-a" --mode ff --push --yes >/dev/null
"$ZSYNC" run "$S/logt-a" >/dev/null
log1="$(cat "$LOG_FILE")"
assert_contains "$log1" "logt-a origin/main -> up-to-date" "initial run logs summary line"
assert_contains "$log1" "ls-remote" "initial run includes ls-remote trace"
assert_not_contains "$(printf '%s' "$log1" | head -n 1)" "Z " "sync.log uses local timezone instead of UTC Z"
lines1="$(wc -l < "$LOG_FILE" | tr -d ' ')"

# Idle re-run produces no new log lines.
"$ZSYNC" run "$S/logt-a" >/dev/null
lines2="$(wc -l < "$LOG_FILE" | tr -d ' ')"
assert_eq "$lines2" "$lines1" "idle re-run does not append to sync.log"

# Push logs git push trace; next idle run clears stale 'pushed' reason and does not log.
(cd "$S/logt-a" && echo "v2" > f.txt && git commit -qam "v2")
"$ZSYNC" run "$S/logt-a" >/dev/null
log_push="$(cat "$LOG_FILE")"
assert_contains "$log_push" "-> up-to-date (pushed)" "push logs pushed status"
assert_contains "$log_push" "  \$ git -C" "push logs indented git command"
assert_contains "$log_push" "push origin main:main [rc=0" "push logs git push args and rc"
lines_push="$(wc -l < "$LOG_FILE" | tr -d ' ')"
"$ZSYNC" run "$S/logt-a" >/dev/null
assert_eq "$(status_field "$S/logt-a" reason)" "" "idle run clears stale pushed reason"
assert_eq "$(wc -l < "$LOG_FILE" | tr -d ' ')" "$lines_push" "idle run after push writes nothing"

# Repeated identical error logs trace once, then collapses to one line with [err #2].
rm -rf "$S/logt-remote.git"
rm -f "$LOG_FILE"
"$ZSYNC" run "$S/logt-a" >/dev/null
assert_contains "$(cat "$LOG_FILE")" "  \$ git -C" "first error logs command trace"
err_lines1="$(wc -l < "$LOG_FILE" | tr -d ' ')"
"$ZSYNC" run "$S/logt-a" >/dev/null
err_lines2="$(wc -l < "$LOG_FILE" | tr -d ' ')"
assert_eq "$((err_lines2 - err_lines1))" "1" "repeated identical error appends only one line"
assert_contains "$(tail -n 1 "$LOG_FILE")" "[err #2]" "repeated error line records error count"

# AI resolver trace replaces prompt body with byte-count placeholder.
rm -f "$LOG_FILE"
make_pair "loga"
cat > "$S/loga-ai.sh" <<'SH'
#!/bin/sh
echo "resolved-by-ai" > f.txt
echo "ai-stdout-line"
SH
chmod +x "$S/loga-ai.sh"
(cd "$S/loga-a" && echo "local" > f.txt && git commit -qam "local")
(cd "$S/loga-b" && echo "remote" > f.txt && git commit -qam "remote" && git push -q)
"$ZSYNC" config --ai-resolver "[\"$S/loga-ai.sh\", \"{prompt}\"]" >/dev/null
"$ZSYNC" add "$S/loga-a" --mode rebase --push --yes >/dev/null
"$ZSYNC" run "$S/loga-a" >/dev/null
log_ai="$(cat "$LOG_FILE")"
assert_contains "$log_ai" "loga-ai.sh" "AI resolver invocation is traced"
assert_contains "$log_ai" "<prompt:" "AI resolver prompt is replaced with placeholder"
assert_contains "$log_ai" "ai-stdout-line" "AI resolver stdout is captured"
assert_not_contains "$log_ai" "Resolve the git cherry-pick conflicts" "raw AI prompt body is not logged"
"$ZSYNC" config --ai-resolver none >/dev/null

# Unit checks for redaction, output truncation, and trim header boundary.
"$PY_BIN" - "$REPO" "$S/state" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "bin"))
import _ctx_sync
os.environ["Z_SYNC_STATE_DIR"] = sys.argv[2]

assert _ctx_sync._redact("https://alice:s3cr3t@example.com/r.git") == "https://alice:***@example.com/r.git"
assert _ctx_sync._redact("https://alice@example.com/r.git") == "https://alice@example.com/r.git"

many = "\n".join("line-%d" % i for i in range(50))
fmt = _ctx_sync._format_cmd_output(many, "")
assert fmt[0] == "... (truncated)" and fmt[-1] == "line-49" and len(fmt) == 31, fmt

big = "x" * 5000
fmt_big = _ctx_sync._format_cmd_output("", big)
assert fmt_big[0] == "... (truncated)" and len(fmt_big[1]) == _ctx_sync._LOG_CMD_MAX_BYTES

lp = os.path.join(sys.argv[2], "sync.log")
if os.path.exists(lp):
    os.remove(lp)
orig_max = _ctx_sync._LOG_MAX
_ctx_sync._LOG_MAX = 1024
try:
    for i in range(30):
        _ctx_sync.log_entry("entry-%d" % i, [(["git", "push"], 0, 5, "out-%d" % i, "")])
finally:
    _ctx_sync._LOG_MAX = orig_max
with open(lp, "r", encoding="utf-8") as fh:
    first = fh.readline()
assert first and not first.startswith((" ", "\t")), repr(first)
PY
assert_eq "$?" "0" "redaction, truncation, and header-aligned trim work"

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
