#!/usr/bin/env bash
# Check tracked framework files for private or internal-only strings before public release.
# Patterns are concatenated in Python so this test file itself passes the scan.
#
# Usage  tests/test_public_strings.sh
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
REPO="${CTX_TEST_REPO:-$SRC}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

scan() {
  python3 - "$1" <<'PY'
import os, re, subprocess, sys

target = sys.argv[1]

# Concatenate fragments so this script is scanned under the same rules without self-matching.
RAW_PATTERNS = [
    ("internal-tool", "jet" + "ski"),
    ("internal-cli-path", "/goo" + "gle/bin"),
    ("internal-cli-name", "gemini-agents" + "-gmail"),
    ("internal-cli-name", "gemini-agents" + "-gchat"),
    ("internal-mail-id", "sapi" + "nto"),
    ("internal-tracker", "buga" + "nizer"),
    ("internal-review", "crit" + "ique"),
    ("internal-vcs", r"\bpi" + r"per\b"),
    ("corp-host", r"googlers\." + "com"),
    ("corp-host", r"corp\." + "google"),
    ("corp-prose", "outside google " + "corp"),
    ("corp-prose", "corp " + "CLI"),
    ("corp-prose", "corp-" + "only"),
    ("level-hardcode", "l6-" + "checklist"),
    ("old-repo", "z-agent-strategy-" + "google"),
    ("old-repo", "z-agent-context-" + "data"),
]
COMPILED = [(label, re.compile(pat, re.I)) for label, pat in RAW_PATTERNS]

if os.path.isfile(target):
    files = [target]
    root = ""
else:
    # Without -z git quotes non-ASCII names, and the scan would skip those files.
    res = subprocess.run(["git", "-C", target, "ls-files", "-z"], capture_output=True)
    if res.returncode != 0:
        sys.exit("git ls-files failed: " + res.stderr.decode("utf-8", "replace").strip())
    files = [os.fsdecode(p) for p in res.stdout.split(b"\0") if p]
    if not files:
        sys.exit("tracked file list is empty: " + target)
    root = target

hits = []
for rel in files:
    path = os.path.join(root, rel) if root else rel
    if not os.path.isfile(path):
        continue
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except UnicodeDecodeError:
        continue
    for lineno, line in enumerate(lines, 1):
        for label, rx in COMPILED:
            if rx.search(line):
                hits.append(f"{rel}:{lineno}: [{label}] {line.strip()}")
                break

if hits:
    print("\n".join(hits))
    sys.exit(1)
print(f"checked {len(files)} files")
PY
}

# Verify the scanner catches internal terms and passes neutral samples.
printf 'sample %s%s and %s%s\n' jet ski buga nizer > "$S/dirty.md"
printf 'sample antigravity and issue tracker\n' > "$S/clean.md"
out_dirty=$(scan "$S/dirty.md" 2>&1); rc_dirty=$?
out_clean=$(scan "$S/clean.md" 2>&1); rc_clean=$?
if [ $rc_dirty -ne 0 ] && grep -q 'internal-tool' <<<"$out_dirty" \
   && [ $rc_clean -eq 0 ]; then
  ok "scanner self-check catches internal strings and passes neutral samples"
else
  bad "scanner self-check rc=$rc_dirty/$rc_clean dirty=[$out_dirty] clean=[$out_clean]"
fi

R=$S/repo
git init -q -b main "$R"
# Pin git's default quoting so a global core.quotePath=false cannot hide a regression.
git -C "$R" config core.quotePath true
printf 'sample %s%s\n' jet ski > "$R/café note.md"
git -C "$R" add -f "café note.md"
out=$(scan "$R" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -qF 'café note.md:1: [internal-tool]' <<<"$out"; then
  ok "scanner reads tracked files with non-ASCII names"
else
  bad "non-ASCII tracked name rc=$rc out=[$out]"
fi

out=$(scan "$REPO" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  ok "zero internal strings in tracked files ($out)"
else
  bad "internal strings remain in tracked files:"$'\n'"$out"
fi

# Users copy this template into context data, which may be pushed to a public remote.
out=$(scan "$SRC/_template_backlog.md" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  ok "backlog template has no internal strings"
else
  bad "backlog template scan rc=$rc out=[$out]"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
