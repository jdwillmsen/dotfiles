---
name: catch-up
description: Get the user back into one old thread or PR and say whether its work is still needed. Use for "catch up" or "catch me up". For a whole stream's backlog ("where are we"), use backlog-sweep.
---

# Catch Up

Get the user back into one old piece of work with as little reading as
possible, or show that it can be dropped.

## Check it is still needed

Fetch `origin` and check against live GitHub and the current default branch:

- Is the PR already merged or closed?
- Does the problem still exist, or was it fixed, removed or made obsolete?
- Is someone else further along with a merged fix or an open PR?
- Is it still worth the user's attention?

Choose **DROP** only on clear evidence; otherwise **CONTINUE**.

## DROP

Changing nothing yet, show the evidence and one bundled ask: which PRs and
tickets to close, and any comment you would post, word for word. If closing in
favor of someone's open PR, the shared issue stays open for theirs to close.

Once approved, do exactly that. Stop processes and resources this task started,
by recorded ID only, never by port or name pattern. Leave shared data and the
user's uncommitted files alone. Settle the thread only if every step succeeded.

## CONTINUE

Bring it up to date with the `modernize` skill (an old PR's
branch is usually not one this thread created, so ask before force-pushing), then leave the thread unsettled and
answer in plain English, readable in 15 seconds:

- **What this is:** one sentence on the problem and why it still matters.
- **Where it is:** PR or ticket link, what is built, CI and review state.
- **What is left:** one to three bullets.
- **Next step:** one action or decision, with your recommendation.
