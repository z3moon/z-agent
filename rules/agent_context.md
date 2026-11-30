---
trigger: always_on
description: "Persistent context protocol (agent-context) for coding sessions. Run ctx-start at session start and read .agent-context/HANDOFF.md from its output."
---

# Agent Context

Coding sessions use persistent context from z-agent so work carries over across sessions.
`~/.config/z-agent/.code` is a symlink to the installed z-agent clone. Run the paths below verbatim.

## When This Applies

agent-context is always active in a **git linked worktree**. For a main checkout, regular branch checkout, or non-git directory, it runs only where the user explicitly enabled it with `/z-ctx-on` (see the Dir Mode section below).
`ctx-start` decides applicability. If it prints `ctx-start: skip`, **ignore this entire rule for the session** (skip HANDOFF, `ctx-status`, and `sessions` updates). Do not ask the user about it.
If it prints `ctx-start: warning`, an ancestor directory has an active context or git refused the repository (e.g., dubious ownership) and this session is not attached; tell the user about the warning shown and ignore the rest of this rule for the session.

## Session Start (Required)

Subagents skip this section. If another agent launched you as a subagent and you report back to it, do not run `ctx-start`; the launching session handles startup, and your run would add your own ID to `sessions:`.
Use the context path and topic your caller gives you, and in dir mode pass that `--topic` to every `ctx-*` command.

If the context already contains a line starting with `[z-agent hook]`, the SessionStart hook already handled `ctx-start` for this session and its output follows that line (including `ctx-start: skip`).
In that case, do not run `ctx-start` again; use that output for the rest of step 1 and steps 2–3. Without that marker, start from step 1.

1. Run `~/.config/z-agent/.code/bin/ctx-start --session <conversation ID>` at the start of every session.
   Omit `--session` if the conversation ID is unknown. `ctx-start` writes the session ID to HANDOFF, so never edit it manually.
   Stop here if the output is `ctx-start: skip`. If it prints `ctx-start: warning`, report the warning shown (ancestor context or git ownership error) to the user and stop without attaching. If it stops because it could not detect the main branch of a new workspace, ask the user for the main branch name, run the `--main-branch` command shown in the output, and run `ctx-start` again.
   If the first line is `ctx-start: choose a topic`, `ctx-start: choose how to handle existing context`, `ctx-start: confirm switching topic`, or `ctx-start: confirm starting fresh`, follow the Choice Prompts section below first.
2. Read every file listed under `Files to read` in order to the end. Read `HANDOFF.md` **first, always**.
3. Apply the workspace `AGENTS.md` and lessons throughout the session, whether printed inline or moved to a file.
   If `ctx-status` reports promotion, cleanup, or stale candidates, report them to the user and ask for approval.

## Choice Prompts from ctx-start

When the first line is one of the prompts above, `ctx-start` has not bound or written anything yet. Hold the user's first request until this choice is resolved.

- `ctx-start: choose a topic` is dir mode. Present every topic from the output as an option, then proceeding without a topic as the last option. Put the topic matching the first request first; otherwise keep the top item (most recently updated) first.
  Let the user know they can create a new topic with `/z-ctx-on <topic>` (the model cannot invoke that skill). If the list is empty, tell the user that and offer only proceeding without a topic.
- `ctx-start: choose how to handle existing context` occurs when an unlinked worktree meets a context of the same name. Present the three options from the output in the same order; the first option is recommended.
- `ctx-start: confirm switching topic` occurs when this session is already bound to another topic. Report the current topic, the requested topic, and any uncommitted changes listed, then ask Yes or No.
- `ctx-start: confirm starting fresh` occurs when an unlinked worktree has no same-name context but an archived context matches its path or branch. Report the archived context, then ask Yes or No.

Ask using a multiple-choice question tool (Antigravity `ask_question`, Claude Code `AskUserQuestion`, Codex `request_user_input`), or a numbered list if none is available, and wait for the answer.
Once the user answers, run the command from the `Next:` line (substituting the chosen `<topic>`) or the chosen option's command.
For the option that archives the existing context, follow the Archiving section below, judging merged status against the existing context's branch rather than the current HEAD (ask the user if unsure).
For `ctx-start: confirm switching topic`, if the user chooses Yes, commit uncommitted changes in the old topic first using the shown `ctx-save` command (when dirty) and then run the `--rebind` command; if No, keep the current topic and run nothing.
For `ctx-start: confirm starting fresh`, if the user chooses Yes, run the `--existing fresh` command; if No, run nothing and work without a context this session.
For `ctx-start: choose a topic`, if the user proceeds without a topic, run the `--no-topic` command from the output. It prints `ctx-start: skip`, so ignore the rest of this rule for the session.
Use the resulting output to finish steps 2–3 of Session Start, then handle the held user request.

## Dir Mode

Dir mode applies to directories outside a linked worktree where the user enabled agent-context. One directory can have multiple topics, and a session binds to one topic at a time.

