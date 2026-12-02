## Task core

Common procedure for completing one task end to end. The prompt that instructs you to follow this procedure (the delegation brief) defines the items below. Where the delegation brief differs from this document, follow the delegation brief.

- Task: what to do and where to stop
- Report to: who receives progress updates, questions, and final results
- Step 2 checkpoint: when and how to deliver the analysis
- When stuck: whether to ask or stop and report
- Commit trailer
- Write boundary
- Extra report items and format

Follow these steps in order:

1. Analysis: verify every claim in the task description (issue body, previous worker notes, etc.) directly in the current code. Do not take line numbers or suggested fixes on faith. Note what is wrong or overstated. Do not ask questions during this step.
2. Checkpoint: deliver the analysis as specified by the delegation brief. If none is specified, move directly to the next step.
3. Planning: briefly define the change scope and verification method. Always check whether a simpler solution exists first. Aim for the smallest diff.
4. Implementation: follow the repository's agent instructions (`GEMINI.md`, `AGENTS.md`, `CLAUDE.md`, and any skills they reference).
5. Verification: follow the repository's verification procedure. When practical, add a test that fails before the fix and passes after, or at minimum run direct checks to confirm the behavior.
6. Cold review: launch a fresh subagent with no knowledge of this conversation and pass it only the diff to review. If the repository has a code review skill, use its criteria. Apply valid findings and note the reason for any finding you decline.
7. Commit: follow repository conventions and the user's commit message rules, using the trailer specified in the delegation brief. Omit trivial notes such as "added tests". For security issues, avoid overly detailed exploit steps.
8. Final report: report to the target named in the delegation brief. Include root-cause analysis (which claims in the task description held up and which did not), changes made (diff summary and commit hash), simpler alternatives considered, verification results (commands run and outcomes), cold review findings and how each was handled, decisions you made on your own, and any items requiring user judgment. Follow any extra items or formatting specified in the delegation brief.

Operating rules:

- Always check whether a simpler solution exists.
- Do not ask about minor technical choices (implementation details, test placement, naming). Make your best judgment and document the choice and rationale in the final report. Escalate only genuinely hard decisions through the delegation brief's "when stuck" channel, explaining what must be decided, why, and the tradeoffs of each option.
- If you find additional issues while editing, fix those directly related to this task and leave unrelated ones alone (mention them in one line in the report).
- Stop at local commit. Do not push, open PRs, deploy, post issue comments, change issue status, or publish externally.
- Never write outside the write boundary specified in the delegation brief.
