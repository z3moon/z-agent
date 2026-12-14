---
name: z-ctx-prune
description: >-
  Inspect and interactively prune stale local bindings in ~/.local/state/z-agent/links.json
  (missing, detached, or replaced worktrees and missing dir-mode directories), offering to
  archive any remaining active contexts or topics before removing stale bindings. Use when
  the user invokes /z-ctx-prune or $z-ctx-prune, or asks to prune or clean up stale bindings.
---

# z-ctx-prune

Inspects stale local bindings in `~/.local/state/z-agent/links.json` and lets the user decide, per item, whether to prune only the local binding, archive remaining active contexts or topics first, or skip.
`~/.config/z-agent/bin` holds the installed z-agent commands. Run the paths below verbatim, except in Git Bash on Windows, where each command needs the `.cmd` suffix.

## Steps

1. Inspect stale bindings without changing any files.

   ```bash
   ~/.config/z-agent/bin/ctx-init --prune --dry-run
   ```

   - If it prints `ctx-init: no stale bindings`, tell the user there are no stale bindings and stop.
   - If it fails (for example malformed or symlinked `links.json`), relay the error to the user and stop without editing `links.json` manually.

2. Review every stale binding reported and ask the user how to handle each one before making any change.
   Summarize for each item:
   - Binding mode (`worktree` or `dir`), path, target, and stale reason (`directory missing`, `not a git worktree`, `worktree replaced`, `context missing`, `workspace missing`).
   - For a stale `worktree` binding with an active context: its status, git branch state (`exists` or `missing`), updated date, and any `other hosts:` listed in `HANDOFF.md`.
   - For a stale `dir` binding with active topics: each topic name (`topic:` frontmatter only), status, updated date, and status summary.

   Flag these risks clearly whenever they apply:
   - **Multi-machine sync**: `links.json` is local to this machine, while archiving mutates the shared context repo (`workspaces/`). If another host is listed or another machine may still use the dir-mode topics, recommend pruning the local binding only.
   - **Moved or unmounted directories**: A missing directory may have been moved, renamed, or temporarily unmounted rather than deleted.
   - **Merged vs. abandoned**: `ctx-impact` excludes `abandoned` contexts. Ask whether completed work should be archived with `--merged` (requiring a valid `## ★ Impact:` entry or confirmed `--no-impact`) rather than `--abandoned`.
   - **Mixed workspaces**: A git repository workspace can hold both worktree contexts and dir-mode topics. Only touch `topic:` entries when cleaning a stale `dir` binding.

   Ask the user to pick one action per item (or for the whole list):
   - **Prune binding only**: remove the stale local entry from `links.json` and leave the context repo untouched.
   - **Archive (`--abandoned` or `--merged`) + prune binding**: archive the active context or chosen topics first, then prune the local binding.
   - **Skip**: keep the binding in `links.json` for now (for example a temporarily unmounted volume).

3. Run only the actions the user approved.
   - For each approved archive (worktree context or dir-mode topic), run:

     ```bash
     ~/.config/z-agent/bin/ctx-archive -w <workspace> <name> --abandoned|--merged
     ```

     For `--merged`, follow the impact rules in `~/.config/z-agent/.code/skills/z-ctx-archive/SKILL.md` (pass `--no-impact` only after user confirmation). If `ctx-archive` stops, relay the error and do not bypass it.
   - Prune the approved stale bindings:

     ```bash
     ~/.config/z-agent/bin/ctx-init --prune                    # when all stale items were approved
     ~/.config/z-agent/bin/ctx-init --prune <path1> [<path2>]  # when some items were skipped
     ```

4. Verify with `~/.config/z-agent/bin/ctx-init --prune --dry-run` and report what was archived, pruned, or skipped.
