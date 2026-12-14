---
name: z-ctx-archive
description: >-
  Archive this session's agent-context context (the worktree context, or the bound topic in dir
  mode) into _archive/ and detach the worktree from git. Use only when the user invokes
  /z-ctx-archive or $z-ctx-archive, or explicitly asks to archive.
---

# z-ctx-archive

Archiving moves the context into `_archive/` and, for a linked worktree, detaches the checkout from git and cleans up the local branch.
Detaching is `ctx-archive`'s default behavior and needs no extra flag. Because archiving is hard to undo, run it only when the user asks.
`~/.config/z-agent/bin` holds the installed z-agent commands. Run the paths below verbatim, except in Git Bash on Windows, where each command needs the `.cmd` suffix.

## Target

- In a worktree session, the target is that worktree's context. Its name is `branch_dir` from `ctx-status` output, which can differ from the worktree directory name (for example `-2`).
- In a dir-mode session, the target is the session's bound topic. If unsure, run `ctx-status` without `--topic` to find it; if it still cannot be determined, ask the user.
- Archive a different context only when the user selects it, such as picking "Archive the existing context and start fresh" from a `ctx-start` same-name prompt or confirming a cleanup or stale candidate from `ctx-status`.
  Judge merged status against that context's branch rather than the current HEAD, and ask the user if unsure. For a same-name prompt, run the exact command printed by `ctx-start`.
- Use any arguments given after the command (`merged`/`abandoned`, name). In Claude Code, they arrive on the `ARGUMENTS:` line at the end of this document.

## Merged vs. Abandoned

- Verify `merged` by content. Squash merges change commit hashes so `git branch --merged` misses them.
  Check that `git diff <upstream-main> HEAD -- <changed files>` is empty. **The script does not check this for you.**
  Verify it yourself before passing `--merged`, even when the user said it is merged.
- `abandoned` is the user's call. If changes are not on the main branch, tell the user and ask.
- Dir-mode topics have no branch to compare against. If the user did not specify, ask whether to archive as `merged` or `abandoned`.

## Steps

1. Save any context edits made in this session. In dir mode, pass `--topic <topic>`.

   ```bash
   ~/.config/z-agent/bin/ctx-save "<summary>"
   ```

2. When archiving as `--merged`, the context's `history/` must contain a valid `## ★ Impact:` entry (colon required, with valid `KR`, `Change`, and `Evidence` fields); otherwise `ctx-archive` stops before moving anything.
   If the contribution happened in this session, add it following the history format in `AGENTS.md` and run `ctx-save`. Never write an impact entry without evidence.
   If it is missing on another context, inform the user and let them decide. If there is no contribution to record, confirm with the user and pass `--no-impact`.
3. Run `ctx-archive`. Pass `--keep-worktree` (worktree only) if there is a reason to keep the checkout attached.

   ```bash
   ~/.config/z-agent/bin/ctx-archive <branch_dir> --merged|--abandoned     # worktree
   ~/.config/z-agent/bin/ctx-archive --topic <topic> --merged|--abandoned  # dir-mode topic
   ```

4. The script handles branch and tracking-ref cleanup, uncommitted-change guards, and protection of the main checkout and main branches. If it stops, it has changed nothing (a failed commit is undone too). Relay the reason to the user, rerun once it is fixed, and never bypass it.
5. Report the output to the user. If a line reports that a branch or tracking ref was kept, let the user decide whether to delete it, unless it is a main branch, which always stays.
   If it reports a backup ref (`refs/z-agent/archived/...`), pass on the ref and the restore command it printed.

## After Archiving

- **Never delete the worktree directory.** A session running inside it would break immediately. Archiving is done once it disappears from `git worktree list` and the branch is cleaned up.
  Reclaiming disk space is the user's decision outside the session; do not suggest it proactively.
- If you later need to edit the archived context, commit it with `~/.config/z-agent/bin/ctx-save --archived <workspace>/<name>`, where `<name>` is from `_archive/<name>` in `ctx-archive` output.
- With `--keep-worktree`, the next session in that checkout asks before starting a fresh context (`ctx-start: confirm starting fresh`).
- To continue the work later, restore the context with `/z-ctx-restore` rather than starting fresh.
- Once this session's context is archived, the session has no active context (end the rest of this turn's replies with `z-agent: off` if a `[z-agent turn]` reminder is active). Only `ctx-save --archived` applies until, in dir mode, the user binds a new topic with `/z-ctx-on <topic>` (other `ctx-*` commands would auto-pick a sole remaining topic if one exists).
