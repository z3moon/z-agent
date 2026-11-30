---
name: z-str-check
description: >-
  Audit a proposed task, idea, or design document against active strategy goals, non-goals,
  deadlines, and growth criteria. Read-only. Use on /z-str-check [task or file], $z-str-check, or
  when the user asks whether a task aligns with their goals.
---

# z-str-check

Perform a focused strategic sanity check on a proposed task or design before committing effort. Works in any session (with or without `agent-context`). Read-only; modifies no files.

## Steps

1. Run `~/.config/z-agent/.code/bin/str-status`.
   - If `STRATEGY.md` does not exist, tell the user to run `/z-str-init` first and stop.
2. Identify the target to audit (in order of precedence):
   - **Explicit argument**: a task description or file/design-doc path given after `/z-str-check` (in Claude Code, on the `ARGUMENTS:` line). Read the file if a path is given.
   - **Current conversation / active context**: if no argument was passed, check the ongoing proposal in this conversation and (if present) the active context's `HANDOFF.md`, `TODO.md`, and any backlog item files (`B<n>-*.md`) this context took on.
   - **Insufficient data**: if no argument, no proposal in the conversation, and no active context exist, **do not guess** — stop and ask the user for a one-line task description or design doc path.
3. Read `~/.config/z-agent/.code/.strategy/STRATEGY.md`, working principles (`~/.config/z-agent/.code/.strategy/principles.md` if customized, otherwise `~/.config/z-agent/.code/_template_strategy/principles.md`), `~/.config/z-agent/.code/.strategy/principles.local.md` (if present), and on-demand `okr_file` / `promo_file`.
4. Report a direct, honest assessment covering:
   - **Goal alignment**: which active goal ID (or `hygiene`) this moves, or state plainly if it maps to none.
   - **Non-Goals & deadline risk**: whether it violates `Non-Goals` or crowds out an imminent deadline.
   - **Pushback & cheaper alternatives**: if a simpler approach achieves the same impact (or if the work should be deferred), say so clearly.
   - **Growth opportunity (optional)**: note a meaningful `rp:` ID only if the work naturally creates durable evidence.
