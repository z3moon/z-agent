---
name: z-ctx-restore
description: >-
  Restore an archived agent-context context (worktree context or dir-mode topic) from _archive/
  so work continues on top of its history, optionally attaching a linked worktree. Use when the
  user invokes /z-ctx-restore or $z-ctx-restore, asks to restore, revive, or reopen an archived
  context, or picks the Restore option from a ctx-start confirm starting fresh prompt.
---

# z-ctx-restore

Restoring moves `_archive/<name>` back to its original name, sets `status: active`, records the reason in today's history file, and commits it. For a worktree context it can also attach a checkout.
Run it only when the user asks. `~/.config/z-agent/bin` holds the installed z-agent commands. Run the paths below verbatim, except in Git Bash on Windows, where each command needs the `.cmd` suffix.

## Steps

1. List the archives. Outside the workspace's checkouts or dir-mode directory, pass `-w <workspace>`.

   ```bash
   ~/.config/z-agent/bin/ctx-restore [-w <workspace>] --list
   ```

   Show the user the candidates (name, status, updated date, branch and where it would come from, Current Status sentence) and let them pick one, unless they already named it or picked Restore from a `ctx-start` prompt.
   An archive marked `name taken by an active context` cannot be restored until that context is archived. Tell the user and stop.
2. Ask the user why it comes back, and pass their words as `--reason`. Do not make up a reason.
3. For a worktree context, settle the checkout with the user before running anything.
   - The directory name must equal the restored name (shown after `->` in the list, or the archive name). Suggest `<worktrees parent>/<name>`, using the parent directory of the workspace's other worktrees.
   - A missing or empty path gets a new worktree. A leftover local branch is reused, and otherwise the branch starts from local main.
   - An existing linked worktree on the context's branch (kept with `--keep-worktree`, or created by the user) is attached as is.
   - A leftover directory that archiving detached is reattached in place without touching its files, starting from the backup ref when one exists and from local main otherwise.
   - Skip `--worktree` only when the user does not want a checkout now. A worktree with the same directory name later gets the `continue here` prompt from `ctx-start`.
   - Dir-mode topics take no `--worktree`.
4. Run the restore.

   ```bash
   ~/.config/z-agent/bin/ctx-restore [-w <workspace>] <archive-name> --reason "<user's reason>" [--worktree <path>]
   ```

   If it stops, it has changed nothing, and a failed commit is undone too. Relay the reason, rerun once it is fixed, and never bypass it (for example by moving directories or editing `links.json` by hand).
5. Report the output.
   - If it reports commits in a backup ref that the new branch lacks, pass on the `cherry-pick` command and let the user decide whether to run it.
   - It deletes the archive's backup ref when the checkout already holds its commit, and otherwise moves it to `refs/z-agent/restored/...`. Pass on what it did, any reattached files that differ from the branch, and any remote branch note. Never delete a ref or files on your own.
   - Inside herdr it opens the checkout as a child of the repo's workspace. If it reports that herdr could not open it, pass on the printed command. Orca is not handled, so in Orca tell the user the checkout is not in its sidebar yet.
6. Attach the context, following the `Next:` line.
   - When this session runs in the attached checkout (for example after picking Restore from a `ctx-start` prompt), rerun `~/.config/z-agent/bin/ctx-start --session <conversation ID>` and finish Session Start from its output.
   - Otherwise tell the user to start a session in that checkout, or in the dir-mode directory with `--topic <name>` for a topic.
