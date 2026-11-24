---
workspace: {{WORKSPACE}}
branch_dir: {{BRANCH_DIR}}
branch: {{BRANCH}}
bug: {{BUG}}
issue: {{ISSUE}}
metrics: []
tier: lite
status: active
created: {{CREATED}}
updated: {{CREATED}}
sessions: []
worktrees:
  - {{HOST}}: {{WORKTREE}}
---

<!--
  Single entry point for new sessions. Full rules are in ~/.config/z-agent/.code/AGENTS.md.
  - Overwrite in place. Limit 150 lines excluding frontmatter (target 60 to 80). Keep the section structure.
  - Put narratives and failure logs in history/ and link to them here.
  - Update whenever a verified conclusion lands, right before a long build or test, or when a design decision changes.
  - ctx-save updates `updated:` automatically. Do not edit it by hand.
-->

## Goals & Metrics

<!-- Three lines. Use goal and rp IDs only (definitions live in ~/.config/z-agent/.code/.strategy). Match frontmatter `metrics:`.
     Use hygiene for security or stability work with no matching KR. Confirm with the user before starting; leave blank and do not ask about KRs without a strategy layer. -->
- Metrics:
- Expected effect:
- Verification:

## Current Status

<!-- One paragraph describing where things stand now. -->
Work has not started yet.

## Next Steps

<!-- Pointer to the top items in TODO.md. Do not copy task text here. -->
See [TODO.md](TODO.md).

## Confirmed Decisions

<!-- One line per item. Put rationale, alternatives, and reversal cost under `## ✓ Decision:` in history/, and link here.
     - D<n> One-line summary → [YYYY-MM-DD](history/YYYY-MM-DD-slug.md) -->

## Dead Ends / Do Not Do

<!-- Failed attempts. Repeating the same dead end in a new session is the costliest failure mode.
     One line per item. Put details under `## ✗ Dead End:` in history/, and link here.
     - One-line warning → [YYYY-MM-DD](history/YYYY-MM-DD-slug.md) -->

## Key Files & Symbols

<!-- - `path/to/file.cpp`: one line on why it matters -->

## Repro & Verify Commands

<!-- Exact build and test commands including filters.
     Rediscovering these every session is the largest fixed waste. -->

```bash
```
