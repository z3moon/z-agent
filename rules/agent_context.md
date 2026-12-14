---
trigger: always_on
description: "Persistent context protocol (agent-context) for coding sessions. Run ctx-start at session start and read the files it lists, starting with HANDOFF.md."
---

# Agent Context

Coding sessions use persistent context from z-agent so work carries over across sessions.
`~/.config/z-agent/.code` is a symlink to the installed z-agent clone, and `~/.config/z-agent/bin` holds its commands. Run the paths below verbatim, except in Git Bash on Windows, where every command in that directory, including those shown in skills, needs the `.cmd` suffix (`ctx-start.cmd`).
This rule covers session start and session-wide rules. When `ctx-start` attaches a context or asks for a choice, it lists the full protocol (`~/.config/z-agent/.code/rules/attached/agent_context.md`) under `Files to read`.

## When This Applies

agent-context is always active in a **git linked worktree**. For a main checkout, regular branch checkout, or non-git directory, it runs only where the user explicitly enabled it with `/z-ctx-on` (dir mode).
`ctx-start` decides applicability. If it prints `ctx-start: skip`, **skip agent-context startup and upkeep for the session** (skip HANDOFF, `ctx-status`, and `sessions` updates; the Every Session rules below still apply). Do not ask the user about it.
If it prints `ctx-start: warning`, an ancestor directory has an active context or git refused the repository (e.g., dubious ownership) and this session is not attached; tell the user about the warning shown and skip the rest of Session Start (the Every Session rules below still apply).

## Session Start (Required)

Subagents skip this section. If another agent launched you as a subagent and you report back to it, do not run `ctx-start`; the launching session handles startup, and your run would add your own ID to `sessions:`.
Use the context path and topic your caller gives you, and in dir mode pass that `--topic` to every `ctx-*` command. Read the full protocol file before editing context files.

If the context already contains a line starting with `[z-agent hook]`, the SessionStart hook already handled `ctx-start` for this session and its output follows that line (including `ctx-start: skip`).
In that case, do not run `ctx-start` again; use that output for the rest of step 1 and steps 2–3. Without that marker, start from step 1.

1. Run `~/.config/z-agent/bin/ctx-start --session <conversation ID>` at the start of every session.
   Omit `--session` if the conversation ID is unknown. `ctx-start` writes the session ID to HANDOFF, so never edit it manually.
   Stop here if the output is `ctx-start: skip`. If it prints `ctx-start: warning`, report the warning shown (ancestor context or git ownership error) to the user and stop without attaching. If it stops because it could not detect the main branch of a new workspace, ask the user for the main branch name, run the `--main-branch` command shown in the output, and run `ctx-start` again.
   If the first line is `ctx-start: choose a topic`, `ctx-start: choose how to handle existing context`, `ctx-start: confirm switching topic`, or `ctx-start: confirm starting fresh`, read the full protocol file it lists and follow its Choice Prompts section first.
2. Read every file listed under `Files to read` in order to the end. Read `HANDOFF.md` **first, always**. The list includes the full protocol file, which governs the rest of the session.
3. Apply the workspace `AGENTS.md` and lessons throughout the session, whether printed inline or moved to a file.
   If `ctx-status` reports promotion, cleanup, or stale candidates, report them to the user and ask for approval.

## Every Session

- Only the user enables dir mode or creates a topic with `/z-ctx-on [topic]`. Never enable it on the user's behalf.
- When the user asks to archive (including in natural language), use the `/z-ctx-archive` skill. If the skill is not loaded in this session (e.g., started before installation), read and follow `~/.config/z-agent/.code/skills/z-ctx-archive/SKILL.md`. Never invoke `ctx-archive` without going through that procedure.
- A `[z-agent turn]` reminder may arrive with each user turn. End every reply, trivial or not, with the `z-agent:` status line it gives; if a later `ctx-start` or `ctx-init --off` call in the same turn prints a `Status line:`, use that updated `z-agent:` line for the rest of the turn (or `z-agent: off` if the session archives its own context). If it includes a `- Language:` line, follow its reply language on every reply (except verbatim quotes, code/paths/commands, or explicit requests for another language) and its context language for new context writes (keeping script-parsed English headings/fields, original-language quotes, and existing `history/` unchanged).
- Worktrees and `/z-ctx-on` inherit global language defaults from `~/.config/z-agent/config.json` automatically; never ask about language during bootstrap. Change a workspace's language only when the user explicitly requests it, using `~/.config/z-agent/bin/ctx-config --workspace --reply-lang <lang|auto> --context-lang <lang|auto>` (or `--unset reply|context|all`).
- Workspace backlog (`_backlog/`), lessons (`_lessons/`), and workspace `AGENTS.md` live in z-agent and can be read without an attached context: run `ctx-backlog`, `ctx-lessons`, or `ctx-workspace` under `~/.config/z-agent/bin/` in a dir-mode directory or a git checkout with an existing workspace (or `ctx-backlog --all` from any directory). Do not create, edit, or drop `_backlog/` items or `_lessons/` unless the user explicitly asks (when the user starts an item in an attached context, run `ctx-backlog take B<n>` without asking); before any write, read `~/.config/z-agent/.code/AGENTS.md` and save via `ctx-save --backlog <file>`, `ctx-backlog drop B<n> "<reason>"`, or `ctx-save --lesson <file>` under the same `bin/` directory.
