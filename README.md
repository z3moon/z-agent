# z-agent

**Agents forget. Directories don't.**

Persistent, git-backed memory for AI coding sessions in **Antigravity**, **Claude Code**, and **Codex**.

`z-agent` attaches structured Markdown memory (`HANDOFF.md`, `TODO.md`, and append-only `history/`) to any project directory or git worktree, loads it automatically on session start, and stores everything in a separate git repository so your code tree stays clean. It runs on macOS, Linux, and Windows 11 with only `git` 2.31+ and Python 3.8+ (standard library only).

## Why z-agent

Multi-day tasks break down between sessions. Every fresh chat asks for the same background, forgets why an earlier option was rejected, and walks straight back into dead ends you already disproved. Long chat threads and `/compact` compress state in ways you cannot inspect or diff, built-in auto-memory mixes unrelated tasks without topic lifecycles, and manual notes fall behind the code.

| Approach | Inspectable & diffable | Survives new sessions & machines | Separates dead ends from decisions | Multi-tool (Antigravity, Claude, Codex) | Zero DB / runtime deps |
|---|---|---|---|---|---|
| Long chats & `/compact` | No (opaque summary) | No (tied to one thread) | Mixed in one scrollback | No | Yes |
| Built-in auto-memory | Limited (tool-managed) | Tool-specific | Mixes tasks; no topic lifecycle | One tool | Yes |
| Hand-edited `CLAUDE.md` / `AGENTS.md` | Yes | Yes (if committed to repo) | Manual | Partial | Yes |
| Vector / SQLite memory plugins | Limited | Requires DB sync | Automatic heuristic | Usually one tool | No (Node / DB runtime) |
| **`z-agent`** | **Plain git + Markdown** | **Central git repo** | **`HANDOFF.md` + append-only `history/`** | **One installer for all three** | **Python stdlib only** |

## Two ways to use it

- **Directory mode (any terminal or IDE):** Run `/z-ctx-on <topic>` (`$z-ctx-on` in Codex) in any project folder to enable memory. You can keep multiple topics in the same directory for parallel tracks; the next session asks which topic to attach or lets you skip memory.
- **Git worktree mode (automatic):** Open any git linked worktree (plain `git worktree add`, herdr, Orca, or similar) and the `SessionStart` hook bootstraps and attaches an isolated context automatically with one context per worktree.

**Why bind to a directory?** Scoping memory to a directory keeps the topic picker focused on the project you are in instead of a flat global list. Shared project instructions (`AGENTS.md`), `_backlog/`, and cross-topic `_lessons/` live once at the workspace level and load for every topic and worktree under that repo.

## What a session looks like

**Session 1** (turn memory on in a project directory, capture a decision and a dead end):

```text
You:   /z-ctx-on cache-migration
Agent: Enabled dir mode and created topic cache-migration.

You:   We are moving the shader cache to mmap. Cap it at 64 MB because mobile
       devices hit OOM kills around 128 MB. We tested zlib compression and it
       added 14 ms cold-start latency, so do not revisit zlib. Next step: write
       the eviction unit test.
Agent: Recorded Decision D1 and the zlib Dead End in history/2026-04-12-cache-migration.md,
       updated HANDOFF.md and TODO.md, and committed via ctx-save.
```

**Session 2** (close the chat and open a fresh session in the same directory):

```text
Hook:  [z-agent hook] ctx-start: choose a topic (cache-migration, or proceed without a topic)
You:   cache-migration
Agent: Attached to cache-migration and loaded HANDOFF.md.

You:   Should we compress cache entries with zlib so we can raise the limit to 128 MB?
Agent: Decision D1 caps the mmap cache at 64 MB due to mobile OOM kills around 128 MB,
       and zlib was already ruled out as a dead end after adding 14 ms cold-start latency
       (see history/2026-04-12-cache-migration.md). Next open item in TODO.md is the
       eviction unit test.
```

## How it fits together

