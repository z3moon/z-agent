# `skills/`: Slash Skills

Reusable skill definitions installed by [`bin/ctx-install`](../bin/README.md). `ctx-install` discovers skill directories containing `SKILL.md` and ignores this `README.md`.

Invoke skills with `/z-*` in Antigravity and Claude Code, or `$z-*` in Codex.

## Context Skills

| Skill | Invocation policy | Purpose |
|---|---|---|
| `z-ctx-on` | User-invoked only | Enable dir mode outside a git linked worktree, create or join a topic (default `main`), and bind the current session |
| `z-ctx-off` | User or natural language | Disable dir mode in the current directory by removing only its local binding while keeping topics and history intact |
| `z-ctx-archive` | User or natural language (confirmation-gated) | Run safety checks, archive the active worktree context or topic into `_archive/`, and detach linked worktrees |
| `z-ctx-restore` | User or natural language (confirmation-gated) | List archived contexts and restore one from `_archive/` with its history, attaching a new or existing worktree (`ctx-restore`) |
| `z-ctx-prune` | User or natural language (confirmation-gated) | Inspect stale local bindings in `~/.local/state/z-agent/links.json`, offer to archive remaining active contexts or topics, and prune approved stale bindings |

## Strategy Skills

| Skill | Invocation policy | Purpose |
|---|---|---|
| `z-str-init` | User-invoked only | Initialize `.strategy/` (`STRATEGY.md`, `okr/`, `promo/`) from plain text, pasted notes, `.md`/`.csv` files, or Q&A |
| `z-str-update` | User-invoked only | Update OKRs (quarter rollover), deadlines, non-goals, or growth rubric without deleting prior quarters |
| `z-str-next` | Read-only (user or natural language) | Recommend the top 1 to 3 next tasks ranked by priority, deadlines, and open contexts |
| `z-str-review` | Read-only (user or natural language) | Summarize progress against goals, aggregate landed impact, and report rubric gaps via `ctx-impact --gaps` |
| `z-str-check` | Read-only (user or natural language) | Audit a proposed task, idea, or design doc against active goals, deadlines, and non-goals |

## Task Workflow Skills

`z-fix`, `z-fix-fanout`, and `z-task-relay` share the per-task procedure in [`prompts/task-core.md`](../prompts/task-core.md).

| Skill | Invocation policy | Purpose |
|---|---|---|
| `z-fix` | User or natural language | Fix one issue link or plain-text task end to end in the current session (analyze, brief, fix, verify, cold review, local commit, report) |
| `z-fix-fanout` | User or natural language | Fan out GitHub issue URLs (or trackers added via `~/.config/z-agent/fanout.d/*.py`) or plain-text tasks into child herdr/Orca worktrees and yolo-mode agent sessions |
| `z-task-relay` | User or natural language | Run a repository's task list sequentially by handing one task at a time to a fresh subagent, verifying commits, and judging improvement proposals |
| `z-sync` | User or natural language | Interactively configure and manage periodic git repository sync (`z-sync`), AI conflict resolution, notifications, and OS timers |
| `z-gauntlet-loop` | User or natural language | Get the judging questions approved, then drive the Builder vs. blind Critic loop via `z-gauntlet` in the current session until output passes against a real reference bar |

## Invocation Guardrails

Write-gated skills (`z-ctx-on`, `z-str-init`, `z-str-update`) set both:

- `disable-model-invocation: true` in `SKILL.md` frontmatter (Antigravity and Claude Code)
- `allow_implicit_invocation: false` in `agents/openai.yaml` (Codex)

`tests/test_install.sh` checks these frontmatter and policy files on every run.

## Per-Tool Install Targets

| Tool | Skill symlink directory |
|---|---|
| Antigravity | `~/.gemini/config/skills/` |
| Claude Code | `~/.claude/skills/` |
| Codex | `~/.agents/skills/` |

See [SETUP.md](../SETUP.md#4-install-details-ctx-install) for installation options and [README.md](../README.md) for the project overview.
