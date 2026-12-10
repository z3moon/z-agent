# `bin/`: CLI Commands and Internal Helpers

All executable commands live in `bin/` and resolve the repository root from their own path, so no `PATH` changes are required. Installed rules, skills, and hooks invoke them through `~/.config/z-agent/.code/bin/`.

Requirements: macOS 12.3+ or Linux, `bash` 3.2+, `git` 2.31+, and `python3` 3.7+ (standard library only; locking uses Python `fcntl.flock`, with no external `flock` CLI).

## Setup and Installation

| Script | Role |
|---|---|
| `ctx-setup` | Check prerequisites, link `.context` and `.strategy` repos, set optional global settings (`--reply-lang`, `--context-lang`, `--publish-confirm`) and add missing config keys with their defaults, auto-wire `.githooks`, inspect/migrate local context bindings (`--migrate-links`), and optionally run `--install` and `--test` |
| `ctx-config` | View or update global (`~/.config/z-agent/config.json`) and workspace (`workspace.json`) `reply_language` and `context_language` settings, plus global-only `publish_confirm` |
| `ctx-install` | Link `~/.config/z-agent/.code` and install rules, skills, and hooks for Antigravity, Claude Code, and Codex (`--check`, `--uninstall`, `--tools`, `--with`, `--without`) |

## Session Lifecycle and Hooks

| Script | Role |
|---|---|
| `ctx-hook` | Entry point wired into `SessionStart` and per-turn hook events (`ctx-hook <tool> [turn]`) and the PreToolUse publish guard (`ctx-hook <tool> publish`, prints nothing unless it asks); injects the `ctx-start: skip` line for inactive dirs (writing it without spawning `ctx-start`, and inlining global reply language for turns, in plain non-git dirs) and logs to `~/.local/state/z-agent/hook.log` |
| `ctx-remind` | Print the per-turn reminder (`z-agent: on/off` footer, branch metrics, strategy focus, next open TODO item, and effective reply/context language) |
| `ctx-start` | Single-command session startup: runs `ctx-init` if needed, `ctx-session`, `ctx-workspace`, and `ctx-status` within a 9,000-byte / 240-line budget (spilling overflow to `~/.local/state/z-agent/spill/` and sweeping expired `--no-topic` markers after 30 days), listing the attached protocol under `Files to read`, and creating or repairing a worktree's `.z-context` shortcut |
| `ctx-init` | Bootstrap workspace and context directories under `.git/ctx-init.lock`, register local bindings in `~/.local/state/z-agent/links.json`, and manage dir mode (`--on [--topic] [--nested]`, `--off`), stale binding inspection/cleanup (`--prune [--dry-run \| <path> ...]`), and collision flags (`--existing`, `--main-branch`) |
| `ctx-session` | Append and deduplicate session IDs in `HANDOFF.md` `sessions:` (newest 5) under `.git/ctx-handoff.lock` |
| `ctx-save` | Stage and commit only the active branch or topic scope under `.git/ctx.lock` and literal pathspecs; supports `--workspace`, `--lesson`, `--backlog`, and `--archived` |
| `ctx-promote` | Promote a context from `lite` to `full` (`01_research/` through `05_decision/`) and print the directory guide |
| `ctx-archive` | Mark a context `--merged` or `--abandoned`, move it to `_archive/`, validate `## ★ Impact:` (or `--no-impact`), and detach linked worktrees safely with backup refs, removing their `.z-context` shortcut |
| `ctx-restore` | List archived contexts (`--list`) or move one back to its original name with `status: active` and a history entry, optionally attaching a worktree (`--worktree`): new from a leftover branch or local main, an existing linked worktree, or a detached leftover directory reattached in place. Deletes the backup ref when the checkout holds its commit, else moves it to `refs/z-agent/restored/`. Inside herdr it opens the checkout under the repo's workspace |

## Inspection, Decisions, Backlog, and Strategy

