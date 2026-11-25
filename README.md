# z-agent

Persistent **context handoff** and **strategy alignment** framework for AI coding sessions (Antigravity, Claude Code, and Codex).

When a single task spans multiple sessions, prior design decisions, dead ends, and reproduction commands get lost—and day-to-day execution drifts from quarterly goals. `z-agent` stores context and strategy state in separate git repositories and loads the relevant parts automatically.

It works with plain `git worktree` in any terminal as well as worktree managers (such as herdr or Orca), with zero dependency on personal dotfiles.

## Quick Start

Requirements: macOS 12.3+ or Linux, bash 3.2+, git 2.31+, and python3 3.7+.

```bash
# 1. Clone this repository anywhere you like
git clone <repo-url> ~/dev/z-agent

# 2. Link context & strategy repos, run checks, and install rules, skills, and hooks
~/dev/z-agent/bin/ctx-setup --context ~/z-agent-data/context --strategy ~/z-agent-data/strategy --install --with strategy
```

- If `--context` or `--strategy` does not exist or is empty, `ctx-setup` creates it and runs `git init`. Context, strategy, and code must be separate git repositories; if you are migrating an existing non-git strategy or context folder, run `git -C <path> init` first and retry.
- Setting up git remotes (`git push`) is optional and up to the user.
- Run the same command a second time. Setup is complete when every line reports `OK` (or `INFO` for optional items) with no `FIX`, `WARN`, or `FAIL`. Add `--test` to run `tests/run` at the end.
- If you linked a new strategy repo, run `/z-str-init` (`$z-str-init` in Codex) in your next session to populate OKRs, deadlines, non-goals, and growth criteria (accepts plain text or `.md`/`.csv` files).

## How It Works

### 1. Context Layer (`.context` -> `~/z-agent-data/context`)

In any **git linked worktree**, the SessionStart hook (`bin/ctx-hook`) runs `bin/ctx-start`. On first visit, it creates `workspaces/<workspace>/<branch_dir>/` inside the context repo and symlinks `.agent-context` at the worktree root (registered in `.git/info/exclude`).

| File | Purpose |
|---|---|
| `HANDOFF.md` | Session entry point: status, next steps, one-line links to confirmed decisions and dead ends, and repro/verify commands (150 lines max) |
| `TODO.md` | Action items for this branch |
| `history/YYYY-MM-DD-<slug>.md` | Append-only daily log for decisions (`## ✓ Decision: D<n>`), failures (`## ✗ Dead End:`), and impact (`## ★ Impact:`) |
| `00_playground/` | Temporary scratch output (only `shared/` is committed) |
| `../_backlog/` | Workspace backlog, one `B<n>-<slug>.md` file per item. `ctx-backlog take` moves an item into the branch directory when work starts |
| `../lessons/` | Conditional workspace lessons shared across branches, injected only when HEAD and host match |

Branches start in `lite` tier and promote to `full` (`01_research/` through `05_decision/`) via `ctx-promote`. Finish with `/z-ctx-archive` (`$z-ctx-archive` in Codex).

Outside linked worktrees (main checkouts, regular branches, non-git directories), `ctx-start` skips by default. Opt in per directory with `/z-ctx-on [topic]` and disable with `/z-ctx-off`. In an enabled directory, a new session picks a topic or proceeds without one.

### 2. Strategy Layer (`.strategy` -> `~/z-agent-data/strategy`)

Works standalone in **any session** (even where context is not active) and integrates with context when both are enabled.

- `STRATEGY.md` (under 60 lines) is the lightweight entry point loaded at session start, with `active_layers` (`[okr, promo, deadlines, non_goals]`) so any organization or solo developer can enable only the layers they use.
- Detailed `okr/YYYY-qN.md` and `promo/checklist.md` load on demand; `raw/` snapshots stay out of default context.
- Universal working principles live in `_template_strategy/principles.md`; optional organization-specific extensions live in `.strategy/principles.local.md`.

| Skill | Purpose |
|---|---|
| `/z-str-init [file-or-notes]` | Initialize strategy data from plain text, `.md`/`.csv` files, or Q&A (user-invoked only) |
| `/z-str-update [file-or-notes]` | Update OKRs (quarter rollover), deadlines, non-goals, or rubric without deleting history (user-invoked only) |
| `/z-str-next` | Rank top 1–3 next tasks by priority and deadline |
| `/z-str-review` | Review goal progress and missing rubric evidence (`ctx-impact --gaps`) |
| `/z-str-check [task-or-file]` | Audit a task or design doc against active goals and non-goals |

## Optional Rule Modules

`ctx-install` detects installed tools (`~/.gemini/config` or `~/.gemini/antigravity` for Antigravity, `~/.claude` for Claude Code, `~/.codex` for Codex) and installs rules, skills, and hooks only for detected tools.

| Module | Default | Purpose |
|---|---|---|
| `publishing_approval` | Enabled on first install | Require explicit user approval before external publishing (GitHub, issue trackers, code review tools, etc.) |
| `strategy` | Disabled | Load standalone strategy guidance (`agent_strategy.md`) across all sessions |

```bash
~/dev/z-agent/bin/ctx-install --with strategy
~/dev/z-agent/bin/ctx-install --without publishing_approval
~/dev/z-agent/bin/ctx-install --check
~/dev/z-agent/bin/ctx-install --uninstall
```

## Common Commands

| Command | Purpose |
|---|---|
| `bin/ctx-setup` | Check environment, link `.context` / `.strategy` repos, `--install`, `--test` |
| `bin/ctx-install` | Install rules, skills, and SessionStart and per-turn hooks for detected tools; `--check`, `--uninstall` |
| `bin/ctx-start` | Single-command session start (`ctx-init`, `ctx-session`, `ctx-workspace`, `ctx-status`) |
| `bin/ctx-status` | Show context status, HANDOFF health checks, promotion triggers, and cleanup or stale candidates |
| `bin/str-status` | Print compact standalone strategy summary (focus, deadlines, non-goals, rubric gaps) |
| `bin/ctx-decide` | Count and validate decision records (`## ✓ Decision: D<n>`) and show the next decision ID |
| `bin/ctx-impact` | Aggregate `## ★ Impact:` entries by goal, rubric (`rp:`), or branch, and list `--gaps` |
| `bin/ctx-save` | Commit only the current branch (or topic) scope safely under a file lock |
| `bin/ctx-backlog` | List and check workspace backlog items (`--all` for every workspace), `take` one into the current context, or `drop` one into `_archive/_dropped/` |
| `bin/ctx-promote` | Promote a context from `lite` to `full` |
| `bin/ctx-archive` | Move a context to `_archive/` and detach its worktree |

## Further Reading

- [SETUP.md](SETUP.md): Detailed setup steps, interactive path prompts, and per-tool install paths
- [AGENTS.md](AGENTS.md): Full operating manual, file formats, conditional lessons, and script reference
