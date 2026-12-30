# `tests/`: Test Suite and Verification Runners

Every test runs in isolated temporary directories with a temporary `HOME`, so running the suite never touches live contexts or real tool configurations.

## Running Tests

Run commands from the repository root:

```bash
# Run the full POSIX suite (copies a snapshot of the working tree and runs files in parallel)
tests/run

# Run the cross-platform Python end-to-end suite (Windows 11, Linux, macOS)
python tests/run.py

# Run specific suites
tests/run test_install.sh test_docs.sh test_public_strings.sh

# Run under bash 3.2 (macOS system bash compatibility)
PATH=/tmp/b32bin:$PATH tests/run test_start.sh

# Run the full 4-way matrix (system bash vs bash 3.2 x session ID env set vs unset)
tests/matrix.sh

# Compare worktree command output against a baseline commit
tests/compare_bin.sh <baseline-rev>
```

### Runner Scripts and Environment Variables

| Script / Env | Purpose |
|---|---|
| `run` | Snapshot `bin/`, `prompts/`, `rules/`, `skills/`, `tests/`, `.githooks/`, and `_template_*`, run bash 3.2 syntax checks when `CTX_BASH32` is executable, and run `test_*.sh` in parallel |
| `run.py` | Cross-platform Python `unittest` suite exercising `_ctx_compat`, `ctx-setup`, `ctx-install` (including Windows `.cmd` shims in PowerShell), worktree/dir lifecycles, `.githooks/pre-commit`, hooks, strategy, and `z-fanout` natively on Windows 11, Linux, and macOS |
| `matrix.sh` | Invoke `tests/run --matrix` across system bash and bash 3.2 with session ID env vars set and unset |
| `check_critic_isolation.py` | Checks that the isolation options of the critic CLIs (`claude`, `codex`, `agy`) keep global instruction files out of model requests, using a fake `HOME` and a local fake API. Needs the real CLIs but no login. It tests the options only, since `z-gauntlet` does not use them yet, and `agy` still sends the names and descriptions of global skills. Not part of `run`; [`critic-isolation.yml`](../.github/workflows/critic-isolation.yml) runs it on Linux and Windows on related pushes and weekly |
| `compare_bin.sh` | Diff worktree outputs between a baseline revision and the working tree (or a second revision) with fixed timestamps |
| `CTX_BASH32` | Path to a bash 3.2 binary for syntax checks and matrix runs (default `/tmp/b32bin/bash`) |
| `CTX_TEST_JOBS` | Max test files running concurrently (default online CPU count; set `1` for serial execution) |

## Test Suites

### Context Lifecycle, Worktrees, and Resolution

| Suite | Coverage |
|---|---|
| `test_init_resolve.sh` | `ctx-init`, `ctx-status`, and `ctx-archive` across worktree locations and repo layouts |
| `test_start.sh` | Worktree `ctx-start` and `ctx-session` (idempotent IDs, 9,000-byte / 240-line budget, spill files) |
| `test_status.sh` | `ctx-status` promotion trigger counts and full-tier directory guide |
| `test_archive_save.sh` | `ctx-archive` impact gate, branch protection, backup refs, failure rollback, and `ctx-save --archived` |
| `test_restore.sh` | `ctx-restore` listing, data-only and topic restores, worktree attach (new, existing, leftover directory), branch choice, refusals, and rollback |
| `test_same_name.sh` | Same-name worktree collisions (`--existing continue|keep`), recovery after link loss or data-repo move, and archived-context prompts |
| `test_concurrency.sh` | Parallel bootstraps (`CTX_INIT_BARRIER`) and concurrent `HANDOFF.md` edits (`CTX_HANDOFF_BARRIER`) |
| `test_names.sh` | Path-based workspace naming, collision suffixes, NFC normalization, and symlinked workspace safety |
| `test_paths.sh` | `ctx-resolve` path resolution and extension contract, `ctx-setup` flags, and absolute paths |

### Dir Mode

