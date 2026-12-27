# Delivery cadence — JDWLABS

A two-week cycle for a side project the owner can give about ten minutes per
fortnight. Agents plan, work and report; the owner replies once per cycle.
Other streams can copy this by changing the project key and the cycle label.

## The cycle

- Cycles are fortnights on the `agent-audit` grid (Mondays, counted every two
  weeks from 1970-01-05; 2026-12-07 is a cycle start). A Monday is a
  **boundary** when `(days since 1970-01-05) % 14 == 0`, otherwise it is a
  **mid-cycle** Monday. Cycle 1 runs 2026-12-07 to 2026-12-20.
- Work in a cycle carries the label `cycle-YYYY-MM<a|b|c>` (first, second or
  third cycle starting in that month; a month can hold three). One Task per
  cycle, `Cycle <label>`, sits under the org epic and holds the goal, scope, owner decisions and the review
  comment. Saved filter: `project = JDWLABS AND labels = <label>`.
- Jira has no sprints or versions on this project, so the label is the whole
  mechanism; nothing needs a board setting.
- After Cycle 1, work starts on the Wednesday of a boundary week: Monday
  drafts, Wednesday labels and starts the first tickets. Cycle 1 was drafted and
  labelled in advance, so the 2026-12-07 run starts it with a nudge instead of
  drafting.

## What goes in

About six tickets, picked in this order:

1. In Verify, Review or In Progress, in that order, so unfinished work finishes
   first. A Blocked ticket counts once its blocker is cleared.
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
| Wednesday 09:30 | Boundary week only: read the owner's reply, label the cycle and start its first tickets. |

**Boundary Monday** — one message to the owner, nothing else:

- *Shipped*: tickets whose change is live, with the PR and rollout evidence.
- *Slipped*: what did not finish, and why in one line.
- *Owner decisions*: one numbered list, each with a recommendation, the full
  URL to open, and what can wait.
- *Next cycle*: the draft scope with tier per ticket.
- *Flow*: the median days from first In Progress to Done for tickets finished
  this cycle, and the oldest ticket in each of In Progress, Blocked, Review and
  Verify. Mid-cycle Mondays put the same figures in a comment on the Cycle
  ticket.

The run files the review as a comment on the closing Cycle ticket and creates
the next Cycle ticket and labels. The `backlog-sweep` skill's close-out
rules decide what goes to Done, owner-only cases first.

**Wednesday** — the only run that reads the owner's reply to the boundary
message, so a reply sent any time before it is picked up here. "go" or silence
means the draft stands; edits replace the drafted scope. Label the tickets, drop
any R3 item from the start list, comment on the Cycle ticket that it started
(as drafted or with the owner's edits), then start up to three unstarted R0–R2
tickets with the same rules as the nudge.

**Mid-cycle nudge**, capped at three tickets started and no more than one run
per Monday:

- First finish: run the final check on Verify tickets, then merge cycle PRs whose
  gate is met, run the rollout and verify it live. The Done rule above applies.
- Then classify cycle tickets with `change-class` and start up to three unstarted
  R0–R2 tickets through `task-dispatch`, or fewer when the stream limits in
  `delivery.md` ("Finish before starting") are tighter.
- Never start or merge R3. If an R3 PR is ready, put its approval line in the
  next owner message.
- Comment on any ticket that stalls and file follow-ups under the "Agent
  follow-ups" epic.

## Owner's part

Reply to the boundary message with "go" or edits. R3 approvals follow the usual
rule, one approval per PR. Nothing else is expected between boundaries.

## Adjusting

A cycle that keeps slipping means the scope is too big: lower the count in this
file. Review the cadence itself after three cycles.
