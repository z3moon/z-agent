"""Full-tier directory guide shared by ctx-status and ctx-promote.

Usage  _ctx_tiers.py guide   Print the guide.
"""
import sys

# Short form of the Tiers table in AGENTS.md, so keep both in sync.
FULL_GUIDE = """\
--- Full-tier directories (curated docs; scripts, raw data, and drafts go in workfiles/) ---
01_research/  Collected facts: code notes, measurements, audits, external links. While investigating
02_analysis/  Causes, trade-offs, option comparisons, review findings. Before deciding
03_design/    Chosen design, design doc drafts and revisions. Once the direction is settled
04_plan/      Roadmaps, phasing, test and rollout plans (tasks stay in TODO.md). When work spans sessions
05_decision/  Optional long body of one recorded decision as D<n>-<slug>.md, linked from history. When it needs tables or long quotes
  → External doc snapshots go where their content fits. Details: Tiers in ~/.config/z-agent/.code/AGENTS.md"""

if __name__ == "__main__":
    if sys.argv[1:] != ["guide"]:
        sys.exit("usage: _ctx_tiers.py guide")
    print(FULL_GUIDE)
