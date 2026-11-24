---
name: z-str-next
description: >-
  Prioritize what to work on next using active strategy goals, deadlines, non-goals, and (when
  available) open agent-context branches. Read-only. Use on /z-str-next, $z-str-next, or when the
  user asks what to work on next.
---

# z-str-next

Recommend the top 1–3 highest-leverage next tasks based on strategy data and active work. Read-only; modifies no files.

## Steps

1. Run `~/.config/z-agent/.code/bin/str-status`.
   - If strategy is not initialized, tell the user to run `/z-str-init` and stop.
2. Read `~/.config/z-agent/.code/.strategy/STRATEGY.md` and (on demand) the file referenced by `okr_file`.
3. If context workspaces exist (`~/.config/z-agent/.code/.context/workspaces`, or `~/.config/z-agent/.code/workspaces` in standalone mode) or the current directory has an active context, run `~/.config/z-agent/.code/bin/ctx-backlog --all` for not-started candidates (priority, goal, and `checked:` date of each backlog item), and inspect open branch `TODO.md` / `HANDOFF.md` summaries for work in progress. Flag a candidate with an old `checked:` date as needing confirmation that it still applies. Skip cleanly if `agent-context` is not in use.
4. Rank candidate actions using the core priority rule:
   - Owned P0 > named P0 > other P0 > P1 > P2, breaking ties by nearest hard deadline (`Deadlines & Gates`).
   - Respect `hygiene` (security, reliability, deadline blockers) without downplaying it; filter out `Non-Goals`.
5. Output a concise ranked list (top 1–3 items), citing each item's goal ID, deadline, and why it outranks alternatives. Follow any organization-specific goal formatting in `~/.config/z-agent/.code/.strategy/principles.local.md`.
