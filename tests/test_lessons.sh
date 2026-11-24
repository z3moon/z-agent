#!/usr/bin/env bash
# Test _ctx_lessons.py condition evaluation, output rendering, and expired lesson detection.
#
# Usage  tests/test_lessons.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
EVAL="$BIN/_ctx_lessons.py"
OS=$(uname -s | tr '[:upper:]' '[:lower:]')
OTHER=$([ "$OS" = linux ] && echo darwin || echo linux)

R=$S/repo
git init -q -b main "$R"
git -C "$R" commit -q --allow-empty -m A
A=$(git -C "$R" rev-parse HEAD)
mkdir -p "$R/tools"; printf 'needle here\n' > "$R/tools/gen.py"
git -C "$R" add -A && git -C "$R" commit -q -m B
B=$(git -C "$R" rev-parse HEAD)

L=$S/lessons; mkdir -p "$L"
lesson() {
  local f="$L/$1" t="$2"; shift 2
  { echo "---"; echo "id: ${1%%:*}"; echo "applies_if:"; for c in "$@"; do echo "  - $c"; done
    echo "observed:"; echo "  - wt-x 2026-11-01"; echo "confirmed: 2026-11-01"; echo "---"
    echo "# $t"; echo; echo "body of $t"; } > "$f"
}
verdict() {
  local out; out=$(python3 "$EVAL" render "$L" "$R" --ref "$2")
  if grep -q "^### .* $1 · applies" <<<"$out"; then echo yes
  elif grep -q "^### .* $1 · unverified" <<<"$out"; then echo unknown
  elif grep -q "^- .* $1 (false" <<<"$out"; then echo no
  else echo missing; fi
}
expect() {
  local got; got=$(verdict "$2" "$3")
  if [ "$got" = "$4" ]; then ok "$1"; else bad "$1 (expected $4, got $got)"; fi
}

lesson t1.md T-has "tree_has: tools/gen.py"
lesson t2.md T-lacks "tree_lacks: tools/gen.py"
lesson t3.md T-grep "tree_grep: needle in tools/gen.py"
lesson t4.md T-grepbad "tree_grep: needle"
lesson t5.md T-contains "contains_commit: $B"
lesson t6.md T-lacksc "lacks_commit: $B"
lesson t7.md T-nosha "contains_commit: deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
lesson t8.md T-host "host_has: sh" "host_lacks: /no/such/file"
lesson t9.md T-hostno "host_has: /no/such/file"
lesson ta.md T-os "os: $OS"
lesson tb.md T-osno "os: $OTHER"
lesson tc.md T-kind "magic: x"
lesson td.md T-mixed "os: $OTHER" "tree_has: tools/gen.py"
printf -- '---\nid: TE\napplies_if: always\n---\n# T-always\n\nx\n' > "$L/te.md"
printf -- '---\nid: TF\n---\n# T-none\n\nx\n' > "$L/tf.md"

expect "tree_has at commit B"              T-has      "$B" yes
expect "tree_has at commit A"              T-has      "$A" no
expect "tree_lacks at commit A"            T-lacks    "$A" yes
expect "tree_grep matches"                 T-grep     "$B" yes
expect "tree_grep missing file at A"       T-grep     "$A" no
expect "tree_grep malformed is unverified" T-grepbad  "$B" unknown
expect "contains_commit true"              T-contains "$B" yes
expect "contains_commit false"             T-contains "$A" no
expect "lacks_commit true"                 T-lacksc   "$A" yes
expect "missing commit is unverified"      T-nosha    "$B" unknown
expect "host condition true"               T-host     "$B" yes
expect "host condition false"              T-hostno   "$B" no
expect "os true"                           T-os       "$B" yes
expect "os false"                          T-osno     "$B" no
expect "unknown condition is unverified"   T-kind     "$B" unknown
expect "always applies"                    T-always   "$A" yes
expect "missing applies_if is unverified"  T-none     "$B" unknown
expect "unreadable ref is unverified"      T-has      "no-such-ref" unknown

# Tree conditions read commits, not the working tree (sparse checkout safe).
rm "$R/tools/gen.py"
expect "evaluates commit even when missing from working tree" T-has HEAD yes
git -C "$R" checkout -q -- tools/gen.py

out=$(python3 "$EVAL" render "$L" "$R" --ref "$B")
if grep -q '^body of T-has$' <<<"$out" && grep -q '^body of T-nosha$' <<<"$out" \
   && ! grep -q '^body of T-osno$' <<<"$out" && grep -q 'not found in this repo' <<<"$out" \
   && grep -q '^source wt-x 2026-11-01 · confirmed 2026-11-01$' <<<"$out"; then
  ok "render output format"; else bad "render output format $out"; fi

