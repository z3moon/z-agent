---
name: z-str-review
description: >-
  Review progress against strategy goals, aggregate landed impact, and identify missing growth
  rubric evidence (ctx-impact --gaps). Read-only. Use on /z-str-review, $z-str-review, or for
  weekly/quarterly reviews and promotion prep.
---

# z-str-review

Generate an honest, evidence-based progress and gap review from strategy data and recorded impact. Read-only; modifies no files.

## Steps

1. Run `~/.config/z-agent/.code/bin/str-status`.
   - If strategy is not initialized, tell the user to run `/z-str-init` and stop.
2. If context workspaces exist (`~/.config/z-agent/.code/.context/workspaces`, or `~/.config/z-agent/.code/workspaces` in standalone mode), run:

   ```bash
   ~/.config/z-agent/.code/bin/ctx-impact --by kr
   ~/.config/z-agent/.code/bin/ctx-impact --by rp
   ~/.config/z-agent/.code/bin/ctx-impact --gaps
   ```

   If the user gave a date range (`--since YYYY-MM-DD`), pass it through. If `agent-context` is not in use, review directly against `STRATEGY.md`, `okr_file`, and `promo_file`.
3. Synthesize a concise report:
   - **Goal progress**: measured vs. estimated landed impact per active goal ID, plus goals with zero recorded evidence.
   - **Deadlines & freshness**: overdue or upcoming gates (`review_by` or <= 14 days).
   - **Growth rubric gaps**: unaddressed `Δ` items from `promo_file` (when `promo` is active) and concrete upcoming opportunities to fill them without inflating scope.
4. Never fabricate or exaggerate evidence; explicitly distinguish measured impact, estimated impact, and unverified work.
