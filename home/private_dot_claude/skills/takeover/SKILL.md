---
name: takeover
description: Finish work someone else started, keeping their credit. Use when asked to take over a PR, branch or agent thread.
---

# Takeover

Own the original goal through to the end. Do not defend an implementation just
because someone already built it.

1. **Read** the source PR, branch or thread, including review findings and the
   user's later corrections. Resolve the handoff to real code and the current
   head, and account for uncommitted work. The handoff is context, not proof.
2. **Branch** without overwriting anything: for a replacement PR, import the
   original commits onto a new branch and add your fixes as separate commits.
   Continue in place or stacked only if asked to.
3. **Credit:** keep Git authorship and co-author trailers, name the original
   contributors and link their PR in yours. Use verified identities, never
   guessed emails. Model attribution does not replace contributor credit.
4. **Update** against the current base with the `modernize` skill, asking
   before force-pushing any branch this thread did not create. Finish the same
   goal without adding unrelated features or dropping intended behavior.
   Recheck the source PR before you finish; it may have moved.
5. **Verify** the original failure and realistic workflows yourself. Green
   mocked tests do not prove it works. Say what remains unverified.
6. **Ship** as `~/.config/agents/delivery.md` says, watching with `babysit-pr`.
   Ask before commenting on or closing the original PR.

Report what you inherited, what you changed, how you verified it, how credit
was kept, and any decision left.
