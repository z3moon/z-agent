#!/usr/bin/env bash
# Check public documentation links, heading anchors, subdirectory README coverage,
# template cleanliness, English-only prose, Mermaid fences, and prompt minimums.
#
# Usage  tests/test_docs.sh
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
REPO="${CTX_TEST_REPO:-$SRC}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

check_links() {
  python3 - "$1" "${2:-repo}" <<'PY'
import os, re, sys

root = os.path.realpath(sys.argv[1])
mode = sys.argv[2]
if mode == "walk":
    docs = []
    for dirpath, _, filenames in os.walk(root):
        for fn in sorted(filenames):
            if fn.endswith(".md"):
                docs.append(os.path.relpath(os.path.join(dirpath, fn), root))
else:
    docs = [
        "README.md",
        "SETUP.md",
        "AGENTS.md",
        "bin/README.md",
        "rules/README.md",
        "skills/README.md",
        "tests/README.md",
    ]

def strip_fences(text):
    out = []
    fence = None
    for line in text.splitlines():
        m = re.match(r"^\s*(`{3,}|~{3,})", line)
        if m:
            tok = m.group(1)
            rest = line[m.end():]
            if fence is None:
                if tok[0] == "`" and "`" in rest:
                    out.append(line)
                    continue
                fence = tok
                out.append("")
                continue
            elif tok[0] == fence[0] and len(tok) >= len(fence) and not rest.strip():
                fence = None
                out.append("")
                continue
        out.append("" if fence is not None else line)
    return "\n".join(out)

def gh_slug(heading):
    # Match github-slugger for ASCII Markdown headings, preserving consecutive spaces as hyphens.
    s = heading.strip()
    s = re.sub(r"`([^`]*)`", r"\1", s)
    s = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", s)
    s = s.lower()
    s = re.sub(r"[^\w\s-]", "", s)
    return s.replace(" ", "-")

def heading_slugs(path):
    counts = {}
    slugs = set()
    with open(path, encoding="utf-8") as f:
        text = strip_fences(f.read())
    for line in text.splitlines():
        m = re.match(r"^#{1,6}\s+(.+?)\s*#*$", line)
        if not m:
            continue
        base = gh_slug(m.group(1))
        n = counts.get(base, 0)
        counts[base] = n + 1
        slugs.add(base if n == 0 else f"{base}-{n}")
    return slugs

slug_cache = {}
errors = []
link_re = re.compile(r"(?<!!)\[[^\]]+\]\(([^)\s]+)\)")

for rel in docs:
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        errors.append(f"missing doc: {rel}")
        continue
    with open(path, encoding="utf-8") as f:
        body = strip_fences(f.read())
    for lineno, line in enumerate(body.splitlines(), 1):
        # Replace code spans with a token so `[`code`](link)` stays checked while `` `[a](b)` `` is ignored.
        cleaned = re.sub(r"`[^`]*`", "CODE", line)
        for m in link_re.finditer(cleaned):
            raw = m.group(1)
            if re.match(r"^(?:https?|mailto|file):", raw, re.I):
                continue
            target_part, _, frag = raw.partition("#")
            if target_part:
                target_path = os.path.normpath(os.path.join(os.path.dirname(path), target_part))
            else:
                target_path = path
            if not os.path.exists(target_path):
                errors.append(f"{rel}:{lineno}: broken link {raw}")
                continue
            if frag:
                if not os.path.isfile(target_path):
                    errors.append(f"{rel}:{lineno}: anchor on non-file {raw}")
                    continue
                if target_path not in slug_cache:
                    slug_cache[target_path] = heading_slugs(target_path)
                if frag not in slug_cache[target_path]:
                    errors.append(f"{rel}:{lineno}: broken anchor #{frag} in {os.path.relpath(target_path, root)}")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"checked {len(docs)} docs")
PY
}

