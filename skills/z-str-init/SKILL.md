---
name: z-str-init
description: >-
  Initialize strategy data (OKRs, deadlines, non-goals, growth rubric) from plain text, pasted
  notes, .md/.csv file paths, or interactive Q&A. Use only when the user invokes
  /z-str-init [file-or-notes] or $z-str-init [file-or-notes].
disable-model-invocation: true
---

# z-str-init

Initialize the strategy data repository behind `~/.config/z-agent/.code/.strategy` (default `~/z-agent-data/strategy`).
Works in any session, with or without `agent-context`.

## Supported Inputs

The user may invoke this command in any of three ways (in Claude Code, arguments arrive on the `ARGUMENTS:` line):

1. **No arguments**: run a brief interactive interview to select active layers and collect details.
2. **Plain text / pasted notes**: extract goals, priorities, deadlines, non-goals, and growth criteria from the pasted text.
3. **File path(s) (`.md`, `.csv`, `.txt`, etc.)**: read the given file(s), normalize them into the standard schema below, and optionally archive unmodified copies under `raw/`.

## Steps

1. Check `~/.config/z-agent/.code/.strategy`:
   - If `.strategy` is not linked yet, ask the user for the strategy directory path using a multiple-choice question tool (Antigravity `ask_question`, Claude Code `AskUserQuestion`, Codex `request_user_input`, each requiring at least two options) with Option 1 `(Recommended) ~/z-agent-data/strategy` and Option 2 `Cancel` (the user may provide another path via `Other`), then run `~/.config/z-agent/bin/ctx-setup --strategy <path>`.
   - If `STRATEGY.md` already exists and is non-empty, tell the user and suggest `/z-str-update` instead unless they explicitly want to overwrite it.
2. Determine which layers to activate (`active_layers` in `STRATEGY.md` frontmatter):
   - `okr`: Company / Team / Personal goals or OKRs (`okr/YYYY-qN.md`). Omit empty hierarchy levels.
   - `promo`: Role-profile or growth rubric checklist (`promo/checklist.md`). Skip if not applicable.
   - `deadlines`: Hard milestones and gate dates (`## Deadlines & Gates` in `STRATEGY.md`).
   - `non_goals`: Explicit out-of-scope or deferral rules (`## Non-Goals` in `STRATEGY.md`).
   - If the user did not supply inputs yet, ask which layers to enable and collect the details concisely.
   - Write the chosen layers as a list, e.g. `active_layers: [okr, deadlines]`. An empty list `[]` turns every layer off.
3. Normalize inputs into the standard files inside `.strategy`:
   - `STRATEGY.md` (**under 60 lines**): frontmatter (`as_of`, `review_by`, `active_layers`, `okr_file`, `promo_file`) plus concise summary sections (`## Goal`, `## Focus This Quarter`, `## Deadlines & Gates`, `## Non-Goals`, `## Growth Focus`). Follow `~/.config/z-agent/.code/_template_strategy/STRATEGY.md`.
     Write frontmatter values without quotes (`review_by: 2027-01-05`, `okr_file: okr/2026-q4.md`), and keep the section of every listed layer (`deadlines` needs `## Deadlines & Gates`, `non_goals` needs `## Non-Goals`).
   - `okr/YYYY-qN.md` (if `okr` active): standardize each item with `ID | Priority (P0/P1/P2) | Owner | Deadline | Success Signal`.
   - `promo/checklist.md` (if `promo` active): standardize as a Markdown table `| ID | Criterion | Delta (Δ) |` using `rp:<ID>` so `ctx-impact --gaps` parses it automatically.
   - `principles.local.md` (optional): add only organization- or user-specific rules (e.g., internal tracker link formats). Universal principles live in `~/.config/z-agent/.code/_template_strategy/principles.md`.
   - `history/YYYY-MM-DD-init.md`: append-only log recording initial setup and verbatim user inputs.
4. Show the drafted `STRATEGY.md` and file list to the user for confirmation before committing.
5. Commit inside the strategy repo (resolve the `~/.config/z-agent/.code/.strategy` symlink target, then run `git -C <strategy-dir> add -A` and `git -C <strategy-dir> commit -m "strategy: initialize"`), verify `~/.config/z-agent/bin/str-status` runs cleanly, and remind the user to enable the `strategy` rule module (`~/.config/z-agent/bin/ctx-install --with strategy`) if not enabled yet.
