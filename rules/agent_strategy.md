---
trigger: always_on
description: "Standalone strategy module for z-agent. Loads goal, OKR, deadline, non-goal, and growth-rubric guidance in any session (with or without agent-context)."
---

# Agent Strategy (z-agent)

Standalone strategy guidance for coding and planning sessions. Applies in **any session** (including directories where `ctx-start` skips), whenever `~/.config/z-agent/.code/.strategy/STRATEGY.md` exists.

## Session Start

1. Check whether `~/.config/z-agent/.code/.strategy/STRATEGY.md` exists.
   - If it does not exist, stay quiet: do not ask about OKRs, KRs, or promotion criteria.
   - If `ctx-start` already printed the strategy summary and listed strategy files under `Files to read` in this session, follow that list without duplicating reads.
2. Otherwise (standalone session without active context), read:
   - `~/.config/z-agent/.code/.strategy/STRATEGY.md`
   - `~/.config/z-agent/.code/_template_strategy/principles.md` (or `.strategy/principles.md` if customized)
   - `~/.config/z-agent/.code/.strategy/principles.local.md` (if it exists)
   - Keep reads lightweight: open files referenced by `okr_file` / `promo_file` only on demand, and never read `raw/` unless an explicit local principle requires it.

## During Work

- For non-trivial tasks, apply the working principles: confirm the target goal before starting, compare options on goal impact, push back on `Non-Goals` or misaligned work, and report completion with measured vs. estimated evidence.
- A `[z-agent turn]` reminder may repeat the goal and focus on each user turn. Unless the reply is trivial, check it against them before answering. End every reply, trivial or not, with the `z-agent:` status line it gives (unless a later `Status line:` from `ctx-start` or `ctx-init --off` supersedes it for that turn), and follow any `- Language:` line it includes.
- Strategy data is **read-only** during regular work. Update it only when the user invokes `/z-str-init` or `/z-str-update` (or explicitly asks to edit strategy files).
- When writing to an `agent-context` repo (`HANDOFF.md`, `history/`), record IDs only (`KR...`, `G...`, `rp:...`), never strategy descriptions or private details.

## Strategy Skills

- `/z-str-init` (`$z-str-init` in Codex): initialize strategy data from plain text, `.md`/`.csv` files, or Q&A (user-invoked only).
- `/z-str-update`: update OKRs, deadlines, non-goals, or rubric without deleting past quarters (user-invoked only).
- `/z-str-next`: prioritize what to work on next by priority and deadline.
- `/z-str-review`: review goal progress and missing rubric evidence (`ctx-impact --gaps`).
- `/z-str-check [task or file]`: audit a proposed task or design against goals and non-goals.