# Self-check link validator catches broken files, code-labeled links, and broken anchors.
mkdir -p "$S/bad"
printf '# Top\n[missing](nope.md)\n[`code`](nope2.md)\n[bad-frag](#missing-heading)\n`[ignored](skip.md)`\n' > "$S/bad/a.md"
out=$(check_links "$S/bad" walk 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'broken link nope.md' <<<"$out" \
   && grep -q 'broken link nope2.md' <<<"$out" \
   && grep -q 'broken anchor #missing-heading' <<<"$out" \
   && ! grep -q 'skip.md' <<<"$out"; then
  ok "link checker self-check catches broken files, code-labeled links, and anchors"
else
  bad "link checker self-check rc=$rc out=[$out]"
fi

# 1. Required docs exist and _template_* directories stay free of README.md.
good=1
for f in README.md SETUP.md AGENTS.md bin/README.md rules/README.md skills/README.md tests/README.md; do
  [ -f "$REPO/$f" ] || good=0
done
for d in "$REPO"/_template_*; do
  [ -d "$d" ] || continue
  [ ! -e "$d/README.md" ] || good=0
done
if [ $good -eq 1 ]; then
  ok "required docs exist and _template_* dirs have no README.md"
else
  bad "required docs or _template_* README check failed"
fi

# 2. All relative Markdown links and anchors resolve.
out=$(check_links "$REPO" 2>&1); rc=$?
if [ $rc -eq 0 ]; then
  ok "all relative Markdown links and anchors resolve ($out)"
else
  bad "broken documentation links:"$'\n'"$out"
fi

# 3. Subdirectory READMEs stay in sync with files in bin/, rules/, skills/, and tests/.
out=$(python3 - "$REPO" <<'PY'
import os, re, sys

repo = sys.argv[1]
errors = []

def read(rel):
    with open(os.path.join(repo, rel), encoding="utf-8") as f:
        return f.read()

bin_doc = read("bin/README.md")
actual_bin = {
    name for name in os.listdir(os.path.join(repo, "bin"))
    if name not in ("README.md", "__pycache__") and not name.startswith(".")
}
for name in sorted(actual_bin):
    if f"`{name}`" not in bin_doc:
        errors.append(f"bin/README.md missing `{name}`")
for listed in sorted(set(re.findall(r"^\|\s*`([^`]+)`\s*\|", bin_doc, re.M))):
    if listed not in actual_bin:
        errors.append(f"bin/README.md lists unknown bin entry `{listed}`")

rules_doc = read("rules/README.md")
actual_rules = {
    name for name in os.listdir(os.path.join(repo, "rules"))
    if name.endswith(".md") and name.lower() != "readme.md"
}
for name in sorted(actual_rules):
    if f"`{name}`" not in rules_doc:
        errors.append(f"rules/README.md missing `{name}`")
for listed in sorted(set(re.findall(r"^\|\s*`([^`]+\.md)`\s*\|", rules_doc, re.M))):
    if listed not in actual_rules:
        errors.append(f"rules/README.md lists unknown rule `{listed}`")

skills_dir = os.path.join(repo, "skills")
skills_doc = read("skills/README.md")
actual_skills = {
    name for name in os.listdir(skills_dir)
    if os.path.isfile(os.path.join(skills_dir, name, "SKILL.md"))
}
for name in sorted(actual_skills):
    if f"`{name}`" not in skills_doc:
        errors.append(f"skills/README.md missing `{name}`")
for listed in sorted(set(re.findall(r"^\|\s*`(z-[a-z0-9-]+)`\s*\|", skills_doc, re.M))):
    if listed not in actual_skills:
        errors.append(f"skills/README.md lists unknown skill `{listed}`")

tests_dir = os.path.join(repo, "tests")
tests_doc = read("tests/README.md")
actual_tests = {
    name for name in os.listdir(tests_dir)
    if re.match(r"^test_.+\.sh$", name)
}
for name in sorted(actual_tests | {"run", "matrix.sh", "compare_bin.sh"}):
    if f"`{name}`" not in tests_doc:
        errors.append(f"tests/README.md missing `{name}`")
for listed in sorted(set(re.findall(r"`(test_[a-z0-9_]+\.sh)`", tests_doc))):
    if listed not in actual_tests:
        errors.append(f"tests/README.md lists unknown test `{listed}`")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"bin/rules/skills/tests coverage matched ({len(actual_skills)} skills, {len(actual_tests)} test suites)")
PY
2>&1); rc=$?
if [ $rc -eq 0 ]; then
  ok "subdirectory READMEs match bin/, rules/, skills/, and tests/ ($out)"
else
  bad "subdirectory README drift:"$'\n'"$out"
fi