| Suite | Coverage |
|---|---|
| `test_dir_mode.sh` | `ctx-init --on` and `--off`, topic creation/join, and nested-workspace guard checks |
| `test_dir_start.sh` | Dir-mode `ctx-start` and `ctx-session` (topic picker, auto-binding, `--rebind`, `--no-topic`, budget) |
| `test_dir_resolve.sh` | Dir-mode `--topic` and session-ID resolution across `ctx-status`, `ctx-save`, `ctx-workspace`, `ctx-lessons`, and `ctx-promote` |
| `test_dir_archive.sh` | Archiving dir-mode topics (directory move only, `-2` collisions, session binding checks) |
| `test_links.sh` | Unified bindings (`links.json`, read-only directories, `--prune`, `ctx-setup --migrate-links`, malformed registry safety) and the worktree `.z-context` shortcut |

### Decisions, Backlog, Lessons, and Strategy

| Suite | Coverage |
|---|---|
| `test_decide.sh` | `ctx-decide` validation, `ctx-status` decision summary, `ctx-save` warnings, and `ctx-promote` guide |
| `test_backlog.sh` | `ctx-save --backlog`, `ctx-backlog` (`list`, `take`, `drop`), and backlog reporting in `ctx-status` and `ctx-start` |
| `test_lessons.sh` | `_ctx_lessons.py` condition evaluation, output rendering, and expired-lesson detection |
| `test_workspace.sh` | `ctx-workspace`, `ctx-lessons`, `ctx-status` expired lessons, and `ctx-save --lesson` / `--workspace` |
| `test_strategy.sh` | `str-status`, `_ctx_strategy.py`, `ctx-setup --strategy`, `active_layers`, `ctx-impact --gaps`, and `z-str-*` skills |

### Installers, Hooks, Safety, and Documentation

| Suite | Coverage |
|---|---|
| `test_install.sh` | `ctx-install` tool detection, optional modules, byte-exact hook JSON edits, uninstall safety, `README.md` exclusion, and skill frontmatter policies |
| `test_fanout.sh` | `z-fix-fanout` (`bin/z-fanout`) issue/task parsing, branch validation, `fanout.d/*.py` drop-in hooks, prompt rendering with `prompts/task-core.md`, and mock backend launch |
| `test_sync.sh` | `z-sync` (`bin/_ctx_sync.py`, `bin/_ctx_sync_timer.py`) CLI, `notify`/`fetch`/`ff`/`rebase`/`push`, temporary-worktree conflict handling, AI resolver & `sync.d/*.py`, lock/tip-recheck concurrency, scheduling/backoff, `HANDOFF.md` merge driver, OS timers, and hook alert dedup |
| `test_gauntlet.sh` | `z-gauntlet` (`bin/z-gauntlet`) CLI adapters, blinding, panel voting, state directory isolation under `Z_GAUNTLET_STATE_DIR`, latest-5 retention sweep and `prune`, `init`/`schema`/`run` validation, and interruption handling |
| `test_hook.sh` | `ctx-hook` (`SessionStart` and `turn` modes), `ctx-remind`, timeout handling, subagent skip, and bounded logging |
| `test_lang.sh` | Global config defaults, `publish_confirm`, and global and workspace `reply_language` / `context_language` (`_ctx_lang.py`, `ctx-config`, `ctx-setup`, `ctx-remind`, `ctx-hook`, `ctx-status`, and uninstall preservation) |
| `test_publish.sh` | Publish guard (`_ctx_publish.py`, `ctx-hook <tool> publish`, `publish.d` drop-ins, `PreToolUse` install, removal, and uninstall) |
| `test_precommit.sh` | `.githooks/pre-commit` 5MB commit guard on unusual filenames and `ctx-save` |
| `test_i18n_parsers.sh` | English canonical and legacy Korean alias parser compatibility, plus English templates and hook messages |
| `test_public_strings.sh` | Scan tracked files for private or internal-only strings before public release |
| `test_docs.sh` | Verify relative Markdown links and heading anchors, subdirectory `README.md` file coverage, template directory cleanliness, English-only public docs, Mermaid fences, and multiple-choice prompt minimums |

See [README.md](../README.md) for the project overview and [AGENTS.md](../AGENTS.md#scripts) for the full script specification.
