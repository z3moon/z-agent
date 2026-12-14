# `rules/`: Agent Rule Modules

Markdown rule files loaded into AI coding sessions by [`bin/ctx-install`](../bin/README.md). Every file here except this `README.md` is managed by `ctx-install` (which explicitly skips `README.md`).

## Modules

| File | Module name | Default | Purpose |
|---|---|---|---|
| `agent_context.md` | Core (always enabled) | Always on | SessionStart startup flow (`ctx-start`, reading the files it lists) and session-wide rules (user-only dir mode, `/z-ctx-archive`, `[z-agent turn]` footer and language, `ctx-config`, workspace backlog/lessons commands) |
| `publishing_approval.md` | `publishing_approval` | On at first install | Require explicit user approval before any externally visible action (GitHub PRs/pushes/comments, issue trackers, code review tools, emails, chat). Also installs the PreToolUse publish guard, which `publish_confirm` in `~/.config/z-agent/config.json` turns on |
| `agent_strategy.md` | `strategy` | Opt-in (`--with strategy`) | Standalone strategy guidance loaded in any session when `.strategy/STRATEGY.md` exists, even outside context-enabled directories |

No separate state file tracks enabled modules; the symlinks installed per tool are the source of truth.

[`attached/agent_context.md`](attached/agent_context.md) holds the rest of the agent-context protocol: choice prompts, dir mode, upkeep of `HANDOFF.md` / `TODO.md` / `history/`, and its prohibitions. `ctx-install` never links it. `ctx-start` lists it under `Files to read` when it attaches a context or prints a choice prompt, so sessions where agent-context is off load only the short core rule.

## Managing Modules

```bash
# Enable or disable optional modules
~/.config/z-agent/bin/ctx-install --with strategy
~/.config/z-agent/bin/ctx-install --without publishing_approval

# Inspect installed links and hooks without modifying files
~/.config/z-agent/bin/ctx-install --check

# Remove symlinks, managed blocks, and hooks installed by this clone
~/dev/z-agent/bin/ctx-install --uninstall
```

On Windows, uninstall with `python "$HOME/dev/z-agent/bin/ctx-install" --uninstall` instead (see [Windows Notes](../SETUP.md#windows-notes)).

## Per-Tool Install Targets

| Tool | Rule symlink directory | Notes |
|---|---|---|
| Antigravity | `~/.gemini/config/rules/` | Symlinks point through `~/.config/z-agent/.code/rules/` |
| Claude Code | `~/.claude/rules/` | Symlinks point through `~/.config/z-agent/.code/rules/` |
| Codex | `~/.codex/rules/` + managed block in `~/.codex/AGENTS.md` | Codex does not auto-load `.md` files from `~/.codex/rules/`, so `ctx-install` maintains a delimited block in `~/.codex/AGENTS.md` |

If a tool's rules directory or `~/.codex/AGENTS.md` is itself a symlink (for example, managed by a dotfiles repo), `ctx-install` leaves the target untouched and reports missing links with exit code `3`.

See [SETUP.md](../SETUP.md#4-install-details-ctx-install) for full installer details and [README.md](../README.md) for the project overview.