# Expired candidates only include lessons whose tree condition is false.
out=$(python3 "$EVAL" expired "$L" "$R" --ref "$A")
if grep -q 'T-has' <<<"$out" && grep -q 'T-grep ' <<<"$out" && ! grep -q 'T-osno' <<<"$out" \
   && ! grep -q 'T-hostno' <<<"$out" && ! grep -q 'T-lacks ' <<<"$out" && grep -q 'T-mixed' <<<"$out"; then
  ok "expired candidates"; else bad "expired candidates $out"; fi

out=$(python3 "$EVAL" render "$S/none" "$R"); rc=$?
if [ $rc -eq 0 ] && [ -z "$out" ]; then ok "missing lessons dir prints nothing"; else bad "missing lessons dir rc=$rc $out"; fi

printf '\xef\xbb\xbf---\nid: TBOM\napplies_if: always\n---\n# T-bom\n\nbom body\n' > "$L/tbom.md"
expect "UTF-8 BOM lesson applies" T-bom "$B" yes

printf -- '---\nid: TBAD\napplies_if: always\n---\n# T-badutf8\n\ncaf\xe9 latin-1\n' > "$L/tbad.md"
ln -s /no/such/lesson.md "$L/tbroken.md"
out=$(python3 "$EVAL" render "$L" "$R" --ref "$B" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^### .* T-has · applies$' <<<"$out" \
   && grep -q '^### TBAD T-badutf8 · applies$' <<<"$out" \
   && grep -q '^### tbroken tbroken\.md · unverified (parse error:' <<<"$out" \
   && ! grep -q 'Traceback' <<<"$out"; then
  ok "non-UTF-8 and unreadable lessons keep sibling lessons and report parse error"
else
  bad "bad lessons render rc=$rc $out"
fi
out=$(python3 "$EVAL" expired "$L" "$R" --ref "$A" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'T-has' <<<"$out" && ! grep -q 'Traceback' <<<"$out"; then
  ok "expired check survives non-UTF-8 and unreadable lessons"
else
  bad "bad lessons expired rc=$rc $out"
fi

# tree_grep caching and timeout budget
L2=$S/lessons2; mkdir -p "$L2"
printf -- '---\nid: LG1\napplies_if:\n  - tree_grep: needle in tools/gen.py\n---\n# G-one\n\ng1\n' > "$L2/lg1.md"
printf -- '---\nid: LG2\napplies_if:\n  - tree_grep: needle in tools/gen.py\n---\n# G-two\n\ng2\n' > "$L2/lg2.md"
REAL_GIT=$(command -v git)
mkdir -p "$S/gbin"
cat > "$S/gbin/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  if [ "\$a" = grep ]; then
    echo grep >> "$S/grep.log"
    [ -z "\${FAKE_GREP_SLEEP-}" ] || sleep "\$FAKE_GREP_SLEEP"
    break
  fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$S/gbin/git"

rm -f "$S/grep.log" "$S/lcache.json"
out1=$(PATH="$S/gbin:$PATH" CTX_LESSON_CACHE="$S/lcache.json" python3 "$EVAL" render "$L2" "$R" --ref "$B" 2>&1); rc1=$?
out2=$(PATH="$S/gbin:$PATH" CTX_LESSON_CACHE="$S/lcache.json" python3 "$EVAL" expired "$L2" "$R" --ref "$B" 2>&1); rc2=$?
gcnt=$(wc -l < "$S/grep.log" 2>/dev/null | tr -d ' ')
if [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ "$gcnt" = "1" ] \
   && grep -q '^### LG1 G-one · applies$' <<<"$out1" && grep -q '^### LG2 G-two · applies$' <<<"$out1" \
   && [ -z "$out2" ]; then
  ok "tree_grep caches identical OID+needle within a run and across CTX_LESSON_CACHE"
else
  bad "tree_grep cache rc=$rc1/$rc2 gcnt=[$gcnt] out1=[$out1] out2=[$out2]"
fi

printf -- '---\nid: LG3\napplies_if:\n  - tree_grep: other in tools/gen.py\n---\n# G-three\n\ng3\n' > "$L2/lg3.md"
rm -f "$S/grep.log"
t0=$(date +%s)
out=$(PATH="$S/gbin:$PATH" FAKE_GREP_SLEEP=2 CTX_LESSON_TIMEOUT=0.25 CTX_LESSON_BUDGET=0.25 \
      python3 "$EVAL" render "$L2" "$R" --ref "$B" 2>&1); rc=$?
t1=$(date +%s)
gcnt=$(wc -l < "$S/grep.log" 2>/dev/null | tr -d ' ')
if [ $rc -eq 0 ] && [ $((t1 - t0)) -le 2 ] && [ "${gcnt:-0}" -eq 1 ] \
   && grep -q 'G-one · unverified (git grep timed out)' <<<"$out" \
   && grep -q 'G-three · unverified (.*timed out)' <<<"$out" \
   && ! grep -q 'git grep failed' <<<"$out"; then
  ok "timed-out tree_grep reports timeout and budget stops subsequent slow greps (${gcnt} call)"
else
  bad "tree_grep timeout rc=$rc dt=$((t1 - t0))s gcnt=[$gcnt] out=[$out]"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
