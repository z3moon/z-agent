---
name: z-ctx-off
description: >-
  Disable agent-context in this directory that was enabled with /z-ctx-on outside a worktree.
  Removes only the local dir-mode binding and keeps topics and history intact. Use when the user
  invokes /z-ctx-off or $z-ctx-off, or asks to turn off agent-context in this directory.
---

# z-ctx-off

This removes only the local dir-mode binding in `~/.local/state/z-agent/links.json` for this directory. Topic directories and history remain in the data repo and can be resumed later with `/z-ctx-on <topic>`.
`~/.config/z-agent/bin` holds the installed z-agent commands. Run the paths below verbatim, except in Git Bash on Windows, where each command needs the `.cmd` suffix.

## Steps

1. If this session modified any context files under its bound topic, save them first; you cannot save after disabling.

   ```bash
   ~/.config/z-agent/bin/ctx-save --topic <topic> "<summary>"
   ```

2. Disable dir mode.

   ```bash
   ~/.config/z-agent/bin/ctx-init --off
   ```

   - If the output says `already disabled`, report that to the user.
   - If it stops because this is a linked worktree, tell the user worktrees are always enabled and cannot be disabled.
   - For any other error, report the output as printed. Never edit `~/.local/state/z-agent/links.json` manually.
3. After disabling, do not invoke `ctx-*` commands or edit context files for the rest of this session.
4. Tell the user which directory was disabled and where the topics remain (`topics remain in ...` from the output).
