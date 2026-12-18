---
name: modernize
description: Decide whether a stale pull request still belongs, then modernize, rework or close it. Use when asked to rebase an old PR, bring it up to date, or "modernize".
---

# Modernize

Modernize the idea, not just the branch: a clean rebase does not prove the PR
still belongs.

Work in a worktree of its own. Your own branch (one this thread
created) may be rebased and pushed with `--force-with-lease` pinned to the
pre-rebase head SHA, as the shared rules allow. Ask before force-pushing any
other, including a PR from an earlier thread. Never merge, close or retarget from this skill.

## Check intent and drift

Fetch the base and PR head, record the pre-rebase head SHA, and read the PR's
goal, reviews and full diff. Read the base branch's commits and PRs since the
branch diverged:

- Is the problem already solved or replaced?
- Did APIs, types, schemas or ownership boundaries change?
- Was the touched code deleted, moved or deliberately simplified?
- Would landing this restore old behavior, or leave two ways to do one thing?

## Decide before pushing

- **MODERNIZE:** goal and shape still fit. Rebase, resolve conflicts to keep
  both the intent and the newer invariants, inspect `git range-diff` and the
  final diff, run focused checks, push with `--force-with-lease` pinned to the
  recorded pre-rebase head SHA.
- **REWORK:** the goal holds but a mechanical rebase keeps the wrong design.
  Describe the smallest rewrite and stop unless rework was asked for.
- **CLOSE:** superseded, obsolete or not worth its cost. Cite the evidence and
  stop; closing needs the user's OK.

## Report

Lead with `MODERNIZE`, `REWORK` or `CLOSE` and the reason, and say which on the
PR (ask first if it is someone else's). Include the PR link, the base-branch
changes that matter, what was pushed, check results and what is unverified.
