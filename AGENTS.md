# z-agent

A framework for persistent context handoff and strategy alignment across AI coding sessions. It works with plain `git worktree` in any terminal as well as worktree managers (herdr, Orca, etc.) and supports Antigravity, Claude Code, and Codex.

Finishing an issue often takes multiple sessions, and each new session starts without knowing prior decisions, dead ends, or strategic priorities.
This framework bridges that gap.

`~/.config/z-agent/.code` referenced here and in `rules/` is a symlink to the installed `z-agent` clone created by `ctx-install`.
Context data lives behind `.context` (default `~/z-agent-data/context`), and strategy data lives behind `.strategy` (default `~/z-agent-data/strategy`). If `.context` does not exist, the clone itself acts as the context repo; when that standalone clone has a git remote configured, `ctx-start`, `ctx-status`, `ctx-setup`, and context write commands emit a non-blocking warning recommending `ctx-setup --context <path>` so private context commits are not pushed to the code remote.
When asked to set up a new machine, follow [SETUP.md](SETUP.md).
Prerequisites are summarized at the top of `SETUP.md`.

---

## Core Principles

| # | Principle |
|---|---|
| P1 | **No narrative in HANDOFF.** Keep only status, next steps, guardrails, and links. Narrative belongs in `history/`. |
| P2 | **TODO is a list only; the backlog is one file per item.** Each item lives in exactly one place. When starting a backlog item, *move* its file from `_backlog/` into the branch directory with `ctx-backlog take` (never copy). |
| P3 | **history is immutable.** Never edit existing history files; append only. |
| P4 | **Default to the `lite` tier.** Reach `full` only through `ctx-promote`. |
| P5 | **Scripts compute numbers and checks.** Never rely on LLM memory for counts, cursors, or conditions. |
| P6 | **Never use `git log` to restore context.** Git is for recovery and auditing; always read `history/*.md`. |
| P7 | **Never write outside the current branch directory.** Editing another workspace or branch requires user approval. |

---

## Directory Layout

```
~/.config/z-agent/.code/           Installed clone
├── AGENTS.md                      This file: single source of truth for rules
├── SETUP.md                       New-machine setup procedure and prerequisites
├── CLAUDE.md                      Claude Code entry point (imports AGENTS.md)
├── .context -> <context repo>     Gitignored. Default ~/z-agent-data/context (linked by ctx-setup --context)
├── .strategy -> <strategy repo>   Gitignored. Optional, default ~/z-agent-data/strategy (linked by ctx-setup --strategy)
├── bin/                           ctx-* and str-status scripts
├── prompts/                       Shared prompt procedures referenced by skills (task-core.md)
├── rules/                         Global rule sources (symlinked by ctx-install; optional modules only when enabled)
│   └── attached/                  Protocol read only after ctx-start attaches or prompts (never symlinked)
├── skills/                        Skill sources: z-ctx-*, z-str-*, z-fix, z-fix-fanout, z-task-relay, z-sync, z-gauntlet-loop (symlinked by ctx-install)
├── _template_workspace/           Workspace bootstrap template
├── _template_branch_lite/         Branch bootstrap template (default)
├── _template_branch_full/         Extra directories added on promotion
├── _template_strategy/            Strategy core principles and starter templates
├── _template_lesson.md            Workspace lesson template
├── _template_backlog.md           Workspace backlog item template
└── workspaces/                    Context data (lives in the .context repo)
    └── <workspace>/               Path-based name, e.g. ~/dev/my-app -> dev-my-app (see Workspace Names)
        ├── workspace.json         Owner path (~-relative), main_branch, and optional reply_language/context_language
        ├── AGENTS.md              Workspace-specific instructions only (build/test commands, conventions)
        ├── _backlog/              Cross-branch backlog, one B<n>-<slug>.md per item not yet started
        ├── _lessons/              Cross-branch conditional lessons, one per file, injected when conditions match
        ├── _archive/              Merged or abandoned branches
        └── <branch_dir>/          Worktree directory basename, or topic name in dir mode
            ├── HANDOFF.md         Single entry point for every new session
            ├── TODO.md
            ├── B<n>-<slug>.md     Backlog items this context took on (optional)
            ├── history/           YYYY-MM-DD-<slug>.md
            ├── workfiles/         Preserved working files (all committed)
            └── (full) 01_research/ 02_analysis/ 03_design/ 04_plan/ 05_decision/
```

