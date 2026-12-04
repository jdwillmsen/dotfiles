# Merge captain leader lease

Status: approved ("one leader, others on standby"). R3 (it decides which host may
merge, and it changes how owner approvals are treated).

## Problem

`devbox` and `devbox2` each ran a live merge captain over the same repositories.
They duplicated reviews and merges, and `devbox2` removed an `approved/owner-chat`
label for an approval recorded only on `devbox`. Removing that label withdraws the
approval, so it was permanently void. All of a captain's memory (approvals, reviews,
ledgers, caps, rollout rows, the lock) is local to one host.

## Approaches

1. **Leader lease (chosen).** One host acts; the others stand by and take over when
   its lease expires. Local state stays correct because only one host writes at a
   time. Cost: no extra throughput, a takeover gap of up to about an hour, and
   pending R3 approvals are given again on the new leader.
2. **All hosts active, work split.** Partition repositories or pull requests between
   hosts. More throughput, which is not needed, and the split has to be agreed,
   rebalanced when a host is down and protected against both claiming one pull
   request: the same coordination problem as a lease, once per item.
3. **All hosts active with signed shared approvals.** Publish approvals and ledgers,
   signed, so any host may act on them. Rejected for now: agents run as the same OS
   user as the captain, so they can use any signing key it can. A signature would
   prove nothing that the local T3 check does not, while letting a forgery on one
   host authorise a merge on all of them. Revisit once the captain has its own unix
   account (JDW-209).

## Design

- The lease is the branch `merge-captain/lease` in one repository: GitHub is the one
  thing every host already depends on, so no new service is needed.
- Compare-and-swap: the new commit's parent is the commit read, and the branch moves
  with `force=false`; creation fails if it exists. The loser stands by.
- It has to be under `refs/heads`. A probe on 2026-12-04 showed GitHub accepting a
  non-fast-forward `force=false` update of a custom ref (`refs/merge-captain/*`), which
  would let both writers win; on a branch it answers 422.
- A branch can start workflows, so each lease commit carries `[skip ci]`. In
  `jdwillmsen/dotfiles` the push workflow runs on `main` only, and the branch rules
  cover the default branch only.
- The rules, failover timing and commands are in `docs/merge-captain.md`, "Running
  on more than one machine".
- Fail closed: an unreadable or malformed lease means no host that sees it acts.
  `fleet takeover` can replace a malformed one.
- A label another host's approval may stand behind is left on and never counted.

## Limits

- The check and the write that follows are two calls. A takeover in between lets the
  old leader finish that one write; a merge is still pinned to its head commit.
- Leadership lost between an App approval and its merge leaves that approval
  standing, as a pause does.
- Like the rest of the captain's local checks, this stops accidents, not a hostile
  process running as the same user, which can move the ref itself.
- Dismissing the App approval this run itself posted, after a merge failed, is not
  gated on the lease: it only removes what this host said.
- Every renewal adds a commit to the lease branch. It shares no history with `main`
  and is small, but it shows in branch listings and is fetched with them.

## Non-goals

- A manager of captains (scheduling, health checks or work assignment across hosts).
  Two hosts and one lease do not justify it; revisit if hosts need to work in
  parallel.
- Sharing approvals, ledgers or rollout state between hosts.