Your code directories stay untouched, except for a `.z-context` shortcut symlink at each linked worktree's root that points to its context (listed in `info/exclude`, removed on archive). Directory-to-context bindings live in `~/.local/state/z-agent/links.json`, and all context state lives in one central git repository, organized by workspace and topic or worktree:

```mermaid
flowchart LR
  subgraph Code["Your Code Directories (Unpolluted)"]
    D1["~/dev/app (dir mode)"]
    W1["~/worktrees/lib/feat-a (worktree of ~/dev/lib)"]
    W2["~/worktrees/lib/fix-b (worktree of ~/dev/lib)"]
  end

  subgraph Store["Central Context Repo (~/z-agent-data/context)"]
    S1["workspaces/dev-app/ (topics, _backlog, _lessons, _archive)"]
    S2["workspaces/dev-lib/feat-a/"]
    S3["workspaces/dev-lib/fix-b/"]
  end

  D1 -->|"links.json binding"| S1
  W1 -->|"links.json binding"| S2
  W2 -->|"links.json binding"| S3
```

Inside each topic or worktree context, four pieces separate fast session boot from deep history:

```mermaid
flowchart LR
  Hook["SessionStart Hook (ctx-start)"] --> Handoff["HANDOFF.md (150-line cap, status, repro, links)"]
  Handoff --> Todo["TODO.md (active checklist)"]
  Handoff --> History["history/YYYY-MM-DD-slug.md (append-only decisions & dead ends)"]
  Handoff -.->|"ctx-promote (optional)"| Full["full tier: 01_research/ .. 05_decision/"]
```

Deterministic scripts handle the repetitive parts so agents do not drift:

- `ctx-save` commits only the active topic or worktree under file locking (`fcntl.flock` / `LockFileEx`) and literal git pathspecs, so parallel tabs or worktrees never corrupt the shared git index.
- Workspace lessons in `_lessons/` carry declarative conditions (`tree_has`, `tree_grep`, `os`, `host_has`). `ctx-start` evaluates them against HEAD, injects full text for matching lessons, and flags lessons whose conditions no longer hold on the main branch.
- Project-wide backlog items live in `_backlog/` (`ctx-backlog take` moves an item into a branch or topic), and `/z-ctx-archive` preserves history in `_archive/` while detaching linked worktrees safely. `/z-ctx-restore` brings an archived context back with a fresh or existing worktree.

## Install

Requirements: macOS, Linux, or Windows 11 (with Developer Mode enabled for symlinks), `git` 2.31+, and Python 3.8+ (no external packages, shell rc edits, `PATH` changes, or dotfiles required).

On macOS and Linux:

```bash
# 1. Clone z-agent anywhere
git clone https://github.com/z3moon/z-agent.git ~/dev/z-agent

# 2. Initialize the context repo and install rules, skills, and hooks
~/dev/z-agent/bin/ctx-setup --context ~/z-agent-data/context --install
```

On Windows, in PowerShell:

```powershell
git clone https://github.com/z3moon/z-agent.git "$HOME/dev/z-agent"
python "$HOME/dev/z-agent/bin/ctx-setup" --context "$HOME/z-agent-data/context" --install
```