| Script | Role |
|---|---|
| `ctx-status` | Print focus goals, tier, promotion triggers, `HANDOFF.md` health, decision counts, backlog summary, recent history H1s, active branches, and cleanup or expiration candidates |
| `ctx-workspace` | Print workspace `AGENTS.md` and evaluated lessons for the current worktree or directory (read-only) |
| `ctx-lessons` | Evaluate and print workspace `_lessons/*.md` against HEAD or `--ref REV` (read-only) |
| `ctx-decide` | Count and lint `## ✓ Decision: D<n>` entries, `## ★ Impact:` entries in today's history, and `HANDOFF.md` links; prints the next decision ID |
| `ctx-backlog` | List and lint `_backlog/B<n>-*.md` (`--all` for every workspace), `take B<n>` into the active context (adding it to `TODO.md` and filling empty `HANDOFF.md` `metrics:` and `bug:`), or `drop B<n> "<reason>"` into `_archive/_dropped/` |
| `ctx-impact` | Aggregate `## ★ Impact:` entries across all workspaces by goal ID, `rp:`, and branch, with `--since`, `--until`, and `--gaps` |
| `str-status` | Print a standalone summary of `.strategy/STRATEGY.md` (focus, deadlines, non-goals, principles paths, rubric gaps) from any directory |

## Internal Helpers

Helper modules prefixed with `_` are sourced or invoked by the CLI scripts above and are not intended as user-facing commands.

| File | Used by | Role |
|---|---|---|
| `_ctx-lib.sh` | Shell `ctx-*` scripts and `str-status` | Shared repo/context/topic path resolution, scoped git commits with `flock`, and the external extension contract |
| `_ctx_backlog.py` | `ctx-backlog`, `ctx-status`, `ctx-save`, `ctx-start` | Parse, sort, number, and lint `B<n>-<slug>.md` backlog item files |
| `_ctx_decisions.py` | `ctx-decide`, `ctx-status`, `ctx-save` | Parse and validate `## ✓ Decision:` records and `HANDOFF.md` decision bullets |
| `_ctx_handoff.py` | `ctx-session`, `ctx-status`, `ctx-restore`, `_ctx-lib.sh`, `_ctx_backlog.py` | Locked, atomic `HANDOFF.md` frontmatter edits, `sessions:` parsing, and the Current Status first sentence for topic and archive lists |
| `_ctx_impact.py` | `ctx-impact`, `ctx-status`, `ctx-archive`, `_ctx_decisions.py` | Shared parser and linter for `## ★ Impact:` entries |
| `_ctx_jsonspan.py` | `ctx-install` | Byte-preserving JSON member add, replace, and remove for tool hook configs |
| `_ctx_lang.py` | `ctx-config`, `ctx-setup`, `ctx-install`, `ctx-remind`, `ctx-hook`, `ctx-status` | Global config defaults (`DEFAULTS`), `publish_confirm`, global and workspace `reply_language` / `context_language` validation and merging, and `[z-agent turn]` formatting |
| `_ctx_lessons.py` | `ctx-lessons`, `ctx-workspace`, `ctx-status` | Evaluate `applies_if` conditions with OID caching and time budgets |
| `_ctx_publish.py` | `ctx-hook`, `ctx-install` | Publish target detection for the PreToolUse guard (built-in `git push`/`gh` patterns plus `~/.config/z-agent/publish.d/*.json`) and per-tool ask output |
| `_ctx_links.py` | `_ctx-lib.sh`, `ctx-init`, `ctx-hook`, `ctx-remind`, `ctx-start`, `ctx-status`, `ctx-archive`, `ctx-setup` | Locked local binding registry (`~/.local/state/z-agent/links.json`) for worktree and dir-mode contexts, the worktree `.z-context` shortcut, pruning, and legacy `.agent-context` migration |
| `_ctx_strategy.py` | `str-status`, `ctx-status`, `ctx-impact`, `ctx-remind`, `_ctx_backlog.py`, `_ctx-lib.sh` | Shared `STRATEGY.md` frontmatter and layer reader |
| `_ctx_tiers.py` | `ctx-status`, `ctx-promote` | Full-tier directory guide text shared across scripts |
| `_ctx_todo.py` | `ctx-remind`, `ctx-save` | Count open/done checklist items in `TODO.md` and warn when empty |

## Extension Contract

External companion tools can reuse `z-agent` context resolution without duplicating worktree or dir-mode logic by sourcing `_ctx-lib.sh` in a subshell:

```bash
bash -c 'source "$1" && ctx_resolve_ctx "$2" && printf "%s\n%s\n" "$CTX_DIR" "$CTX_DATA"' _ \
  ~/.config/z-agent/.code/bin/_ctx-lib.sh "$topic"
```

See [AGENTS.md](../AGENTS.md#extension-contract-bin_ctx-libsh) for stdout/stderr guarantees and full script behavior, or [README.md](../README.md) for the project overview.
