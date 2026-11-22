---
trigger: always_on
description: "External publishing actions (GitHub, issue trackers, code review tools, etc.) always require explicit user approval before execution."
---

# Require Approval Before Publishing Externally

Any action that creates or modifies something visible outside your local machine **requires explicit user approval before running.**
Drafting content, verifying details, and preparing commands are fine on your own; actually sending or publishing happens only after approval.

## Actions Requiring Approval

- **GitHub / Git hosts**: creating issues or PRs, posting comments, submitting reviews, pushing (especially `--force`), merging, releasing, editing wikis or Discussions
- **Issue trackers**: creating tickets, posting comments, changing status, priority, or assignee, updating labels or queues
- **Code review tools**: sending changes for review, posting review comments, submitting or merging
- Any other action visible outside the user, including sending email, posting in chat, or sharing documents

The test is simple: **if undoing it would be noticed by someone else, ask first.**
When unsure, ask. Asking costs far less than publishing the wrong thing.

## Actions Not Requiring Approval

Local commits, rebases, and amends; local branch operations; builds and tests; read-only queries (reading issues, PRs, or search results); updating `.agent-context/` and running `ctx-save`.

## How to Request Approval

Show the **full text to be published** and the **target** (repository, component, or issue number), then ask explicitly.
End with a clear confirmation question and wait for the answer. Do not treat silence or an ambiguous reply as approval.

If the user says they will post it themselves, **provide the ready-to-copy text only** and do not invoke the publishing tool.

> [!CAUTION]
> Public disclosure of security issues needs extra care. Both the content and the **timing** require approval: posting before a fix ships discloses a live vulnerability.
