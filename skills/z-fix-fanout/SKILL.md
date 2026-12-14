---
name: z-fix-fanout
description: >-
  Fan out issue links (GitHub issue URLs or trackers handled by local fanout
  extensions) or tasks described in plain text into one child worktree
  workspace and one yolo-mode coding agent session per issue or task under the
  current herdr or Orca workspace. Each child analyzes, briefs the user, plans,
  fixes, verifies, gets a cold review, commits, and reports in its own session.
  Use when the user invokes /z-fix-fanout, or hands over multiple issue links
  or tasks and asks to fix each in its own session, pane, worktree, or
  workspace.
---

# z-fix-fanout

This session is the **parent session**. The parent's job stops once it chooses a branch name for each issue and launches the child sessions. Analysis, briefing, implementation, verification, cold review, commit, and reporting belong to each child session. The parent does not monitor children.

Three input modes are supported:

- **Link mode**: a list of issue links. One link maps to one child.
- **Text mode**: tasks given in plain text without links. Split into independent tasks from context; one task maps to one child (a single task launches one child). Below, "issue" refers to a task in text mode.
- **Mixed**: both links and text. Classify the text by context:
  - Text that explains, scopes, or directs a specific link becomes extra instructions for that link's child.
  - Text that applies to all links attaches to every link child.
  - Unrelated standalone work launches as a separate text-mode child.

## Procedure

1. **Read issues**
   - Link mode: read the title and body of each link.
     - GitHub (`github.com/<owner>/<repo>/issues/N`): `gh issue view <url>`.
     - Custom trackers enabled through `~/.config/z-agent/fanout.d/*.py`: follow the companion rule or tool for that tracker.
   - Text mode: split the text into tasks and give each a one-line title. Do not investigate the codebase (that is the child's job). Copy the relevant user text verbatim for each task, including any shared context (target module, reproduction steps, constraints) in every task that needs it.
   - Mixed: read links in link mode, and split text into per-link extra instructions and standalone tasks using the rules above. Copy extra instructions verbatim.
2. **Choose branch names**: summarize the cause (not the symptom) in 2 to 4 kebab-case words. For text tasks whose cause is not yet known, summarize the target.
   - GitHub: `zw/<slug>-i<N>` (e.g., `zw/cache-key-collision-i42`)
   - Text: `zw/<slug>` (e.g., `zw/cache-eviction-test`)
   - Custom trackers: use the branch suffix expected by the tracker's extension in `~/.config/z-agent/fanout.d/`.
3. **Launch children**: run once per issue from the current workspace checkout (repository root):
   ```bash
   ~/.config/z-agent/bin/z-fanout --issue <url> --branch <branch> --title "<issue title>"
   ~/.config/z-agent/bin/z-fanout --issue <url> --task "<extra instructions>" --branch <branch> --title "<issue title>"
   ~/.config/z-agent/bin/z-fanout --task "<task text>" --branch <branch> --title "<task title>"
   ```
   The script handles the steps below. Do not reimplement them by hand:
   - Detects herdr or Orca (`HERDR_ENV` / `ORCA_*`) and uses the matching backend.
   - Loads any `~/.config/z-agent/fanout.d/*.py` extensions (override via `Z_FANOUT_EXT_DIR`), letting local or companion hooks register custom issue resolvers (`ISSUE_RESOLVERS`) and custom agent selectors (`AGENT_SELECTORS`).
   - Creates a child worktree workspace off the local default branch (`main`) with no upstream. Because herdr cannot nest under a linked worktree, it nests under the repository's primary checkout workspace, opening it if closed.
   - Picks an agent: the first matching selector in `AGENT_SELECTORS`, otherwise the same CLI as this parent session (`claude`, `codex`, or `agy`, detected from its session ID env var) with its yolo flag. It stops if that CLI is not on `PATH` or several session IDs are set. Run outside an agent, it uses the first available of `claude` -> `codex` -> `agy`. Model and effort follow each tool's own settings.
   - Renders [child_prompt.md](child_prompt.md), appends the shared `~/.config/z-agent/.code/prompts/task-core.md`, writes the result into the worktree's git dir, and passes that path to the child. Text mode appends the task text under `## Original Task` and omits any bug trailer; passing `--task` with `--issue` appends `## Additional User Instructions` and keeps the issue trailer.

   If the script fails for an issue, skip that issue and report the error verbatim without workarounds.
4. **Report**: show a table of issue (or task title), branch, and worktree path, then stop.

## Rules

- If run outside herdr or Orca, the script stops. Report that directly to the user.
- The parent never pushes, opens PRs, or comments on issues. Child instructions enforce the same rule.
- Do not rewrite child instructions ad hoc in chat; edit the source files instead. The procedure shared with `z-task-relay` lives in `~/.config/z-agent/.code/prompts/task-core.md`, and fix-fanout specifics (briefing, questions, worktree, trailer) live in `child_prompt.md`.