Once installed, every command is also available under `~/.config/z-agent/bin/`, which works as written on macOS, Linux, and in PowerShell. For Git Bash and other Windows details, see [Windows Notes](SETUP.md#windows-notes).

`ctx-setup` creates `~/z-agent-data/context` (if missing), links `~/dev/z-agent/.context` and `~/.config/z-agent/.code`, symlinks rules and skills into each detected tool, and registers two hooks while preserving unrelated JSON entries byte-for-byte: `SessionStart` loads context on startup (`ctx-start`), and the per-turn hook runs read-only `ctx-remind` to remind the agent of the active goal, next TODO item, and `z-agent: on/off` footer.

`~/z-agent-data` stays local by default with no external sync or cloud storage. Add a private git remote only if you want to sync across machines.

1. Run the `ctx-setup` command a second time. The first run prints `FIX` as it creates links; the second confirms every check reports `OK` (add `--test` to run the test suite in temporary directories, or run `~/.config/z-agent/bin/ctx-install --check` anytime).
2. Open any git linked worktree, or run `/z-ctx-on <topic>` (`$z-ctx-on <topic>` in Codex) in any directory.

| Tool | Auto-detected via | Skill syntax | Hooks wired by `ctx-install` |
|---|---|---|---|
| **Antigravity** | `~/.gemini/config` or `~/.gemini/antigravity` | `/z-*` | `SessionStart` + `PreInvocation` |
| **Claude Code** | `~/.claude` | `/z-*` | `SessionStart` + `UserPromptSubmit` |
| **Codex** | `~/.codex` | `$z-*` | `SessionStart` + `UserPromptSubmit` (approve once via `/hooks`) |

See [SETUP.md](SETUP.md) for custom paths, `--tools` filtering, symlinked dotfiles directories, and diagnostic output.

## Optional: strategy layer

If you also want quarterly goals, deadlines, and non-goals visible across every session (even outside context-enabled directories), link a separate strategy git repository and enable the `strategy` rule module:

```bash
~/.config/z-agent/bin/ctx-setup --context ~/z-agent-data/context --strategy ~/z-agent-data/strategy --install --with strategy
```

Run `/z-str-init` (`$z-str-init` in Codex) in your next session to populate `STRATEGY.md` (capped at 60 lines) from plain text, Markdown, or CSV. Use `/z-str-next`, `/z-str-check`, `/z-str-review`, and `/z-str-update` afterward.

## Uninstall

On macOS and Linux:

```bash
# 1. Remove installed rules, skills, hooks, the Codex AGENTS.md block, and ~/.config/z-agent/.code
~/dev/z-agent/bin/ctx-install --uninstall

# 2. (Optional) Remove the cloned repository
rm -rf ~/dev/z-agent

# 3. (Optional) Delete saved context and strategy git repositories
rm -rf ~/z-agent-data
```

On Windows, in PowerShell:

```powershell
# 1. Remove installed rules, skills, hooks, the Codex AGENTS.md block, and ~/.config/z-agent/.code
python "$HOME/dev/z-agent/bin/ctx-install" --uninstall

# 2. (Optional) Remove the cloned repository
Remove-Item -Recurse -Force "$HOME/dev/z-agent"

# 3. (Optional) Delete saved context and strategy git repositories
Remove-Item -Recurse -Force "$HOME/z-agent-data"
```

- `ctx-install --uninstall` removes only symlinks and hook handlers added by `z-agent` (deleting a hook config file only if `ctx-install` created it). Unrelated rules, skills, and hooks stay intact.
- Your context and strategy repos (`.context` and `.strategy` targets) are never deleted by `--uninstall`. Local directory bindings live in `~/.local/state/z-agent/links.json` (run `/z-ctx-off` for dir-mode directories or remove that file after uninstalling).
- Pass `--tools claude,codex` (or `antigravity`) to uninstall only selected tools.

## Documentation

| Document | Contents |
|---|---|
| [SETUP.md](SETUP.md) | Full setup steps, prerequisites, per-tool install paths, and `ctx-setup` diagnostics |
| [AGENTS.md](AGENTS.md) | Complete operating protocol, file formats, conditional lessons, tiers, and concurrency model |
| [bin/README.md](bin/README.md) | All `ctx-*`, `str-status`, and `z-fanout` CLI commands, internal helpers, and the `ctx-resolve` extension contract |
| [rules/README.md](rules/README.md) | Core and optional rule modules (`agent_context`, `agent_strategy`, `publishing_approval`) |
| [skills/README.md](skills/README.md) | Context, strategy, and task workflow slash skills (`/z-*`) and invocation policies |
| [tests/README.md](tests/README.md) | Test runner, bash 3.2 compatibility matrix, and per-suite coverage |
