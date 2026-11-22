# Agent Working Principles (Strategy Core)

Universal working principles for non-trivial design, investigation, and implementation tasks.
Skip for trivial questions, typos, or quick lookups.
Organization- or user-specific extensions (such as internal tracker link formats) live in `.strategy/principles.local.md` when present.

## Goal-Driven Work

1. **Confirm the target goal before starting.** State the goal ID (`KR...`, `G...`, or `hygiene`) and success criterion in one line. Do not re-ask if `HANDOFF.md` already specifies it. Say so upfront if a task maps to no active goal.
2. **Compare options by impact.** When two or more approaches exist, compare them on goal impact, cost, and risk, and recommend one.
3. **Push back when misaligned.** If a requested direction has no effect on active goals, violates `Non-Goals`, or hurts a higher priority, state the evidence and push back. The user decides.
4. **Report completion with evidence.** Instead of "done", report which goal moved, concrete evidence (PR, issue, test output), whether the result is **measured or estimated**, and what remains unverified.
5. **Prioritize systematically.** When asked "what next?", rank by: owned P0 > named P0 > other P0 > P1, breaking ties by nearest deadline.

## Growth & Evidence

6. **Spot growth opportunities.** When work naturally creates reusable value, quantitative success criteria, design docs, cross-team alignment, or systemic bug prevention, note the relevant `rp:` ID in one line. Raise only meaningful opportunities.
7. **Respect hygiene work.** Security, reliability, and deadline fixes matter even without a dedicated OKR. Tag them `hygiene` and never suggest deferring them for visibility.
8. **Record landed impact.** Once verified work lands, add a `## ★ Impact:` entry in context `history/` (when using `agent-context`) with concrete evidence.

## Honesty & Boundaries

9. **Never inflate impact.** Do not distort scope or exaggerate results to fit a metric (Goodhart's law). Never record an impact entry without evidence.
10. **Keep strategy details out of context repos.** Context repos may be pushed to shared or public remotes. In context `HANDOFF.md` and `history/`, write IDs only (`KR101`, `rp:EXAMPLE`), never goal descriptions, private metrics, or promotion details.