# 4. Public docs, prompts, and skills contain no Hangul characters.
out=$(python3 - "$REPO" <<'PY'
import os, re, sys

repo = sys.argv[1]
docs = [
    "README.md",
    "SETUP.md",
    "AGENTS.md",
    "bin/README.md",
    "rules/README.md",
    "skills/README.md",
    "tests/README.md",
]
for top in ("prompts", "skills"):
    base = os.path.join(repo, top)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames.sort()
        for fn in sorted(filenames):
            if fn.endswith((".md", ".sh")):
                rel = os.path.relpath(os.path.join(dirpath, fn), repo)
                if rel not in docs:
                    docs.append(rel)
rx = re.compile(r"[\u1100-\u11ff\u3130-\u318f\uac00-\ud7a3]")
hits = []
for rel in docs:
    with open(os.path.join(repo, rel), encoding="utf-8") as f:
        for lineno, line in enumerate(f, 1):
            if rx.search(line):
                hits.append(f"{rel}:{lineno}: {line.strip()}")
if hits:
    print("\n".join(hits))
    sys.exit(1)
print(f"checked {len(docs)} files")
PY
2>&1); rc=$?
if [ $rc -eq 0 ]; then
  ok "zero Hangul characters in public docs, prompts, and skills ($out)"
else
  bad "Hangul found in public docs, prompts, or skills:"$'\n'"$out"
fi

# 5. Mermaid blocks in root README.md are closed, typed, and free of raw HTML tags.
out=$(python3 - "$REPO/README.md" <<'PY'
import re, sys

with open(sys.argv[1], encoding="utf-8") as f:
    lines = f.read().splitlines()

blocks = []
in_mermaid = False
cur = []
start_line = 0
for idx, line in enumerate(lines, 1):
    if not in_mermaid and re.match(r"^```mermaid\s*$", line):
        in_mermaid = True
        cur = []
        start_line = idx
    elif in_mermaid and re.match(r"^```\s*$", line):
        blocks.append((start_line, cur))
        in_mermaid = False
    elif in_mermaid:
        cur.append((idx, line))

errors = []
if in_mermaid:
    errors.append(f"unclosed mermaid block starting at line {start_line}")
if not blocks:
    errors.append("no mermaid blocks found in README.md")

valid_head = re.compile(r"^(?:flowchart|graph|sequenceDiagram|stateDiagram(?:-v2)?|classDiagram|erDiagram)\b")
html_tag = re.compile(r"</?[a-zA-Z][^>]*>")
for start, body in blocks:
    non_empty = [(ln, l.strip()) for ln, l in body if l.strip()]
    if not non_empty:
        errors.append(f"empty mermaid block at line {start}")
        continue
    if not valid_head.match(non_empty[0][1]):
        errors.append(f"line {non_empty[0][0]}: unsupported mermaid header '{non_empty[0][1]}'")
    for ln, txt in non_empty:
        if html_tag.search(txt):
            errors.append(f"line {ln}: raw HTML tag inside mermaid block: {txt}")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"validated {len(blocks)} mermaid blocks")
PY
2>&1); rc=$?
if [ $rc -eq 0 ]; then
  ok "README.md Mermaid blocks are valid ($out)"
else
  bad "README.md Mermaid check failed:"$'\n'"$out"
fi