Worktree and dir-mode bindings live out-of-tree in `~/.local/state/z-agent/links.json` (keyed by NFC-normalized canonical path, never committed).
The one thing z-agent writes inside a target tree is a `.z-context` shortcut symlink at a linked worktree's root, pointing to its context directory. Every attached `ctx-start` creates or repairs it after listing `/.z-context` in the shared `info/exclude`, and `ctx-archive` removes it (the exclude line stays). Nothing reads it back, so deleting it loses nothing. A `.z-context` that is not a z-agent symlink (into `workspaces/`) or that git tracks is left alone with a warning. Dir mode writes nothing inside the tree.
A linked worktree binds to its branch directory; a dir-mode directory binds to its workspace directory, with topics beneath it (see [Dir Mode](#dir-mode)).
Agents read and write directly under the resolved context repo path printed by `ctx-start` (strictly workspace-jailed runtimes that block access outside the working tree cannot edit context files directly).

> [!IMPORTANT]
> The directory key is the **worktree directory basename**, not the git branch name.
> Branch names can contain slashes (`feat/123456789-...`) that would create nested directories.
> The raw branch name is stored only in `HANDOFF.md` frontmatter.
> Two exceptions exist: a worktree created via `--existing keep` (B5) uses `<name>-2` and resolves via its local binding (or, if the binding target moved after relocating the data repo, by basename and workspace name; if the binding is missing, by matching `HANDOFF.md` `worktrees:` or `branch:`), and dir-mode contexts use the topic name. A broken `<name>-N` binding never redirects to `<name>` silently.

Tracking IDs are split into two fields: `bug:` for external ticket IDs (6+ digits) and `issue:` for GitHub issue numbers (1–5 digits).
`ctx-init` extracts them by digit length from the directory name.
If neither appears in the name, both remain empty and can be filled in manually.

---

## Session Start Procedure

When the SessionStart hook (`bin/ctx-hook`) installed by `ctx-install` is active, it handles step 1 automatically. It reads the location and session ID from stdin, runs `ctx-start --session <ID>`, and injects the output prefixed with `[z-agent hook] ...`.
If that marker is present, the rule skips running `ctx-start` again and proceeds with the rest of step 1 and steps 2–3.
On skip, it injects the `ctx-start: skip` line the same way, so the model does not run `ctx-start` in directories where agent-context is off. Where no `.git` or local binding in `links.json` exists at or above the directory, the hook writes that skip line itself without spawning `ctx-start`.
On failure, timeout, or unreadable stdin, the hook injects nothing (or `{}` for Antigravity), and the model runs from step 1 per the rule.
The same install adds a per-turn hook (`ctx-hook <tool> turn`) that injects `ctx-remind` output, starting with `[z-agent turn]`, on each new user turn. It asks the model to end every reply with `z-agent: on <workspace>/<context>` or `z-agent: off`, since no statusline or user-visible hook message works in all three tools, and repeats the branch goal, strategy focus, and TODO state so long sessions do not drift from them. When `ctx-start` attaches, switches, or skips (`--no-topic`) a context mid-turn, or `ctx-init --off` disables dir mode, the command prints a `Status line:` that supersedes the turn-start line for the rest of that turn (and archiving the session's own context switches the rest of that turn to `z-agent: off`).
When a skipped directory lies under an enabled ancestor context or git rejects the repository for dubious ownership, `ctx-start` prints `ctx-start: warning` (without attaching) and `ctx-hook` injects that warning (logged as `warn`).
Subagents, meaning agents that another agent launched and that report back to it, skip this procedure and do not run `ctx-start`. The launching session owns startup.
A subagent run would add the subagent's own ID to `sessions:` (counted by promotion trigger #1) and, in dir mode with several topics, stop at `ctx-start: choose a topic`.
A subagent uses the context path and topic its caller passes, adding `--topic` to every `ctx-*` command in dir mode. The hook skips Antigravity subagents (`parentConversationId` set) for the same reason.

1. Run `~/.config/z-agent/bin/ctx-start --session <conversation ID>` (omit `--session` if unknown).
   agent-context runs in **git linked worktrees** and directories enabled via `/z-ctx-on` ([Dir Mode](#dir-mode)).
   If it prints `ctx-start: skip`, ignore agent-context for the entire session (standalone strategy rules still apply when `.strategy` is configured).
   If it prints `ctx-start: warning`, either an ancestor directory has an active context (dir mode or linked worktree) or git rejected the repository for dubious ownership and this session is not attached; report the warning shown to the user and ignore the rest of the session start procedure. Otherwise `ctx-start` performs:
   - `ctx-init` if no local binding exists yet, or if an earlier first start was killed before its bootstrap commit (see [Concurrency](#concurrency-multiple-simultaneous-worktree-sessions)). If it cannot detect the main branch of a new workspace, it stops and prints the `--main-branch` command.
   - If user selection is required (picking a topic in dir mode, confirming a topic switch for an already-bound session, handling a same-name context in an unlinked worktree, or confirming a fresh start where an archived context matches the checkout), it writes nothing, prints `ctx-start: choose a topic`, `ctx-start: confirm switching topic`, `ctx-start: choose how to handle existing context`, or `ctx-start: confirm starting fresh` with the options, and exits 0. The LLM prompts the user and runs the selected command.
   - `ctx-session` appends the session ID to `HANDOFF.md` frontmatter `sessions:` in block format (deduplicated; falls back to `YYYY-MM-DD-N` when no ID is given), keeps the newest 5, and commits it in the background when HANDOFF has no other unsaved edits. Session count feeds promotion trigger #1.
   - `ctx-workspace` (shared workspace `AGENTS.md` plus matching lessons) and `ctx-status`.
   - Backlog item files (`B<n>-*.md`) in the context directory are listed under `Files to read` right after `HANDOFF.md`.
   - Output fits within a 9,000-byte / 240-line budget. Overflowing blocks are written atomically to per-session `~/.local/state/z-agent/spill/ctx-start-<scope>-<block>-<session>.txt` (or without `-<session>` when no session ID is given) and listed under `Files to read` because tools truncate long outputs in the middle (Antigravity ~9.9KB, Codex 10KiB / 256 lines). A run removes its own spill file once the block fits inline again and sweeps stale `ctx-start-*` spill files older than 24 hours. The final line reports byte and line counts.
2. Read every path under `Files to read` in order to the end. Read `HANDOFF.md` **first, always** (at the resolved context path printed by `ctx-start`).
   The list ends with `rules/attached/agent_context.md`, the protocol for the rest of an attached session. The always-loaded `rules/agent_context.md` covers session start and session-wide rules (such as the per-turn footer, language, and workspace-level backlog/lessons commands), so sessions where agent-context is off do not carry the rest. Choice prompts list the same file for their Choice Prompts section.
   For strategy files (`STRATEGY.md`, `principles.md`), see [Strategy Layer](#strategy-layer).
3. Apply workspace `AGENTS.md` and lessons for the rest of the session.
   Report any promotion, cleanup, or stale candidates from `ctx-status` to the user and ask for approval.

---

## Dir Mode

Linked worktrees are always enabled. Outside a worktree (main checkout, plain clone, or non-git directory), the user opts in once per directory.
Directories without opt-in continue to return `ctx-start: skip`.

| Command | Behavior |
|---|---|
| `/z-ctx-on [topic]` (Codex `$z-ctx-on`) | Runs `ctx-init --on [--topic <topic>]` to enable and create/join a topic (default `main`), then binds this session via `ctx-start --topic`. User-invoked only |
| `/z-ctx-off` (Codex `$z-ctx-off`) | Runs `ctx-init --off`, removing only the local binding while keeping topics intact. Also used on natural-language disable requests |

- Dir-mode bindings live in `~/.local/state/z-agent/links.json` and map the canonical directory root to its workspace directory without writing anything inside the working tree. For git repos the root is the repo root; for non-git directories it is the enabled directory (subdirectories of non-git directories, nested git repos such as repo-tool checkouts, and submodules inside linked worktrees do not walk upward to attach).
- When `ctx-start` runs in a directory without its own binding that sits under one or more enabled ancestor contexts (dir mode or linked worktree), it does not attach; instead it exits 0 with `ctx-start: warning (ancestor context exists, not attached)` listing every enabled ancestor (`~`-relative path and relative offset), and `ctx-hook` injects that warning. Regular subdirectories of an enabled git repo or linked worktree still resolve to their own root without warning.
- When `/z-ctx-on` (`ctx-init --on`) runs in a directory without its own binding and one or more ancestor directories already have dir mode enabled, `ctx-init` writes nothing and exits 0 with `ctx-init: confirm nested workspace`, showing the current directory (`./<rel> (~/<path>)`) and every enabled ancestor with one topic per line (or `(no active topics)`). The three options are: (1, recommended) create a new workspace and topic here via `--nested`, (2) use an ancestor directory's workspace by telling the user to restart the agent in that ancestor directory and canceling, or (3) cancel.
- Topics are subdirectories under the workspace and are distinguished from worktree contexts by the `topic:` frontmatter key in `HANDOFF.md`. Passing an existing topic name joins it; colliding with a worktree context name stops with an error.
- Topic names use ASCII letters, digits, and `._-`, starting with a letter or digit (which prevents collisions with `_`-prefixed framework directories such as `_archive`, `_backlog`, and `_lessons`). Disallowed printable ASCII characters (such as `/` and spaces) are normalized to `-` across `ctx-init --on` and every `--topic` command (valid names stay unchanged; outer disallowed characters and trailing `-` are trimmed, and disallowed runs plus adjacent `-` collapse to a single `-`). `ctx-init` reports when a name was normalized, joins an existing topic with the same normalized name, and still stops on worktree collisions. Non-ASCII characters (which break cross-machine comparisons via macOS NFD), control characters, trailing dots, Windows reserved device names (`CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`, bare or before `.`), and names that still do not start with an ASCII letter or digit (such as `../x`, `.hidden`, `-x`, `_archive`) are rejected.
- A session binds to a topic via its session ID in that topic's `HANDOFF.md` `sessions:` list, which keeps the newest 5 IDs, so an older session that drops out must bind again. A session belongs to at most one topic; switching a bound session to another topic requires user confirmation (`ctx-start: confirm switching topic`), committing any uncommitted edits in the old topic first, and re-running with `--rebind`.
  `ctx-start` binds automatically only a session whose ID is already in one topic's `sessions:`. Otherwise it lists the topics (first sentence of Current Status and updated date), even when only one exists, and lets the LLM ask the user.
  The list also offers `ctx-start --no-topic`, which records the session ID (and a differing env session ID) in `~/.local/state/z-agent/no-topic/` (local, never committed; expired markers are swept after 30 days, override via `CTX_NO_TOPIC_TTL`) and prints `ctx-start: skip`. The record covers the session in every dir-mode directory. Later `ctx-start` runs of that session without `--topic` print the same skip line (which the hook injects so the model does not re-run `ctx-start`), and commands that resolve a topic stop. `ctx-start --topic` (and so `/z-ctx-on`) clears the record when it binds. Without a session ID nothing is recorded.
- Pass `--topic <topic>` to every `ctx-*` command. Resolution and cross-check rules are under [Scripts](#scripts).
- Branch-dependent features are reduced: changed file counts and cleanup or stale candidates are skipped, tree conditions on lessons report unknown in non-git directories, and archiving a topic moves its directory only.

---

## Strategy Layer

Shared goals across workspaces live in a separate git repository behind the `.strategy` symlink (default `~/z-agent-data/strategy`), linked with `ctx-setup --strategy <path>`.
It works standalone in **any session** (even where context is not active) via `rules/agent_strategy.md` (`ctx-install --with strategy`) and integrates with `ctx-status`/`ctx-impact` when context is active.

| File | Purpose |
|---|---|
| `STRATEGY.md` | Lightweight entry point (under 60 lines) with frontmatter `active_layers`, `okr_file`, `promo_file`, `as_of`, `review_by`, plus `## Focus This Quarter`, `## Deadlines & Gates`, `## Non-Goals` |
| `_template_strategy/principles.md` | Universal working principles (in the `z-agent` code repo; overridden by `.strategy/principles.md` if present) |
| `principles.local.md` | Optional org- or user-specific rule overrides in the strategy data repo |
| `okr/YYYY-qN.md` | Goals/OKRs (Company / Team / Personal; omit empty levels), loaded on demand |
| `promo/checklist.md` | Optional growth rubric (`rp:` IDs and `Δ` markers), referenced by `promo_file` or `*checklist*.md` |
| `raw/` | Optional unmodified source snapshots (excluded from default session reads) |

- **Two-tier loading.** Sessions read only `STRATEGY.md` and principles at startup; detailed OKR and rubric files load on demand. Remove unused layers from `active_layers` to turn them off cleanly (`[]` turns every layer off; without the key every layer is on).
- **One frontmatter reader.** `str-status`, `ctx-status`, and `ctx-impact` share `bin/_ctx_strategy.py`, which accepts bare or quoted values, trailing `# comments`, flow or block lists, any key case, a BOM, and CRLF. `str-status` warns when `review_by` has passed or is not `YYYY-MM-DD`, `active_layers` contains an unknown layer name (known: `okr`, `promo`, `deadlines`, `non_goals`), a listed `okr`/`promo` layer has no `okr_file`/`promo_file` key or its referenced file is missing, a listed `deadlines`/`non_goals` layer has no section (`## Deadlines & Gates` / `## Non-Goals`), or the file exceeds 60 lines.
- **Read-only during regular work.** Initialize with `/z-str-init` and update with `/z-str-update` (both user-invoked only; accept plain text or `.md`/`.csv` files). Read-only strategy skills (`/z-str-next`, `/z-str-review`, `/z-str-check`) work in any session.
- **Write IDs only in context repos.** Context repos may be pushed to shared or public remotes. `HANDOFF.md` and `history/` may include `KR00000001`, `G1`, or `rp:EXAMPLE`, never goal descriptions or private promotion details.
- Record verified contributions in `history/` under `## ★ Impact:` (see the history section below).
- When `.strategy` is not configured or not initialized yet, strategy checks stay quiet.

---

## File Management Rules

Parsers match the canonical English headings and field names below case-insensitively, and also accept legacy Korean aliases so existing Korean-language data repositories continue to work without migration.

### HANDOFF.md — Overwrite, 150-Line Limit

The single entry point for every new session and a snapshot of current state.
Keep the section structure fixed; free-form edits cause drift and bloat.

**Update triggers** (during the session, never wait until the end):

- Whenever a verified conclusion is reached
- Right before a long build or test run
- Whenever a design decision changes

Approaching 150 lines means narrative has leaked in; move it to `history/`.
Aim for 60–80 lines. Line counts exclude frontmatter (`sessions:` keeps only the newest 5 IDs).

`## Confirmed Decisions` and `## Dead Ends / Do Not Do` allow **one line per item plus a history link**.
Putting rationale or alternatives here turns HANDOFF into a duplicate that bloats and drifts.
Deleting a line from HANDOFF must lose no information; the source of truth for "why" is always `history/`.
Start every newly written decision line with its ID (`- D<n> <one line> → [YYYY-MM-DD (N)](history/...)`). Leave older lines without IDs as they are.
`ctx-status` checks body length and lines per item in these two sections. `ctx-decide` flags decision bullets missing links, broken links, and IDs that are missing or superseded in history.

Do not edit frontmatter `updated:` manually; `ctx-save` stamps today's date whenever `HANDOFF.md` changes.

`## Goals & Metrics` sits at the top. State the target KR, expected effect, and verification method in three lines, and mirror the IDs in frontmatter `metrics: [KR00000001, KR00000002]` (or `[hygiene]` if no KR applies).
Confirm with the user when starting, or leave `metrics:` blank and do not ask about KRs when no strategy layer is configured. `ctx-status` warns if `metrics:` is empty or contains unknown IDs.
Update KR IDs when a branch crosses a quarter boundary.

Keep `## Repro & Verify Commands` filled in. Rediscovering build commands and test filters is the largest fixed waste per session.

Keep `## Dead Ends / Do Not Do` current. Repeating a failed attempt across sessions is the costliest failure mode, and that information rarely appears in TODOs or design docs.

### history/YYYY-MM-DD-\<slug\>.md — Append Only

- **One file per day.** Append to the same file on the same day; start a new file when the date changes.
  Using dates removes the need to judge whether two events belong together.
- Choose a 3–4 word kebab-case slug summarizing the day's main work. `ls history/` is the table of contents; do not keep a separate index file.
- If two completely unrelated topics happen on the same day, append `-2` to the second filename (rare exception).
- No length limit. All detailed context lives here.
- Start with `# YYYY-MM-DD — <one-line summary>`. `ctx-status` prints H1 headings from the three most recent files.
  When appended work goes beyond the opening H1, leave the earlier H1 untouched and start a new `# YYYY-MM-DD (2) — ...`.
- Mark failed attempts clearly with `## ✗ Dead End:`.
- Mark confirmed decisions with `## ✓ Decision: D<n> <title>` and fill all five required fields (**Decider / Context / Rationale / Alternatives / Cost**).
  IDs start at `D1` per context; `ctx-status` and `ctx-decide` print the next ID.
  Never leave the five fields blank; deciding whether to reverse a choice starts at `Cost`.

  ```markdown
  ## ✓ Decision: D7 Keep the new pipeline behind the existing flag

  - Decider: user
  - Context: What prompted this decision and what was known at the time
  > Verbatim user quote
  - Rationale:
  - Alternatives:
  - Cost:
  - Supersedes: D3
  ```

  `Decider:` must be one of `user`, `agent proposed, user approved`, or `agent`. Quote the user verbatim with `>` when the user decided.
  Include `Supersedes:` only when reversing a prior decision (link to the legacy entry if it has no ID).
  For decisions needing comparison tables, research links, or long quotes (in the `full` tier), place the body in `05_decision/D<n>-<slug>.md` and link to it from history.
  Run `ctx-decide` before saving after adding a decision. `ctx-save` also runs the same check after committing and reports warnings without blocking the save.
  Legacy decisions without an ID treat missing fields as unknown and are never edited (P3). Today's history file flags decisions missing an ID (excluding 2026-11-20, when the format launched).
  `grep -h '^## ✓ Decision' history/*.md` lists the decision log (legacy Korean logs use the Korean alias heading).
- Mark verified contributions with `## ★ Impact: <one line>` followed by five fields. `ctx-impact` parses these exact field names.
  Write IDs only for `KR` and `rp` (see [Strategy Layer](#strategy-layer)). Never add an entry without evidence.

  ```markdown
  ## ★ Impact: Fix buffer overflow memory corruption on large uploads

  - KR: hygiene
  - Change: Measured — prevented memory corruption caused by request buffer overflow on large uploads
  - Evidence: PR #42 (merged 2026-01-15), b/123456789
  - rp: rp:EXAMPLE-1, rp:EXAMPLE-2
  - Beneficiary: alice (reviewer)
  ```

  `KR:` lists comma-separated goal IDs (`KR<n>`, `O<n>`, `G<n>`, `KPI<n>`) or `hygiene`. `Change:` starts with `Measured — ` or `Estimated — ` (or their legacy Korean aliases).
  The colon after `Impact` (or its legacy Korean alias) is required everywhere (`ctx-impact`, `ctx-status`, `ctx-archive`, `ctx-decide`, via `bin/_ctx_impact.py`), and fenced code blocks (backtick or tilde) and HTML comments are ignored.
  `ctx-decide` and `ctx-save` (non-blocking warning) lint today's history for colonless headings, valid `KR`, `Change`, `Evidence`, and `Date` fields, and duplicate titles in the same context; `ctx-archive --merged` runs the same lint before mutating anything. `ctx-impact` validates `YYYY-MM-DD` dates on `--since`/`--until`, skips `abandoned` contexts, deduplicates matching titles per context (preferring `Measured`), labels missing or unrecognized `Change` as `unknown` (never `estimated`), and prints lint warnings.
  Optional `- Date: YYYY-MM-DD` records a land date different from the history filename (e.g., backfills); `ctx-impact --since` filters on it.
  Do not write an entry before the work lands. Use `Estimated` only when landed impact cannot be measured immediately (e.g., projected binary size savings in a design doc), and never double-record the same contribution as both Estimated and Measured.
- When reversing a decision, never edit old history. Add a new `## ✓ Decision:` under the new date with `Supersedes:`, then replace the line in `HANDOFF.md` with the new ID. `HANDOFF.md` holds the active decision list.
- **Quote user decisions, corrections, and scope changes verbatim.** Summarizing drops nuance, especially around narrowing or widening scope.
- If an entry is reconstructed after the fact from docs or commits rather than logged live, state that directly under the H1 and cite the source so hindsight is not mistaken for live judgment.

### TODO.md — List Only

Each branch or topic directory has a `TODO.md` with that context's execution items. Work that no context has started lives in the workspace backlog (next section).
Every item exists in exactly one file. Copying guarantees drift.

Keep details out of `TODO.md`; link to `history/` or `03_design/` instead.

Add work to `TODO.md` before its first file edit, even as one line for a small fix, and work from that list.
`ctx-save` warns when `TODO.md` has no items, and the per-turn reminder shows the open count and the next item.

> [!NOTE]
> **Active branch lists are never stored manually.** They are derived from `HANDOFF.md` frontmatter and printed by `ctx-status`, avoiding concurrent edit conflicts and stale entries after archiving.

### workfiles/ — Preserved Working Files (All Committed)

Everything under `workfiles/` is committed by `ctx-save`. Do not put throwaway scratch here; use the system temp directory (`/tmp` or `%TEMP%`) or the code worktree's build/output directory instead.

- **Keep:** scripts and temporary source written while solving the problem (repro, probe, benchmark, measurement, verification scripts), output data backing a conclusion, reverted experimental diffs or patches, reports, and unpublished drafts (bug comments, commit messages).
- **Exclude:** compiled outputs (intermediates, object files, binaries, build directories), output that a single command can reproduce, and plain copies of files from the code repository.
- **Link:** reference every kept file from `history/` or `HANDOFF.md` so later sessions know why it exists.
- **Guards:** `.git/info/exclude` ignores common compiled-output extensions (`*.o`, `*.obj`, `*.a`, `*.so`, `*.dylib`, `*.dll`, `*.exe`, `*.pyc`, `*.class`) as a minimal safety net, and the 5MB pre-commit hook blocks large files (keep only a summary or compressed copy, or store large data outside the context and record how to regenerate it).

### workspaces/\<workspace\>/_backlog/B\<n\>-\<slug\>.md — Backlog Items, One per File

The workspace backlog holds bugs and improvements that no context has started. Each item is one file built from [`_template_backlog.md`](_template_backlog.md), and the file's location is its state:

| Location | State |
|---|---|
| `_backlog/B<n>-<slug>.md` | Not started (`status: open`), or on hold (`status: hold`, reason on the first body line) |
| `<branch_dir>/B<n>-<slug>.md` | Taken on by that context. One context may hold several items it handles together |
| `_archive/<name>/B<n>-<slug>.md` | Archived with its context, merged or abandoned |
| `_archive/_dropped/B<n>-<slug>.md` | Dropped without being taken, with the reason under `## Dropped` |

- **IDs.** A `B<n>` number is never reused. The next number is one more than the highest `B<n>-*.md` in `_backlog/`, the context directories, and `_archive/` (including `_archive/_dropped/`). `ctx-backlog` prints it (P5).
- **Fields.** `priority: P0|P1|P2`, `goal:` (a goal ID or `hygiene`), optional `refs:` (bug or PR IDs), and `checked: YYYY-MM-DD`, the last date someone confirmed the item still applies. Before picking an item with an old `checked:` date, confirm it still applies.
- **Self-contained.** Copy the background an item needs into its file. Never link other context files (relative paths, `file://`, machine-local absolute paths), because contexts move into `_archive/`. URLs, bug IDs, and in-file anchors are fine. `ctx-backlog` reports forbidden links, missing or invalid fields, a file name that does not match `id:`, and duplicate numbers.
- **Taking an item.** When the user says they are starting or working on an item, that is the instruction: run `ctx-backlog take B<n>` without asking. It moves the file into the current context directory, adds `- [ ] T<n> B<n> <title> → [B<n>](<file>)` to the `TODO.md` In Progress section, fills `HANDOFF.md` `metrics:` (and an empty body `- Metrics:` line) from the item's `goal:` without `rp:` IDs, and fills `bug:` from the first `b/<n>` in `refs:`. Fields that already have a value stay as they are. It commits all of this in one commit, including any unsaved edits already in `TODO.md` and `HANDOFF.md`, and restores everything if the commit fails. `checked:` stays manual. From then on `ctx-start` lists the file under `Files to read`, and a normal `ctx-save` covers edits to it.
- **Dropping an item.** To give up an item nobody took, run `ctx-backlog drop B<n> "<reason>"`. It appends the reason under `## Dropped`, moves the file to `_archive/_dropped/`, and commits both paths in one commit, so the number stays counted. `ctx-save --backlog` refuses to commit a plain deletion of a `B<n>-*.md` file unless another file still holds that number.
- **Archiving.** `ctx-archive` moves item files along with their context. Items of an abandoned context go to `_archive/` too; if the work is still wanted, the user registers it again as a new item.

> [!IMPORTANT]
> **Register, edit, or drop files in `_backlog/` only when the user explicitly instructs you to.** The user starting an item is that instruction for `ctx-backlog take`.
> Every session in the workspace shares `_backlog/` (P7). Commit each changed item alone with `ctx-save --backlog <file>`, and drop one with `ctx-backlog drop`.

Workspaces created before `_backlog/` may still have a top-level `TODO.md`. No script parses it. When the user asks, move its items by hand into `_backlog/` item files and delete it.

### workspaces/\<workspace\>/_lessons/L\<n\>-\<slug\>.md — Conditional Lessons, One per File

Recurring dead ends and environment facts that span branches. Because worktrees branch from different commits and run on different hosts, each lesson carries **applicability conditions** evaluated per worktree by script (P5).

- **Promotion.** Keep the original `## ✗ Dead End:` in `history/`. When the same root cause recurs on another branch or the user asks, propose creating a lesson. Write it only after user approval (P7) and commit that file alone with `ctx-save --lesson <filename>`.
- **Format.** Follow [`_template_lesson.md`](_template_lesson.md): keep the body around three lines and link back to `history/`.
- **Conditions (`applies_if`).** All listed conditions must hold. Arbitrary shell commands are not accepted.

  | Condition | True When |
  |---|---|
  | `tree_has: <path>` / `tree_lacks: <path>` | Target commit tree contains / lacks `<path>` |
  | `tree_grep: <fixed string> in <path>` | Target commit contains fixed string under `<path>` (keep path narrow) |
  | `contains_commit: <sha>` / `lacks_commit: <sha>` | Target commit contains / lacks `<sha>` |
  | `host_has: <path-or-cmd>` / `host_lacks: <path-or-cmd>` | File exists if containing `/`, `\`, or a drive colon, otherwise command exists on `PATH` |
  | `os: linux` / `os: darwin` / `os: windows` | Host OS matches |
  | `applies_if: always` | Always applies |

  Tree conditions inspect the git commit rather than the working tree (immune to sparse checkouts). Prefer `tree_grep` and `tree_has` over commit checks because cherry-picks and squashes change hashes. Missing, timed-out, or unevaluable conditions report `unknown` (reporting timeouts distinctly from failures). During `ctx-start`, `ctx-workspace` and `ctx-status` share an OID-keyed evaluation cache and a 2-second total lesson budget so unchanged `tree_grep` paths are not evaluated twice and slow greps do not push the hook over its 4-second limit.
- **Output.** At session start, `ctx-workspace` evaluates lessons against the worktree's HEAD: full text if matching, reason + full text if unknown, and a single title line if non-matching (so misconfigured conditions remain visible). Non-UTF-8 bytes are decoded with replacement, and unreadable or broken lesson files report `unverified (parse error: ...)` individually without dropping other lessons or failing startup.
  Verify after writing or rebasing with `ctx-lessons [--ref REV]`.
- **Confirmation.** When hitting a lesson again, add the branch to `observed:` and update `confirmed:`.
- **Expiration.** `ctx-status` flags lessons whose tree conditions are false on the main branch as expiration candidates (the upstream issue may be fixed). Delete only after user approval and save with `ctx-save --lesson <filename>`.
- General shell or tool rules unrelated to repo paths or hosts (e.g., not truncating build output through a pipe) belong in global rules rather than workspace lessons.

---

## Tiers

| Tier | Contents | When |
|---|---|---|
| **lite** | `HANDOFF.md`, `TODO.md`, `history/`, `workfiles/` | Default for every new branch |
| **full** | `lite` + `01_research/`, `02_analysis/`, `03_design/`, `04_plan/`, `05_decision/` | Promotion only |

Starting everything as `lite` avoids upfront friction.

Full-tier directories hold curated documents. Reusable scripts, raw measurements, reverted patches, and drafts worth keeping go in `workfiles/`; the findings drawn from them go here. Placement is a convention only, and scripts do not read the contents.

| Directory | Holds | Write when |
|---|---|---|
| `01_research/` | Collected facts: code reading notes, measurements, audits, links to external sources | While investigating, before judging |
| `02_analysis/` | Interpretation of research: causes, trade-offs, option comparisons, review findings | When facts turn into a conclusion or an open question, before deciding |
| `03_design/` | The chosen design, design doc drafts and revisions | Once the direction is settled, before or during implementation |
| `04_plan/` | Roadmaps, phasing, test and rollout plans. Executable items stay in `TODO.md` and link here | When the work spans several tasks or sessions |
| `05_decision/` | Optional long body of one decision as `D<n>-<slug>.md`, linked from its history entry | When a decision recorded in history needs comparison tables, research links, or long quotes |

A snapshot of an external document goes in the directory that matches its content, e.g. a design doc in `03_design/` and a plan in `04_plan/`.
In full-tier contexts, `ctx-status` (and so `ctx-start`) prints a short form of this table, and `ctx-promote` prints it right after promotion. Both read it from `bin/_ctx_tiers.py`, so keep that file in sync with this table.

**Promotion triggers** (propose to the user when any trigger is met; never self-promote):

1. Entering the 3rd session
2. 2 or more history files
3. 2 or more design alternatives needing structured decision records
4. 2 or more subsystems or 10+ changed files
5. Explicit user request

`ctx-status` computes triggers 1, 2, and 4 automatically; the LLM judges trigger 3.
Changed file counts compare against the newer of local `<main>` and its upstream (`<main>@{upstream}`, or `origin/<main>` when no live upstream is configured), preferring the remote ref when they diverge or when local `<main>` is missing.
If comparison fails (e.g., missing ref or no common ancestor), `ctx-status` displays `[?]` so you check manually.

---

## Lifecycle

- **merged**: `ctx-status` detects branches merged into main and reports them at session start (reporting `?` instead of `(none)` if checking `main_branch` fails, e.g., when the ref is missing). Run `ctx-archive --merged` after user approval.
  If `history/` has no valid `## ★ Impact:` entry (colon required, plus valid `KR`, `Change`, and `Evidence` fields), `ctx-archive` stops before moving anything (because detaching the worktree prevents a subsequent `ctx-save`). If there is genuinely no impact to record, confirm with the user and pass `--no-impact` (recorded in the commit message).
  Squash and rebase merges are not detected by `git branch --merged`; verify by diff and ask the user if unsure.
- **abandoned**: User decides explicitly; run `ctx-archive --abandoned`. Backlog item files the context took on move to `_archive/` with it.
- **stale**: `ctx-status` also flags active worktree contexts whose local branch and worktree are both gone, skipping dir-mode topics and contexts recorded only on other hosts (contexts recorded on both this host and another note the other host). Confirm with the user whether each is merged or abandoned before running `ctx-archive`.
- LLMs archive via the `/z-ctx-archive` skill (`$z-ctx-archive` in Codex) only when requested by the user (including natural-language requests), targeting the active session's context (worktree context or bound topic).
- **Never delete context.** Archiving only moves it into `_archive/`.
  To edit an archived context later, commit that directory alone with `ctx-save --archived <workspace>/<archived-name>`, using the `_archive/<name>` printed by `ctx-archive` (suffixed `-2` on collision).
  Archived context is often the only place explaining why a past decision was made.
- A checkout still attached after its context was archived (`--keep-worktree`, or a later worktree on the same path or branch) gets `ctx-start: confirm starting fresh` at its next session, which writes nothing until the user answers. `ctx-start --existing fresh` starts a new context beside the archive. When the archive is on the checkout's branch and directory name, the prompt also offers `ctx-restore`.
- To continue archived work, restore it with the `/z-ctx-restore` skill (`ctx-restore`) instead of starting fresh, so its history, decisions, and TODOs carry over.

> [!NOTE]
> **Judging `merged` vs. `abandoned` is intentionally kept out of scripts.** Edge cases are too common: squash/rebase merges, partial PRs, superseded CLs, deleted remotes. Automated guesses fail silently. Humans and LLMs inspect content to decide; scripts handle everything deterministic (detaching, branch cleanup, guards).

### Checkout Detach (Default Behavior)

**Archiving includes detaching the checkout from git by default.**
Making it opt-in causes callers to forget and lets stale worktrees pile up silently. Pass `--keep-worktree` only when there is a specific reason to keep it attached.

**Never delete the worktree directory.** Agent sessions often run inside that directory and break immediately if it disappears. Disk cleanup is the user's decision outside the session.

`ctx-archive` runs every check that can stop it before it changes anything: the `★ Impact` entry, a single linked checkout, `status:` and `updated:` in `HANDOFF.md`, no file over the 5MB commit limit, and step 1 below.
If the commit still fails (a hook rejects it or the lock times out), it undoes what it did (the move, the `HANDOFF.md` edit, the link and `.z-context` shortcut, the staged paths, and the backup ref). A stop always leaves the context in place, so fix the cause and rerun.

For the linked checkout, steps 1 and 2 run before the move and steps 3 to 6 after the commit:

1. Aborts if tracked files have uncommitted changes (once detached, git can no longer commit them). Untracked files (`out/`, etc.) do not block detach because the directory remains on disk.
2. Writes a backup ref for a commit that the next steps would leave without any ref: a detached HEAD, or the branch tip that step 5 deletes. A failed archive deletes it again.
   If neither `main_branch` nor a remote-tracking ref contains the commit (tracking refs named after the deleted branch do not count, since step 6 may remove them), it sets `refs/z-agent/archived/<workspace>/<archive-name>` to the commit and prints the SHA and a `git branch` restore command.
3. Removes the checkout's `.git` file (a linked worktree's `.git` is a file pointing to the main repo).
4. Runs `git worktree prune`, clearing `.git/worktrees/<id>` (including the checkout's HEAD reflog) so the checkout disappears from `git worktree list` while files remain intact.
5. Deletes the local branch with `-D` (safe after prune, and handles squash merges where `-d` fails). This also deletes the branch's reflog, so the backup ref from step 2 is what keeps unmerged commits.
   If the checkout is not on `HANDOFF.md`'s `branch` (different branch or detached HEAD), no branch is deleted and both names are reported for the user to decide.
   A main branch (`main_branch`, the main repo's `HEAD` branch, or the branch `origin/HEAD` points to) is never deleted, and neither are its tracking refs. Git itself would allow this after the detach, which matters most in a bare repo where every checkout is a linked worktree.
6. Removes local remote-tracking refs matching `refs/remotes/*/<branch>` (`git branch -dr`) when step 5 deletes the local branch (offline, no network calls; does not check or modify remote branches). Symbolic tracking refs and any tracking ref whose tip is not reachable from the deleted branch's tip, `main_branch`, or another remote-tracking ref (excluding `refs/remotes/*/<branch>`) are kept intact and reported with their commit SHA and a `git branch -dr` command so diverged commits are never orphaned.

The script skips detaching automatically when:

- The checkout directory no longer exists
- `.git` is already absent (safe to re-run)
- `.git` is a **directory** (main checkout, never touched)
- The checkout is not bound to this context (missing binding or pointing elsewhere; reports a same-name checkout and leaves it alone)
- The context is a dir-mode topic (no checkout to detach; only the topic directory moves)

Remote branches are never touched; deleting a remote branch is a separate action requiring approval.

Backup refs stay in the local repository because normal `git push` and `git fetch` do not transfer `refs/z-agent/`.
List them with `git for-each-ref refs/z-agent/archived/` and delete one with `git update-ref -d <ref>` once its commits are no longer needed.
If the name is already taken or is not a valid ref name, the backup goes to `refs/z-agent/archived/<sha>` instead, so an existing backup is never overwritten.

The leftover directory is no longer a git checkout; remove it later with `rm -rf` (`git worktree remove` no longer recognizes it).

---

## Commits

Always commit via `bin/ctx-save`; never assemble git commands directly.
Every commit is scoped to one branch directory with the message format:

```
<workspace>/<branch_dir>: <summary>
```

This lets `git log -- workspaces/<workspace>/<branch_dir>/` extract a single branch's history for recovery. Routine context restoration always reads `history/` files instead (P6).

> [!CAUTION]
> These commit conventions apply **only to the context data repository**.
> Code repositories follow their own commit guidelines (such as 50/72 formatting). Never mix the two.

Everything under `workfiles/` is committed; see [workfiles/](#workfiles--preserved-working-files-all-committed) for what to keep and exclude.
Compiled-output patterns in `.git/info/exclude` and a pre-commit hook blocking staged files larger than 5MB act as safety nets.
Hooks live in `.githooks/` and are wired via `core.hooksPath`. Because git config is not committed, `ctx-init` and `ctx-setup` wire it per clone when unset (or when pointing to another or moved clone's `.githooks`) while leaving any custom `core.hooksPath` untouched, and `ctx-status` warns if it is missing or custom.

---

## Concurrency: Multiple Simultaneous Worktree Sessions

Parallel worktree sessions **share one data repository**.
Even though each session edits a separate branch directory, they share **one git index**.

`ctx-save` and `ctx-archive` prevent corruption in two ways:

1. **Pathspec scoping**: passes the branch path to both `git add` and `git commit` as a literal pathspec (`:(literal)`), preventing other sessions' staged or in-progress edits from leaking into a commit, even when a worktree name contains `*` or `?`.
2. **flock serialization**: serializes git operations on `.git/ctx.lock` (30-second timeout). If acquisition times out, wait briefly and retry; report to the user if it persists.

If the commit fails (for example the 5MB hook rejects it), the same locked step unstages those paths, so the shared index is left as it was.
Before running index-writing git commands under `.git/ctx.lock`, `ctx_git_commit_scoped` records the child git PID in `.git/ctx-git.in-progress` and removes it once git exits.
If a prior `ctx` commit was killed with SIGKILL and left `.git/index.lock` (or `next-index-<pid>.lock`), the next locked run removes those stale lock files only after verifying the recorded git PID is gone and the lock timestamp matches that run.
If `.git/index.lock` exists without `.git/ctx-git.in-progress` (for example from a manual git command), `ctx` waits briefly (2 seconds) for it to clear and otherwise stops with an `rm -f` hint without removing it.

Never run raw `git add` or `git commit` on the data repo: doing so bypasses the lock, sweeps in other sessions' work, or triggers `index.lock` failures. Always use `ctx-save`.

Each session may write freely only inside **its own branch directory** (P7).
Workspace-level files (`AGENTS.md`, `workspace.json`) are shared across sessions and excluded from default saves.
Only the bootstrap commit of the `ctx-init` run that created the workspace, or of a later run finishing an interrupted bootstrap, adds them, and only files never committed, so other sessions' pending edits to them stay out.
Save user-approved edits to them with `ctx-save --workspace`, which adds the workspace's top-level files to the current context's commit but never sibling contexts or `_lessons/`.
`ctx-archive` commits only the source and destination paths of the move.
`_backlog/` is shared the same way. `ctx-save --backlog <file>` commits one item file, and `ctx-backlog take` commits the two paths of its move plus the current context's `TODO.md` and `HANDOFF.md`, and `ctx-backlog drop` commits only the two paths of its move.

`ctx-init` builds a new workspace or context in a temporary directory under the data repo's `.git/`, fills in its placeholders there, and moves it into place while holding `.git/ctx-init.lock` (the local binding and hook wiring happen under the same lock).
Parallel first starts in a new repository therefore never see or edit each other's files.
When another session creates the same name first, a run from the same checkout binds to it, a dir-mode run joins the topic, and any other run stops without writing so that a rerun shows the same-name choices.

A first start or bootstrap can also be killed partway, usually by the hook's 4-second limit or an interrupted tool command. Until its bootstrap commit lands, every new context (worktree, kept `<name>-N`, or dir-mode topic) holds a local pending marker at `<context-repo>/.git/ctx-pending/<workspace>/<name>` (never committed) with its root path.
The next `ctx-start` or `ctx-init` from that checkout or directory then finishes the local binding, hook wiring, and commit, instead of offering the same-name choices (for worktrees or `<name>-N`) or skipping the staged commit (for dir mode).
A run killed with SIGKILL skips its cleanup and leaves its temporary directory in `.git/`; a later first start removes such directories once they are an hour old.

`ctx-session` and the frontmatter edits of `ctx-save` (`updated:`), `ctx-archive` (`status:`), and `ctx-promote` (`tier:`) hold `.git/ctx-handoff.lock` from reading `HANDOFF.md` until it is replaced, and they write through a temporary file that is renamed into place.
Parallel session starts therefore keep every session ID, and no reader sees a half-written `HANDOFF.md`. Hand edits and agent tool edits do not take this lock.
A writer killed before its rename leaves `HANDOFF.md.<pid>.tmp`; the next writer removes it while holding the lock, since a live writer's temp file exists only under the lock.

`z-sync` shares the same `.git/ctx.lock` and `.git/ctx-git.in-progress` marker contract across every tracked repository (and takes `.git/ctx-handoff.lock` before `.git/ctx.lock` when updating a checked-out worktree) with a 5-second timeout so background ticks yield to active `ctx-save` or `ctx-session` runs. Network calls (`ls-remote`, `fetch`, `push`) and diverged rebases (executed inside a temporary detached worktree under `.git/`, optionally invoking a configured headless AI resolver on conflict) run outside the locks, and the branch tip is re-checked under the lock before `git reset --keep` or `git update-ref`.

---

## Scripts

All scripts live in `bin/` as standard-library Python commands and are invoked via `~/.config/z-agent/bin/` (a symlink to `.code/bin` on Linux/macOS, and a directory of `.cmd` shims on Windows; no `PATH` changes required). Each script locates the repo from its own path.
They run on macOS, Linux, and Windows 11 (Developer Mode enabled for unprivileged symlinks) with only `git` 2.31+ and Python 3.8+ (standard library only).
They do not require `bash` or the `flock` CLI (locking uses `fcntl.flock` on POSIX and Win32 `LockFileEx` on Windows). `ctx-setup` verifies all prerequisites.
On Windows, PowerShell runs the `~/.config/z-agent/bin/` paths as written, while Git Bash needs the `.cmd` suffix (`ctx-start.cmd`). See [Windows Notes](SETUP.md#windows-notes).

| Script | Role |
|---|---|
| `ctx-setup` | New-machine diagnostics and one-command setup. Prints `code`/`context`/`strategy` paths and origins, flags test-override env vars (`Z_AGENT_CONTEXT`, `Z_AGENT_STRATEGY`, `Z_AGENT_CONFIG`), checks required tools, git identity, hooks, SSH, workspace paths, `.code` health, overlap between code/context/strategy, strategy state, global config defaults, stale entries in `~/.local/state/z-agent/links.json`, and legacy `.agent-context` symlinks; auto-fixes safe items like unset or moved-clone hook wiring while leaving custom `core.hooksPath` untouched with a `WARN`. `--context <path>` and `--strategy <path>` validate everything before writing, require separate non-nested git repos (empty or containing `workspaces/` / `STRATEGY.md`; create/git-init if missing or empty; reject `~user`, unrelated repos, and non-empty non-git dirs with a `git -C <path> init` hint), and link `.context`/`.strategy`. `--reply-lang <lang\|auto>`, `--context-lang <lang\|auto>`, and `--publish-confirm <off\|ask\|force_ask\|deny>` validate upfront and update `~/.config/z-agent/config.json`. Every run adds missing config keys with their defaults (never through a symlinked config). `--migrate-links` moves legacy `.agent-context` symlinks into `links.json` and removes the symlinks. `--install` invokes `ctx-install` (`--tools`/`--with`/`--without` forwarded). `--test` runs `tests/run` (`tests/run.py` on Windows) at the end. Idempotent |
| `ctx-config` | Views or updates global (`~/.config/z-agent/config.json`, overridable via `Z_AGENT_CONFIG`) and workspace (`workspaces/<ws>/workspace.json`) `reply_language` and `context_language` settings, plus global-only `publish_confirm`. With no flags, prints effective values and sources (`workspace`, `global`, `default`). Supports `--global` or `--workspace` with `--reply-lang <lang\|auto>`, `--context-lang <lang\|auto>`, and `--unset reply\|context\|all` (global unset resets to `auto`), and `--global --publish-confirm <off\|ask\|force_ask\|deny>`. Global writes keep `auto` as a value and add missing keys with their defaults. Common ISO codes (`en`, `ko`, `ja`, `zh-cn`, etc.) normalize to display names; control characters, disallowed punctuation, and values over 40 characters are rejected. Workspace edits resolve via `ctx_resolve_ws`, verify `workspace.json` and git identity before writing, commit only `workspaces/<ws>/workspace.json` via `ctx_git_commit_scoped`, and restore the file if the commit fails |
| `ctx-install` | Links `~/.config/z-agent/.code` to this clone, exposes `~/.config/z-agent/bin` (a relative `.code/bin` symlink on POSIX, or a directory of `.cmd` shims on Windows), and installs per-file rule symlinks from `rules/*.md` into detected tools (or `--tools`). Optional modules (`strategy`, `publishing_approval`) are linked only when enabled; installed symlinks are the state. First install on a tool (no `agent_context.md` link) enables `publishing_approval`; later runs preserve state unless `--with`/`--without` is passed. Warns if `.strategy` exists while `strategy` is disabled. Adds a managed block to `~/.codex/AGENTS.md` for Codex. Symlinks `skills/*` per directory into `~/.gemini/config/skills`, `~/.claude/skills`, and `~/.agents/skills`. Never writes into a symlinked `~/.codex/AGENTS.md` or symlinked rule/skill directory target: if all expected `.code` links (or the Codex block) are already present, reports `OK`; otherwise reports what is not loaded or incomplete (without claiming `on` for unloaded modules) and exits 3, which `ctx-setup` reports as WARN. Installs one SessionStart hook per tool (`~/.gemini/config/hooks.json` group `z-agent`, `~/.claude/settings.json` and `~/.codex/hooks.json` `hooks.SessionStart`, running `ctx-hook <tool>` with 6s timeout) and one per-turn hook (group `z-agent-turn` `PreInvocation`, `hooks.UserPromptSubmit`, running `ctx-hook <tool> turn`) while preserving unrelated entries byte-for-byte. With `publishing_approval` on, also installs the publish guard (group `z-agent-publish` `PreToolUse` matching `run_command\|call_mcp_tool`, Claude `hooks.PreToolUse` matching `Bash\|PowerShell\|mcp__.*`, running `ctx-hook <tool> publish`) and removes it when the module is turned off; Codex gets none because its `PreToolUse` has no ask decision. Adds missing `~/.config/z-agent/config.json` keys with their defaults and warns about unreadable `~/.config/z-agent/publish.d/*.json` lists. `--check` exits 1 when no tools are detected or when links or hooks are missing, drifted, shadowed, or point to another clone (taking precedence over exit 3); `--uninstall` removes only items created by this install (removing only our handler from mixed hook entries, deleting a hook file only when install created it, preserving `~/.config/z-agent/config.json`, removing `~/.config/z-agent/bin`, and keeping `.code` with exit 1 if any hook config still references `ctx-hook`). Idempotent |
| `ctx-hook` | SessionStart, per-turn, and publish-guard hook for Antigravity, Claude, and Codex. With `publish`, reads `publish_confirm` on every call and returns `ask`/`force_ask` (Claude `ask`) or `deny` for external publishing found by `_ctx_publish.py` (built-in `git push`/`gh` patterns plus `publish.d/*.json`), with the target and full text as the reason; otherwise it prints nothing, never `{}`, which Antigravity treats as deny. Invalid or unreadable `publish_confirm` counts as `force_ask`. With `turn`, runs `ctx-remind` in any directory and injects its output instead; Antigravity `PreInvocation` fires on every model call, so it injects only when `executionId` (or `lastUserInput`) changes (state per conversation in `~/.local/state/z-agent/turn/`, 7-day expiry). Turn mode emits the `z-agent: off` line (plus global `reply_language` via `_ctx_lang.py` when configured) without spawning when outside any git repo, context, or `STRATEGY.md`, and logs only failures, prefixed `turn-` (for example `turn-timeout`). Without `turn`, it injects a `ctx-start: skip` line without spawning `ctx-start` if no `.git` or local binding in `links.json` exists walking upward (unless `GIT_DIR` etc. is set); main checkouts still spawn `ctx-start` because only it reports dubious ownership. Otherwise reads cwd (`workspacePaths` for Antigravity, `cwd` for Claude/Codex) and session ID (`conversationId` / `session_id`) from stdin, clears other tools' inherited session ID env vars, runs `ctx-start --session`, and outputs prefixed with `[z-agent hook]` (`injectSteps` `systemMessage` JSON for Antigravity, `hookSpecificOutput` JSON for Codex, plain text for Claude), including `ctx-start: skip` (logged as `skip`) and `ctx-start: warning` on ancestor contexts or dubious git ownership (logged as `warn`). Always exits 0. SessionStart and turn modes emit nothing (Antigravity `{}`) on error, 4s timeout, invalid stdin, or Antigravity subagents (`parentConversationId`). Appends one line per run to `~/.local/state/z-agent/hook.log` (capped at 32KiB) |
| `ctx-remind` | Prints the per-turn reminder: an instruction to end every reply with `z-agent: on <workspace>/<context>` (or `z-agent: off` unless the worktree binding exists or the session is bound to the topic), then branch `metrics:` and up to three strategy focus lines when `STRATEGY.md` exists, then the open TODO count and next item when a context resolves (an empty TODO gets a write-it-first line), and finally a single `- Language:` line from `_ctx_lang.py` when `reply_language` or `context_language` is active (`context_language` is omitted outside a resolved context or workspace). Falls back to `ctx_resolve_ws` when `ctx_resolve_ctx` fails so main checkouts and unbound dir-mode sessions still pick up workspace language overrides while keeping `z-agent: off`. Read-only |
| `ctx-start` | Single-command session start: runs `ctx-init` if needed (no binding yet, or a first start killed before its bootstrap commit), then `ctx-session`, `ctx-workspace`, and `ctx-status` (sharing a lesson cache and time budget when lessons exist). Lists backlog item files (`B<n>-*.md`) in the context directory under `Files to read` right after `HANDOFF.md`, and lists `rules/attached/agent_context.md` last on attach and on choice prompts. Prints a `Status line:` (`z-agent: on <workspace>/<context>` on attach, `z-agent: off` on `--no-topic`) to supersede an earlier `[z-agent turn]` line after mid-turn changes. Moves blocks exceeding the 9,000-byte / 240-line budget atomically to session-suffixed `~/.local/state/z-agent/spill/ctx-start-*.txt` files, lists them under `Files to read`, sweeps stale spill files older than 24 hours, and sweeps expired `--no-topic` markers older than 30 days (`CTX_NO_TOPIC_TTL`). Handles dir-mode topic selection/rebinding and `--no-topic`, unbound same-name worktree prompts (B5), archived-context prompts without writing, and ancestor-context or dubious-ownership warnings (`ctx-start: warning`) without attaching. On a worktree attach, creates or repairs the `.z-context` shortcut (listed in `info/exclude`) |
| `ctx-session` | Appends a session ID to `HANDOFF.md` `sessions:` in block format (deduplicated; defaults to `YYYY-MM-DD-N`). Keeps the newest 5 IDs, dropping the oldest. Edits under `.git/ctx-handoff.lock`, so parallel starts keep every ID within that limit. Commits each changed HANDOFF that differs from HEAD only in `sessions:` (unsaved edits stay out). Under ctx-start (`CTX_SESSION_DETACH=1`) the commit runs detached without warnings; run directly, a failed commit only warns. In dir mode, requires `--topic` and removes the session ID from any other topic (never removes date IDs) |
| `ctx-workspace` | Prints workspace `AGENTS.md` and evaluated lessons for the current worktree, dir-mode directory, or git checkout with an existing workspace. Invoked by `ctx-start`. Read-only |
| `ctx-lessons` | Evaluates and prints workspace lessons for the current worktree, dir-mode directory, or git checkout with an existing workspace (`--ref REV` to evaluate against another commit). Read-only |
| `ctx-init` | Bootstraps workspace and branch directories, registers local bindings in `~/.local/state/z-agent/links.json` (with zero writes inside the working tree), and wires hooks. Idempotent. New directories are built in a temp dir and moved in under `.git/ctx-init.lock`, so parallel first starts are safe. Every new context (worktree, kept `<name>-N`, or dir-mode topic) holds a marker under `.git/ctx-pending/` until its bootstrap commit lands, and a later run from that checkout or directory finishes an interrupted bootstrap. Writes `workspace.json` for new workspaces; stops with `--main-branch <branch>` instructions if the main branch cannot be detected. Supports `--existing continue|keep` on same-name collisions, `--existing fresh` to start beside an archived context of the same checkout (it stops otherwise), `--on [--topic <topic>] [--nested]` / `--off` for dir mode (prompting with `ctx-init: confirm nested workspace` without writing when an ancestor already has dir mode enabled; `--off` removes the local binding and prints `Status line: z-agent: off`), and `--prune [--dry-run \| <path> ...]` to inspect or remove stale bindings (used by `/z-ctx-prune`) |
| `ctx-status` | Reports focus goals, tier, effective language config (when configured or overridden at workspace scope), promotion triggers, HANDOFF health (line count, one-line rule, freshness), decision counts, workspace backlog open/hold counts with this context's items and one warning when backlog checks fail (details in `ctx-backlog`), recent history H1s, active branches, cleanup and stale candidates, and lesson expiration candidates. In dir mode, skips changed file counts and cleanup or stale candidates |
| `str-status` | Prints compact standalone strategy summary (focus, deadlines with upcoming/overdue warnings, non-goals, missing layer files, principles paths, and rubric gap count). Warns about a passed or malformed `review_by`, unknown `active_layers` names, listed `okr`/`promo` layers lacking `okr_file`/`promo_file`, active layers without a section, and more than 60 lines. Reports a broken `.strategy` symlink (exit 1) and works in any directory even when `.context` is broken or absent. Read-only |
| `ctx-decide` | Counts decisions in this context's history (new vs. legacy format, complete fields, decider breakdown, superseded, active outside HANDOFF) and prints the next ID. Validates today's history (decisions and `★ Impact:` entries) and `HANDOFF.md`; exits 1 on issues. Read-only |
| `ctx-promote` | Promotes a context from `lite` to `full`, undoing its changes if the save fails and finishing an uncommitted `tier: full` promotion on retry. Prints the full-tier directory guide after promoting |
| `ctx-impact` | Aggregates `## ★ Impact:` entries across all workspaces (including `_archive/`, skipping `abandoned` contexts) by goal ID, `rp:`, and branch, deduplicating matching titles per context (preferring `Measured`), labeling missing/unrecognized `Change` as `unknown`, and warning on lint issues. Validates `YYYY-MM-DD` on `--since`/`--until` and supports `--gaps` (resolves `promo_file` from `STRATEGY.md`, then `promo/checklist.md`, then `promo/*checklist*.md`). Read-only |
| `ctx-archive` | Marks a context `merged` or `abandoned` and moves it to `_archive/` (suffixing `-2`, `-3` on collision). Detaches the linked checkout and cleans up branch/tracking refs by default (`--keep-worktree` to keep attached), first keeping a backup ref under `refs/z-agent/archived/` for any local commit that would become unreachable, keeping diverged or symbolic tracking refs intact, and reporting git errors if branch deletion fails. Requires a valid `## ★ Impact:` entry (colon and `KR`/`Change`/`Evidence` lint) for `--merged` (`--no-impact` to bypass). Removes the worktree's `.z-context` shortcut with its binding. Checks everything before changing anything and undoes the move if the commit fails |
| `ctx-restore` | Lists archives (`--list`) or moves `_archive/<name>` back to the name in HANDOFF `topic:`/`branch_dir:` with `status: active`, appending the required `--reason` to today's history file. `--worktree <path>` (worktree contexts, basename must match) adds a worktree on a leftover local branch or a new branch from local main, binds an existing linked worktree on the HANDOFF branch, or reattaches a detached leftover directory in place from the backup ref or local main. Frees the archive's backup ref name so the next archive can reuse it, deleting the ref when the attached checkout already holds its commit and otherwise moving it to `refs/z-agent/restored/<ws>/<archive>/<sha>`. Inside herdr (`HERDR_ENV=1`) it opens the attached checkout with `herdr worktree open --cwd <repo>` so it shows as a child of the repo's workspace, and only reports a failure because the restore is already committed. Checks everything before changing anything and undoes the branch, worktree, binding, and move if the commit fails |
| `ctx-save` | Stages and commits only the current branch or topic scope (flock + literal pathspecs), exiting 0 with `no changes` when staging leaves nothing to commit. Updates `updated:` when `HANDOFF.md` changed. Runs `ctx-decide` after committing and prints warnings without blocking, plus a warning when `TODO.md` has no items. Rejects unknown, duplicate, or conflicting flags and extra arguments; supports `--workspace` (also commits the workspace's top-level files, for user-approved `AGENTS.md` edits, and names only the workspace in the subject when the context directory has no changes), `--archived <ws>/<name>`, `--lesson <file>` (one file name; glob characters are refused), `--backlog <file>` (one file in workspace `_backlog/`, with the same name checks; refuses to commit the deletion of a `B<n>-*.md` item whose number no other file holds and points to `ctx-backlog drop`), and `--` before a message starting with `-` |
| `ctx-backlog` | Lists the workspace `_backlog/` sorted by priority then number, with open/hold counts, the next `B<n>` (counting `_backlog/`, context directories, and `_archive/`), and checks (forbidden links, missing or invalid fields, file name vs `id:`, duplicate numbers). `--all` covers every workspace without an active context. `take B<n>` moves the item into the current context directory, adds it to `TODO.md`, fills empty `HANDOFF.md` `metrics:` and `bug:`, and commits it all in one commit. `drop B<n> "<reason>"` appends the reason, moves the item to `_archive/_dropped/` so its number stays counted, and commits both paths in one commit. Listing is read-only and exits 0 even with warnings |
| `ctx-resolve` | Prints the active context directory (`CTX_DIR`) on line 1 and resolved context repo root (`CTX_DATA`) on line 2 (or JSON with `--json`). Supports `--topic <topic>`. Cross-platform extension contract for companion tools |
| `z-fanout` | Fans out GitHub issue URLs, custom trackers from `~/.config/z-agent/fanout.d/*.py`, or plain-text tasks into child herdr or Orca worktree workspaces and yolo-mode agent sessions |
| `z-gauntlet` | Runs the cross-tool Builder vs. blind harsh Critic loop (`detect`, `init`, `schema`, `check`, `review-criteria`, `run` with `--resume` to continue an earlier run and `--pass-level beat\|match\|near` to let ties or small gaps pass, `prune`) across Antigravity, Claude Code, and Codex, storing run specs, bars, state, `progress.html`, a copy of each round's output, and deliverables (unless `init --workdir <project>` is given) under `~/.local/state/z-agent/gauntlet/` (overridable via `Z_GAUNTLET_STATE_DIR`) and auto-sweeping older inactive runs to keep the 10 most recent across all projects (`Z_GAUNTLET_RETENTION_COUNT`, `0` disables auto-sweep) |

In dir mode, `ctx-status`, `ctx-decide`, `ctx-save`, `ctx-workspace`, `ctx-lessons`, `ctx-backlog`, `ctx-promote`, and `ctx-archive` accept `--topic <topic>`.
If a session ID (`ANTIGRAVITY_CONVERSATION_ID`, `CODEX_THREAD_ID`, `CLAUDE_CODE_SESSION_ID`) is bound to a topic, it is cross-checked against `--topic` and stops on mismatch (or if multiple non-empty env IDs disagree).
When `--topic` is omitted, scripts use the topic bound to the session ID, or the sole topic if only one exists; otherwise they stop. A session recorded by `ctx-start --no-topic` stops in these scripts with or without `--topic`.
`ctx-start --topic` binds an unbound session or resolves a duplicate binding; when the session is already uniquely bound to another topic, it prompts for confirmation and moves the ID only when `--rebind` is passed (if an env ID differs from `--session`, it checks consistency before prompting or binding).
`ctx-workspace`, `ctx-lessons`, `ctx-backlog` (list and `drop`), `ctx-config`, `ctx-save --lesson`, and `ctx-save --backlog` work without a topic in dir mode and also resolve an existing git repository workspace (matching `workspace.json` without creating one) from a main checkout; tree conditions on lessons report unknown in non-git directories.
Linked worktrees reject `--topic` and ignore session IDs for resolution.

### Extension Contract (`bin/ctx-resolve`)

External companion tools can share context resolution across Linux, macOS, and Windows without duplicating worktree or dir-mode logic by invoking `~/.config/z-agent/bin/ctx-resolve`:

```bash
~/.config/z-agent/bin/ctx-resolve [--topic <topic>] [--json]
```

- On Windows, launch `ctx-resolve.cmd` by its full path unless the call goes through PowerShell.
- Omit `--topic` when no topic was given. On failure, `ctx-resolve` writes to stderr and exits non-zero.
- Default output prints `CTX_DIR` (active worktree or topic directory) on line 1 and `CTX_DATA` (resolved context repository root) on line 2. Override notices and errors go to stderr only.
- With `--json`, stdout is a JSON object with `ctx_dir`, `ctx_data`, `workspace`, `ws_dir`, `branch_dir`, `mode`, `topic`, and `checkout`.
- Resolution matches the built-in `ctx-*` scripts, including ignoring decoy `.agent-context` symlinks in linked worktrees, rejecting non-empty topics in worktrees, and resolving dir-mode topics by `--topic`, session ID, or sole topic.

`tests/` holds the test suite. Every test runs in temporary directories and never touches live context. Run everything with `tests/run` (POSIX) or `python tests/run.py` (Windows/POSIX), or target specific suites:

- `ctx-archive` / `ctx-save`: `tests/test_archive_save.sh`
- `ctx-restore`: `tests/test_restore.sh`
- `.githooks/pre-commit` (5MB guard): `tests/test_precommit.sh`
- `ctx-init` / `_ctx_core.py`: `tests/test_init_resolve.sh`
- Concurrent bootstraps and HANDOFF edits (`ctx-init` lock and move, `ctx-session` and `ctx_fm_set` lock in `_ctx_handoff.py`, killed HANDOFF writers, `CTX_INIT_BARRIER` and `CTX_HANDOFF_BARRIER` test hooks): `tests/test_concurrency.sh`
- Dir mode (`ctx-init --on` / `--off`): `tests/test_dir_mode.sh`
- Dir-mode resolution (`--topic`, session ID, reduced features, sibling alerts): `tests/test_dir_resolve.sh`
- Path resolution / `ctx-resolve` extension contract / `ctx-setup`: `tests/test_paths.sh`
- `ctx-status` (including the full-tier guide from `_ctx_tiers.py`): `tests/test_status.sh`
- Strategy layer (`str-status`, `_ctx_strategy.py` with the `ctx-status` and `ctx-impact` strategy reads, `ctx-setup --strategy`, `active_layers`, `z-str-*` skills): `tests/test_strategy.sh`
- `ctx-decide` / `_ctx_decisions.py` / `ctx-save` warnings / `ctx-promote`: `tests/test_decide.sh`
- `ctx-install` / `_ctx_jsonspan.py` / `rules/` / `skills/`: `tests/test_install.sh`
- `z-fix-fanout` (`bin/z-fanout`, `prompts/task-core.md`, `fanout.d/*.py` drop-in hooks): `tests/test_fanout.sh`
- `z-gauntlet-loop` (`bin/z-gauntlet`, `skills/z-gauntlet-loop/SKILL.md`): `tests/test_gauntlet.sh`
- `z-gauntlet` critic isolation from global instructions (needs the real CLIs, no login): `python tests/check_critic_isolation.py`
- `ctx-hook`, `ctx-remind`, and first starts killed at its timeout: `tests/test_hook.sh`
- Publish guard (`_ctx_publish.py`, `ctx-hook <tool> publish`, `publish.d` drop-ins, `PreToolUse` install and removal): `tests/test_publish.sh`
- Global and workspace config (`_ctx_lang.py`, defaults, `publish_confirm`, `ctx-config`, `ctx-setup --reply-lang`/`--context-lang`/`--publish-confirm`, `ctx-remind`, `ctx-hook`, `ctx-status`): `tests/test_lang.sh`
- `ctx-start` / `ctx-session`: `tests/test_start.sh`
- Dir-mode `ctx-start` (topic list, binding, ID migration, `--no-topic`): `tests/test_dir_start.sh`
- Same-name collisions (B5 choices, `--existing`, kept `-N` recovery after binding loss or data-repo move, archive `-2`, binding-matched detach, archived-context prompt): `tests/test_same_name.sh`
- Topic archiving: `tests/test_dir_archive.sh`
- Unified local bindings (`links.json`, read-only directories, `--prune`, `ctx-setup --migrate-links`, malformed registry safety, `.z-context` shortcut): `tests/test_links.sh`
- `ctx-workspace` / `ctx-lessons` / `ctx-save --lesson` / `ctx-save --workspace`: `tests/test_workspace.sh`
- `ctx-save --backlog` / `ctx-backlog` / `_ctx_backlog.py`, and the backlog parts of `ctx-status` and `ctx-start`: `tests/test_backlog.sh`
- `_ctx_lessons.py`: `tests/test_lessons.sh`
- English/Korean dual-language parsers: `tests/test_i18n_parsers.sh`
- Public-release string lint across tracked files: `tests/test_public_strings.sh`
- Documentation links, subdirectory README coverage, English-only public docs, and Mermaid fences: `tests/test_docs.sh`
- Workspace name derivation and traversal (`_ctx_core.py`, `ctx-impact`, `ctx-setup`): `tests/test_names.sh`

### Workspace Names and `workspace.json`

Workspaces correspond to main repositories and are named automatically from their path (no registration step or prompt).
Because `git rev-parse --git-common-dir` locates the main repo from any worktree (plain `git worktree` or worktree managers such as herdr, Orca, Claude Code, Codex), worktree locations are never stored, and the main checkout shares one workspace with all of its worktrees.

- Paths under `~` replace `/` with `-` (`~/dev/my-app` -> `dev-my-app`). Paths outside `~` strip the leading `/` (`tmp-scratch` for `/tmp/scratch`) or, on Windows, drop the drive colon (`D-dev-my-app` for `D:\dev\my-app`).
- Characters outside ASCII letters, digits, and `._-` become `_`, and leading dots are stripped (`~/.config/nvim` -> `config-nvim`). Non-ASCII paths are NFC-normalized before mapping and ownership comparison so macOS NFD and Linux NFC match the same workspace. `~` itself and `/` are rejected.
- If another path already claims a name, `-2`, `-3`, etc. are appended. Ownership is determined by `path` in each workspace's `workspace.json`.
  Directories without `workspace.json` and symlinks are never reused for new workspaces.
- `workspace.json` has the form `{"path": "~/dev/my-app", "main_branch": "main"}`, plus optional `"reply_language"` and `"context_language"` overrides managed by `ctx-config --workspace`. `ctx-init` writes it on workspace creation with a `~`-relative path for portability and never prompts for language (workspaces inherit `~/.config/z-agent/config.json` automatically; set `"auto"` at workspace scope to explicitly opt out of a global language). Main branch detection checks `origin/HEAD`, `main`, then `master`; if none exist, `ctx-init` stops and asks for `ctx-init --main-branch <branch>`.

### Global Config (`~/.config/z-agent/config.json`)

Machine-local settings shared by every workspace. `ctx-config --global` shows and edits them.

| Key | Default | Values |
|---|---|---|
| `reply_language` | `auto` | Language name or ISO code, or `auto` (follow the prompt) |
| `context_language` | `auto` | Language name or ISO code, or `auto` |
| `publish_confirm` | `off` | `off`, `ask` (tool prompt that respects "always allow"), `force_ask` (prompt every time), `deny` (block and have the user run it) |

- Every key has a default and appears in the file. `ctx-setup` and `ctx-install` add missing keys with their defaults and never overwrite a user's value. A new key must be added to `DEFAULTS` in `bin/_ctx_lang.py` with its default.
- `publish_confirm` is global only, since it is a safety switch. A missing key means `off`. An invalid value or unreadable file means `force_ask`. Sessions started with `--dangerously-skip-permissions` auto-approve every prompt, `force_ask` included, so only `deny` stops a publish there. It blocks the call and tells the agent to show the target and full text and let the user run it.
- The publish guard matches shell commands anywhere in the command string, so `bash -c` and `&&` chains are caught, and a command that only mentions `git push` (for example in a commit message) also asks. A publish hidden inside a script is not caught. Companion repos add targets as `~/.config/z-agent/publish.d/*.json`:

  ```json
  {"commands": ["\\brepo\\s+upload\\b"], "mcp": [{"server": "tracker", "tool": "create_.*|update_.*"}]}
  ```

  Shell regexes are searched anywhere in the command. MCP `server` and `tool` regexes must match the whole name (Antigravity `call_mcp_tool` `ServerName`/`ToolName`, Claude `mcp__<server>__<tool>`, split at the first `__`, so Claude plugin servers appear as `plugin_<plugin>_<server>`). MCP tools that Antigravity exposes under their own names, outside `call_mcp_tool`, are not covered.