- Only the user enables dir mode or creates a topic with `/z-ctx-on [topic]`. Never enable it on the user's behalf.
  When an ancestor directory already has dir mode enabled, `/z-ctx-on` prompts before creating a nested workspace (`ctx-init: confirm nested workspace`).
  When the user asks to disable agent-context in this directory, use the `/z-ctx-off` skill.
- Once bound, `ctx-start` prints `Topic for this session: <topic>`. Pass `--topic <topic>` to every subsequent `ctx-*` command.
- A session that proceeded without a topic stays unattached. Later `ctx-start` runs print `ctx-start: skip`, and `ctx-*` commands that need a topic stop. If the user later asks to attach, run `ctx-start --session <conversation ID> --topic <topic>`.
- Read `.agent-context/` in this rule as `.agent-context/<topic>/`. Edit context files only under that directory.
- If you forget the active topic, run `ctx-status` without `--topic`. It prints the topic bound to the session ID (or the sole topic) and its path. If a `ctx-*` command stops because it cannot determine the topic, ask the user instead of guessing.
- If `ctx-save` reports unsaved changes in another topic, follow its message; ignore files this session did not edit.

## During Work

- Keep `HANDOFF.md` up to date continuously. Update it **during the session, not at the end**:
  (1) whenever you reach a verified conclusion, (2) right before a long build or test run, and (3) whenever a design decision changes.
- Keep narrative out of `HANDOFF.md`. Put narrative, rationale, and failure logs in `.agent-context/history/` and link to them from `HANDOFF.md`. Use one history file per day (`YYYY-MM-DD-<slug>.md`) and append on the same day.
- Before writing to `history/`, read the history section of `~/.config/z-agent/.code/AGENTS.md`
  (H1 summary, `## ✓ Decision: D<n> <title>` / `## ✗ Dead End:` markers, verbatim quotes of user instructions).
- Before the first file edit of any new work, add it to `TODO.md` (one line is enough for a small fix) and work from that list. Mark items `[x]` with the commit hash when done, and add follow-ups as you find them.
- Keep `TODO.md` as a list only. Each item exists in one file at a time.
- A `[z-agent turn]` reminder may arrive with each user turn. Unless the reply is trivial, check it against the goal and TODO state shown there. End every reply, trivial or not, with the `z-agent:` status line it gives; if a later `ctx-start` or `ctx-init --off` call in the same turn prints a `Status line:`, use that updated `z-agent:` line for the rest of the turn (or `z-agent: off` if the session archives its own context). If it includes a `- Language:` line, follow its reply language on every reply (except verbatim quotes, code/paths/commands, or explicit requests for another language) and its context language for new context writes (keeping script-parsed English headings/fields, original-language quotes, and existing `history/` unchanged).
- Worktrees and `/z-ctx-on` inherit global language defaults from `~/.config/z-agent/config.json` automatically; never ask about language during bootstrap. Change a workspace's language only when the user explicitly requests it, using `~/.config/z-agent/.code/bin/ctx-config --workspace --reply-lang <lang|auto> --context-lang <lang|auto>` (or `--unset reply|context|all`).
- The workspace backlog is one file per item in the workspace `_backlog/`. When starting an item, move it into this context with `~/.config/z-agent/.code/bin/ctx-backlog take B<n>`.
- Put working files worth keeping (repro/benchmark/verification scripts, data backing conclusions, reverted patches, reports, drafts) in `.agent-context/workfiles/` and link them from `history/` or `HANDOFF.md`. Everything in `workfiles/` is committed; keep throwaway scratch in `/tmp`, and exclude compiled outputs, one-command reproducible output, plain repo copies, and files over 5MB.
- If a `## ✗ Dead End:` also occurred on another branch or reflects a recurring environment/tool fact, propose promoting it to a workspace lesson (`_lessons/`). Follow the lessons section of `~/.config/z-agent/.code/AGENTS.md`, and do not write a lesson without user approval.
- Save context changes only with `~/.config/z-agent/.code/bin/ctx-save`. Never assemble raw git commands for the context repo.
- Full rules live in `~/.config/z-agent/.code/AGENTS.md`. Read it when needed.
- Context repos may be pushed to GitHub. Never copy private strategy-layer content (goal descriptions, promotion details); write IDs only.

## Archiving

When the user asks to archive (including in natural language), use the `/z-ctx-archive` skill. It holds the full procedure and safety checks for moving this session's worktree context or bound topic.
If the skill is not loaded in this session (e.g., started before installation), read and follow `~/.config/z-agent/.code/skills/z-ctx-archive/SKILL.md`. Never invoke `ctx-archive` without going through that procedure.

## Do Not

- Do not write outside the current branch directory (or bound topic directory in dir mode), including other workspaces, branches, or topics, without user approval.
- Do not create, edit, or drop workspace `_backlog/` items unless the user explicitly asks. Save each one with `ctx-save --backlog <file>`, and drop one with `ctx-backlog drop B<n> "<reason>"` instead of deleting it.
- Do not use `git log` to restore context. Read `history/` files instead.
- Do not apply agent-context commit message conventions to code repositories. Follow each repository's own rules.
- Do not self-promote tiers. Propose promotion and wait for user approval.
