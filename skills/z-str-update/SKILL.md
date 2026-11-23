---
name: z-str-update
description: >-
  Update strategy data (OKRs, quarter rollover, deadlines, non-goals, growth rubric) from plain
  text, pasted notes, or .md/.csv file paths without deleting past quarters. Use only when the
  user invokes /z-str-update [file-or-notes] or $z-str-update [file-or-notes].
disable-model-invocation: true
---

# z-str-update

Update existing strategy files behind `~/.config/z-agent/.code/.strategy` while preserving past-quarter records and decision history.

## Supported Inputs

Accepts plain text / pasted notes, `.md`/`.csv`/`.txt` file paths, or no arguments (interactive prompt asking what changed).

## Steps

1. Run `~/.config/z-agent/.code/bin/str-status` to inspect the current strategy state.
   - If `STRATEGY.md` does not exist yet, stop and direct the user to run `/z-str-init`.
2. Determine the requested change from the arguments or by asking the user:
   - **Quarter rollover / OKR update**: create a new `okr/YYYY-qN.md` (**never delete prior quarter files**), archive raw CSV/docs under `okr/raw/` if provided, and update `okr_file`, `as_of`, `review_by`, and `## Focus This Quarter` in `STRATEGY.md`.
   - **Deadlines / Non-Goals / Layers**: update `STRATEGY.md` (keeping it under 60 lines) and `active_layers` as needed. Every listed layer keeps its section (`deadlines` needs `## Deadlines & Gates`, `non_goals` needs `## Non-Goals`); `[]` turns every layer off.
   - **Growth rubric**: update the `promo_file` table (`| ID | Criterion | Delta (Δ) |`) and preserve raw snapshots under `promo/raw/` if supplied.
   - **Org-specific rules**: update `principles.local.md`.
   - In every case, write frontmatter values without quotes (`review_by: 2027-01-05`, `okr_file: okr/2026-q4.md`).
3. Append a concise summary (with verbatim user instructions) to `.strategy/history/YYYY-MM-DD-<slug>.md` (append-only, one file per day).
4. Show the diff summary to the user, confirm, and commit inside the strategy repo.
5. Re-run `~/.config/z-agent/.code/bin/str-status` to confirm zero warnings and valid file references.
