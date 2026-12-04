---
name: z-fix
description: >-
  Fix one issue (GitHub issue URL or another tracker link) or one task described
  in plain text end to end in the current session, following the shared task-core
  procedure: analyze, brief the user, plan, fix, verify, get a cold review,
  commit locally, and report. Use when the user invokes /z-fix, or asks to fix a
  single issue or task in this session with that procedure.
---

# z-fix

This session owns one issue or task end to end. Use `/z-fix-fanout` instead when several issues should each get their own worktree and session.

## Procedure

1. **Identify the task.** The text after the command is the task.
   - A GitHub issue URL (`github.com/<owner>/<repo>/issues/N`): read it with `gh issue view <url>`.
   - Another tracker link: read it with the tool or rule the user has set up for that tracker. If none exists, ask the user to paste the issue text.
   - Plain text: the text itself is the task. Keep the user's wording when you refer to it later.
   - No text, or more than one independent task: ask the user which single task to take. Suggest `/z-fix-fanout` for several.
2. **Read** `~/.config/z-agent/.code/prompts/task-core.md` and follow it. The values below are the delegation brief it refers to.

## Delegation Brief

- Task: the issue or task from step 1, in the current repository.
- Report to: the user in this session.
- Step 2 checkpoint (briefing): one message to the user before planning. Write it so the user can judge the situation from this message alone.
  - What the problem is: concrete symptoms and reproduction conditions
  - Why it matters: who is affected, when, and what breaks
  - Root cause: what you verified in code during step 1 (files and functions) and where the task description differs
  - Proposed fix: tradeoffs and a recommendation when there are several options, otherwise the plan
  - Decisions needed from the user: if none, say so and proceed immediately
- When stuck: ask the user, only after the briefing.
- Commit trailer: follow the repository's conventions and the user's commit message rules for referencing the issue. Plain-text tasks get no issue trailer.
- Write boundary: the current repository checkout, plus files the agent instructions in effect require you to update (for example agent-context files).
