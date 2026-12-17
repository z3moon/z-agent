---
name: z-ctx-on
description: >-
  Enable agent-context (dir mode) in this directory outside a git linked worktree, create or join a
  topic, and bind this session to it. Use only when the user invokes /z-ctx-on [topic] or
  $z-ctx-on [topic].
disable-model-invocation: true
---

# z-ctx-on

The user chose to enable agent-context in this directory. Enabling happens once per directory, and the same command creates a new topic or joins an existing one.
`~/.config/z-agent/bin` holds the installed z-agent commands. Run the paths below verbatim, except in Git Bash on Windows, where each command needs the `.cmd` suffix (and on Windows in step 2, invoke Python directly when passing `--topic` so `cmd.exe` does not interpret batch metacharacters).

## Topic Name

- The name given after the command is the topic. In Claude Code, it arrives on the `ARGUMENTS:` line at the end of this document.
- If no name is given, omit `--topic`; the script defaults to `main`.
- Pass the name as given without rewriting it, wrapped in single quotes (`'<topic>'`, escaping any embedded `'` for your shell) when calling `ctx-init`. Allowed topic directory characters are ASCII letters, digits, and `._-`, starting with a letter or digit; `ctx-init` normalizes disallowed printable ASCII characters (such as `/` and spaces) to `-` and rejects non-ASCII or control characters, trailing dots, Windows reserved device names, and names that still do not start with an ASCII letter or digit.
- If it is unclear what the topic name is, ask the user.

## Steps

1. If this session is already bound to a different topic `<old>` than the requested `<topic>` (`main` if omitted; names that normalize to `<old>`, such as `t/nodelete` for `t-nodelete`, are the same topic), confirm before creating or switching topics. Ask the user Yes or No using a multiple-choice question tool (Antigravity `ask_question`, Claude Code `AskUserQuestion`, Codex `request_user_input`, each requiring at least two options), stating `<old>` and `<topic>`.
   - If No, stop without running `ctx-init` or `ctx-start`.
   - If Yes, save any uncommitted changes in `<old>` first (`~/.config/z-agent/bin/ctx-save --topic <old> "<summary>"`), then continue from step 2 and pass `--rebind` in step 4.
2. Enable dir mode. Omit `--topic` if no name was given.

   ```bash
   ~/.config/z-agent/bin/ctx-init --on --topic '<topic>'
   ```

   On Windows (PowerShell or Git Bash), whenever `--topic` is passed, bypass the `.cmd` shim and run Python directly so `cmd.exe` never parses raw punctuation in `<topic>`:

   ```bash
   python "$HOME/.config/z-agent/.code/bin/ctx-init" --on --topic '<topic>'
   ```

3. Handle the `ctx-init` output before moving on.
   - If `ctx-init` prints `ctx-init: confirm nested workspace` (exit 0, nothing written), one or more ancestor directories already have dir mode enabled. Show the current directory and **all** listed ancestor directories with one topic per line as printed, then ask the user to choose among the three options in the exact order shown using a multiple-choice question tool (Antigravity `ask_question`, Claude Code `AskUserQuestion`, Codex `request_user_input`), with option 1 marked `(Recommended)`:
     1. `(Recommended)` Create a new workspace and topic in the current directory: re-run the `--nested` command shown in option 1 (then continue to step 4).
     2. Use an ancestor directory's workspace: write nothing, tell the user to restart the agent in that ancestor directory (naming the path), and stop.
     3. Cancel: write nothing and stop.
   - If `ctx-init` stopped because this is a linked worktree, let the user know worktrees are always enabled and stop.
   - If the topic name was rejected (invalid characters, empty after normalization, invalid start, trailing dot, Windows reserved name, or name collision), state the reason printed by `ctx-init`, ask for another name, and restart from step 2.
   - If `ctx-init` normalized the topic name (shown as `normalized from ...` in its output), use the normalized topic name from the `ctx-init` output path in steps 4–6.
   - If it could not detect the main branch, ask the user for the main branch name and run the `--main-branch` command shown in the output.
   - For any other error, report the output and stop.
4. Bind this session to the topic (`main` if omitted, or the normalized topic name printed by `ctx-init`). Omit `--session` if the conversation ID is unknown.

   ```bash
   ~/.config/z-agent/bin/ctx-start --session <conversation ID> --topic <topic>
   ```

   If `ctx-start` prints `ctx-start: confirm switching topic`, follow the Choice Prompts section of the agent-context protocol that `ctx-start` lists under `Files to read` (ask Yes or No, commit uncommitted changes in the old topic when dirty, and re-run with `--rebind`; if No, stay on the old topic and note that any newly created topic directory remains unused). Report any error as printed.
   Binding also clears an earlier choice to proceed without a topic in this session.
5. Read the `ctx-start` output following the Session Start procedure in the `agent_context` rule (`HANDOFF.md` first). Pass `--topic <topic>` to every subsequent `ctx-*` command.
6. Tell the user the enabled directory, the topic name (including the original name if `ctx-init` normalized it), and whether it was a `new topic` or `joined existing topic` (shown in parentheses in `ctx-init` output). Note that `/z-ctx-off` disables it.
