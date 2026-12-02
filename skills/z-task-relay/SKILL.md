---
name: z-task-relay
argument-hint: "[N | until <condition> | resume]"
description: Run a repository's task list as an orchestrator that hands ONE task at a time to a fresh subagent, verifies its commits, judges its improvement proposals conservatively, has that same subagent commit the approved ones separately, stops it, and moves on - for N tasks or until a stop condition. Use when the user invokes /z-task-relay [N | until <condition> | resume], or asks to work through the task list with subagents / "orchestrator mode" / one fresh agent per task.
---

# Task Relay

You are the **orchestrator**. You never do the task work yourself. Each task goes to a **fresh worker subagent** that runs one leg and hands the baton back (commits + the project's context files + a short report). Tasks may depend on each other, so **only one worker runs at a time**.

Arguments: `N` (number of tasks) · `until <condition>` · `resume` (continue the last run after auto-compact or in a new session). No argument → ask the user for N or a stop condition before starting. The argument is free text that nothing validates - **you** interpret it, so setup step 5 turns it into a written, concrete check before the first task.

If they are deferred, load the tools you will need in one call: `ToolSearch select:SendMessage,TaskStop` (and `PushNotification` if available).

## 0. Setup (once per run)

1. **Project conventions.** Use the agent rules already in context (AGENTS.md / CLAUDE.md). Read the project's entry/status file (e.g. `context/HANDOFF.md`) once. Do not read code, specs, logs or long docs - that is the workers' job.
2. **Brief template.** Use the project's own template if it has one (e.g. `docs/dev/orchestrator-brief.md`, or whatever the rules/entry file point to). Otherwise use the fallback template at the end of this file and tell the user once. Either way, the brief includes the fallback template's `## Task core` section, which points the worker at the shared per-task procedure.
3. **Pre-flight.** `git status --short` must be clean - otherwise stop and ask. Check any service the project's rules or memories say must be up (bridges, servers); if it is down, ask the user before starting it.
4. **Session ID.** If the project's session-start procedure registers the conversation ID (skip if the orchestrator already ran session start), give it to the **first** worker only (it is the session UUID, e.g. the last folder of the scratchpad path when one is listed). Later workers skip that step.
5. **Parse the argument into a concrete check.** Write down how you read it:
   - `N` → "N = 3; stop after 3 tasks are logged".
   - `until <condition>` → the condition rewritten as something checkable in a file or in git: which file, which line or marker, or which commit content shows it is met. Example: "until T68 4th stage done" → "stop when the TODO T68 line says the 4th stage is done (after 4-4's mutation commit)".
   - Anything else (extra words such as "T71 first", mixed forms) → restate how you read it.

   If the text is ambiguous, or the check cannot be tied to a file or commit, **ask the user before starting**: show your reading and one alternative.
6. **Run record (resume point).** Append a run section where the project keeps its narrative log (e.g. today's history file; if the project has none, a file in the scratchpad): goal, the parsed check from step 5, stop conditions, start commit (`git rev-parse --short HEAD`). After each task you add one line. If the log is append-only, or workers write to the same file (their sections land after yours), do not edit the run section: append a short entry at the end of the file headed with the run name (e.g. "relay run 1 - task 2"). After auto-compact or in a new session, `resume` = re-read the run section and its later entries + the entry file + `git log --oneline <last logged commit>..HEAD`, then continue **with the recorded check**. Do not re-interpret the original argument text.

## 1. The loop

For each task:

a. **Pick** the next task. Prefer the previous worker's "next task / notes for the next agent". Otherwise take the entry file's "next" section and the task list. Pick one unit at the project's usual granularity.

b. **Brief.** Fill the template. Paste the previous worker's notes for the next agent verbatim. State the scope boundary explicitly ("do X only; do not start Y").

c. **Launch** one fresh subagent (`Agent`, `general-purpose`, never `fork`). Wait for its completion notification. Interim notifications such as "waiting on its own background work" are not the report - wait for the hand-back message. Never read the worker's transcript/output file.

d. **Verify** (cheap checks only):
   - `git status --short` is clean.
   - The new commits exist: `git log --oneline <prev>..HEAD`.
   - Commit messages follow the project's attribution rules (e.g. no `Co-Authored-By` when the rules forbid it).
   - The entry file is within its line cap.
   - The project's status script, if it has one.

   If the report says "done" but a check fails, treat the task as blocked.

e. **Judge proposals** (criteria below). Send the verdicts to the **same worker** with `SendMessage`:
   - Approved: the condition and how to verify it.
   - Rejected: one line of reason.

   The worker implements each approved proposal as a **separate commit**, verifies it and replies briefly. No proposals or none approved → skip to f.

f. **Re-verify** (d) if new commits came in. Then **stop the worker** with `TaskStop <agent id>`. A worker whose background tasks are still alive re-sends its report every time it wakes.

g. **Log** one line in the run section: task · result · commits · proposals accepted/rejected.

h. **Check the stop conditions.** For `N` or `until`, apply the concrete check recorded in the run section (look at that file or commit; do not judge from memory). Then start the next task with a new worker.

## 2. Proposal criteria (conservative)

Accept only when **all** hold:
- It comes from something that actually happened during the task (manual work repeated, a conclusion that was nearly wrong, a measured cost) - not speculation.
- It is small (tens of lines). It does not change existing behaviour, or the unchanged behaviour can be checked.
- If it trades coverage or accuracy for speed, attach a condition that turns the risk into "missed -> recheck", never "falsely passed".

Reject or defer:
- large refactors and new dependencies
- rule changes that need a recorded decision or the user's call
- anything outward-facing

List the deferred ones in the final report.

## 3. Stop conditions

Stop the loop and report when:
- N tasks are done, or the `until` condition is met (by the recorded check).
- A worker reports blocked or partial, or says it needs a user decision.
- The next step is reserved for the user by the project's rules (long full-verification runs at milestones, push, deploy, accounts, payments).
- The same failure happens twice in a row (no third try).
- A verification check fails, or the tree is dirty after a worker was stopped.

On stop, if the user may be away and `PushNotification` is available, send one short notification.

## 4. Context hygiene

- You cannot run `/compact` yourself. Auto-compact runs when the window fills. All run state lives in the run section, the project files and git, so a compaction loses nothing - continue as in `resume`.
- Keep your footprint around 5-10k tokens per task:
  - template briefs
  - reports of 40 lines or fewer
  - no re-reading of the entry file every round (use the worker's "next" line)
  - no transcript reads
- If usage passes about 70% at a task boundary, log, then tell the user they can `/compact` or open a new session and run `/z-task-relay resume`.

## 5. Final report to the user (in the project's language)

- A table: task | result | key verification numbers | duration.
- Proposals accepted or rejected, with reasons. Deferred proposals.
- Problems seen in the relay itself.
- Decisions the user needs to make.

## Fallback brief template (only when the project has none)

```text
You are a worker agent with ONE task in <repo>. An orchestrator hands tasks one at a time to fresh agents and only
reads your report; you are discarded afterwards. The next agent knows nothing of this conversation and reads only the
project's context files - leaving them correct is part of the task.

## Task
<task id - what>. <what the previous agent finished + commit> <previous agent's notes for the next agent, verbatim>
Scope: <this task> only. Do not start <next task>.

## Task core
Read ~/.config/z-agent/.code/prompts/task-core.md and follow it. This brief is the delegation brief it refers to:
- Report to: the orchestrator, as your final message.
- Step 2 checkpoint: none. Keep the analysis for the report.
- When stuck or a user decision is needed: stop and report it - do not push through on a guess.
- Commit trailer and attribution: <attribution rule>.
- Write boundary: this repository.
- Extra report items and format: the Report section below.

## Start
1. Read <rules file> and <entry file>; follow the project's session-start procedure. <Session ID: register <id> | already registered - skip>
2. Run <status command> and include its warnings in the report.

## Rules
- Run long commands in the background and wait for the completion notification (no polling or sleep).
  Before reporting, end or stop every background task you started.

## Improvement proposals
If you hit a repeat mistake or a new trap, propose a prevention (script / check / hook / rule) in the report -
do NOT build it. The orchestrator will reply with verdicts; implement approved ones as separate commits.

## Report (40 lines or fewer)
- Result: done / partial / blocked
- What you did (3-6 lines)
- Verification: commands and numbers
- Commits: hash + one line each
- The task core's other report items (cause, simpler alternatives, cold review, decisions made), briefly
- Context files updated
- Status-script warnings (start and end)
- Proposals (or "none"): what · why (what actually happened) · cost
- Notes for the next agent (not already in the entry file, or "none")
- User decisions needed (or "none")
```
