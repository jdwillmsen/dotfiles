# Delivery cadence — JDWLABS

A two-week cycle for a side project the owner can give about ten minutes per
fortnight. Agents plan, work and report; the owner replies once per cycle.
Other streams can copy this by changing the project key and the cycle label.

## The cycle

- Cycles are fortnights on the `agent-audit` grid (Mondays, counted every two
  weeks from 1970-01-05; 2026-12-07 is a cycle start). A Monday is a
  **boundary** when `(days since 1970-01-05) % 14 == 0`, otherwise it is a
  **mid-cycle** Monday. Cycle 1 runs 2026-12-07 to 2026-12-20.
- Work in a cycle carries the label `cycle-YYYY-MM<a|b>` (first or second
  cycle starting in that month). One Task per cycle, `Cycle <label>`, sits
  under the org epic and holds the goal, scope, owner decisions and the review
  comment. Saved filter: `project = JDWLABS AND labels = <label>`.
- Jira has no sprints or versions on this project, so the label is the whole
  mechanism; nothing needs a board setting.
- After Cycle 1, work effectively starts on the Wednesday of a boundary week:
  Monday drafts, Wednesday labels. Cycle 1 was drafted and labelled in advance,
  so the 2026-12-07 run starts it with a nudge instead of drafting.

## What goes in

About six tickets, picked in this order:

1. In Review or In Progress, so unfinished work finishes first.
2. High-priority Ready tickets.
3. Other Ready tickets.

Two slots stay empty for alerts and agent-filed bugs. R3 work is listed
separately as "needs your approval"; it does not count against the six and is
never started before the owner's interview and approval.

Out of scope for cycles: the strategy epic and the new-application ideas
(`product-discovery` tickets). They need the owner's thinking, so they wait in
a someday list until the owner pulls one in.

## The runs

Two scheduled T3 tasks do the work.

| When | Task |
|---|---|
| Monday 09:30 | Boundary Monday: close the cycle, draft the next. Mid-cycle Monday: the nudge. |
| Wednesday 09:30 | Boundary week only: start the drafted cycle if the owner has not answered. |

**Boundary Monday** — one message to the owner, nothing else:

- *Shipped*: tickets whose change is live, with the PR and rollout evidence.
- *Slipped*: what did not finish, and why in one line.
- *Owner decisions*: one numbered list, each with a recommendation, the full
  URL to open, and what can wait.
- *Next cycle*: the draft scope with tier per ticket.

The run files the review as a comment on the closing Cycle ticket and creates
the next Cycle ticket and labels. Use the `backlog-sweep` skill's close-out
rules for Done: only a ticket whose PR this session merged, rolled out and
checked live goes to Done; everything else that looks finished is an owner
decision.

**Wednesday** — if the owner has not replied, the draft stands. Label the
drafted tickets, drop any R3 item from the start list, and post that the cycle
started as drafted.

**Mid-cycle nudge**, capped at three tickets started and no more than one run
per Monday:

- Classify cycle tickets with `change-class`, then start up to three unstarted
  R0–R2 tickets through `task-dispatch`.
- Merge cycle PRs whose gate is met, run the rollout and verify it live.
- Never start or merge R3. If an R3 PR is ready, put its approval line in the
  next owner message.
- Comment on any ticket that stalls and file follow-ups under the "Agent
  follow-ups" epic.

## Owner's part

Reply to the boundary message with "go" or edits. R3 approvals follow the usual
rule, one message per PR. Nothing else is expected between boundaries.

## Adjusting

A cycle that keeps slipping means the scope is too big: lower the count in this
file. Review the cadence itself after three cycles.
