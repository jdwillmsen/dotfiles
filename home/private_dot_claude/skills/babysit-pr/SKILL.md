---
name: babysit-pr
description: Watch an open pull request through CI and review until its merge gate is met. Use when asked to monitor, watch or babysit a PR. For shipping a local change from the start, use no-mistakes.
---

# Babysit PR

The merge gate, risk tiers and who may merge are in
`~/.config/agents/delivery.md` and the shared rules. Read `delivery.md` first;
this skill adds only how to watch.

## Waiting

One watcher per PR, never your own `sleep` or polling loop.

- **In T3 Code:** handle the current checks and comments, call
  `watch_pull_request`, and end your turn. Call `unwatch_pull_request` before
  handing off, blocking or asking a question.
- **Outside T3 Code:** run `gh pr checks <pr> --watch` as a background command,
  then read the review threads once it exits.

If a wake needs no action, end the turn silently. If GitHub's GraphQL limit is
used up, read through REST (`gh api repos/<owner>/<repo>/pulls/<n>` and
`.../commits/<sha>/check-runs`).

## Each wake

- Act only on checks and comments newer than the latest push.
- Verify every bot or reviewer finding against the code before changing
  anything, and tell a real break from a flake.
- Fix real findings with the smallest change and prove each one. Dismiss a
  false positive with a written reason on its thread, then resolve it — never
  a security finding or one from the tier's required review.
- If review fixes start growing the PR, stop and check with the user.
- `git fetch`, then rebase if the branch is `BEHIND` or `DIRTY`, or new base
  commits touch this PR's files, pushing this task's own branch with
  `--force-with-lease` pinned to the pre-rebase head SHA; ask first for a
  taken-over or someone else's branch. A watcher may not report `BEHIND`.
- If another change made this PR obsolete, stop watching and ask before closing
  it.

## Finish

Run `change-class --pr <n>` on the final head. Merge only where the tier and
`delivery.md` allow; otherwise stop watching and report the PR link, head SHA,
check and review state, and what it waits for.