# 6. Docs naming multiple-choice question tools state the two-option minimum and avoid lone Option 1 blocks.
check_prompt_options() {
  python3 - "$1" <<'PY'
import os, re, sys

root = os.path.realpath(sys.argv[1])
docs = []
for fn in ("README.md", "SETUP.md", "AGENTS.md"):
    if os.path.isfile(os.path.join(root, fn)):
        docs.append(fn)
for top in ("prompts", "rules", "skills"):
    base = os.path.join(root, top)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames.sort()
        for fn in sorted(filenames):
            if fn.endswith(".md"):
                docs.append(os.path.relpath(os.path.join(dirpath, fn), root))

def strip_fences(text):
    out = []
    fence = None
    for line in text.splitlines():
        m = re.match(r"^\s*(`{3,}|~{3,})", line)
        if m:
            tok = m.group(1)
            rest = line[m.end():]
            if fence is None:
                if tok[0] == "`" and "`" in rest:
                    out.append(line)
                    continue
                fence = tok
                out.append("")
                continue
            elif tok[0] == fence[0] and len(tok) >= len(fence) and not rest.strip():
                fence = None
                out.append("")
                continue
        out.append("" if fence is not None else line)
    return "\n".join(out)

tool_rx = re.compile(r"\b(?:ask_question|AskUserQuestion|request_user_input)\b")
min_rx = re.compile(r"\b(?:at least two options|two or more options|at least 2 options|2 or more options)\b", re.I)
opt1_rx = re.compile(r"\bOption 1\b")
opt2_rx = re.compile(r"\bOption 2\b")
opt1_item_rx = re.compile(r"^[ ]*(?:[-*+]|\d+\.)\s+Option 1\b")
heading_rx = re.compile(r"^#{1,6}\s")
item_rx = re.compile(r"^([ ]*)(?:[-*+]|\d+\.)\s")

checked = 0
errors = []
for rel in docs:
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        body = strip_fences(f.read())
    if not tool_rx.search(body):
        continue
    checked += 1
    if not min_rx.search(body):
        errors.append(f"{rel}: mentions a multiple-choice question tool without stating the two-option minimum")
    lines = body.splitlines()
    for i, line in enumerate(lines):
        if not opt1_rx.search(line):
            continue
        if opt2_rx.search(line):
            continue
        indent = len(line) - len(line.lstrip(" "))
        is_opt1_item = bool(opt1_item_rx.match(line))
        found = False
        for nxt in lines[i + 1:]:
            if not nxt.strip() or heading_rx.match(nxt) or opt1_rx.search(nxt):
                break
            m = item_rx.match(nxt)
            if m and (len(m.group(1)) < indent if is_opt1_item else len(m.group(1)) <= indent):
                break
            if opt2_rx.search(nxt):
                found = True
                break
        if not found:
            errors.append(f"{rel}:{i + 1}: Option 1 without matching Option 2 in the same prompt")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"checked {checked} prompt-tool docs")
PY
}

mkdir -p "$S/prompts_bad/skills/a" "$S/prompts_bad/skills/b" "$S/prompts_bad/skills/c" "$S/prompts_bad/skills/d" "$S/prompts_bad/skills/e" "$S/prompts_bad/skills/f"
printf 'Use `ask_question` to pick.\n' > "$S/prompts_bad/skills/a/SKILL.md"
printf 'Use `ask_question` (at least two options).\n1. First:\n   - Option 1: only\n2. Second:\n   - Option 2: wrong block\n' > "$S/prompts_bad/skills/b/SKILL.md"
printf '```text\nask_question\n- Option 1: fenced\n```\n' > "$S/prompts_bad/skills/c/SKILL.md"
printf 'Use `ask_question` (at least two options).\n- Option 1: one\n- Option 2: two\nPick Option 1 or Option 2 inline.\n' > "$S/prompts_bad/skills/d/SKILL.md"
printf 'Use `ask_question` (at least two options).\n- Option 1: first\n- Option 1: second\n- Option 2: for second\n' > "$S/prompts_bad/skills/e/SKILL.md"
printf '```inline```\nUse `ask_question` without minimum.\n' > "$S/prompts_bad/skills/f/SKILL.md"
out=$(check_prompt_options "$S/prompts_bad" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'skills/a/SKILL.md:.*two-option minimum' <<<"$out" \
   && grep -q 'skills/b/SKILL.md:3: Option 1 without matching Option 2' <<<"$out" \
   && grep -q 'skills/e/SKILL.md:2: Option 1 without matching Option 2' <<<"$out" \
   && grep -q 'skills/f/SKILL.md:.*two-option minimum' <<<"$out" \
   && ! grep -q 'skills/c/SKILL.md' <<<"$out" \
   && ! grep -q 'skills/d/SKILL.md' <<<"$out"; then
  ok "prompt-option checker self-check catches missing minimums and lone Option 1 blocks"
else
  bad "prompt-option checker self-check rc=$rc out=[$out]"
fi

out=$(check_prompt_options "$REPO" 2>&1); rc=$?
if [ $rc -eq 0 ] && ! grep -q '^checked 0 ' <<<"$out"; then
  ok "multiple-choice prompt docs enforce the two-option minimum ($out)"
else
  bad "multiple-choice prompt doc check failed:"$'\n'"$out"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
