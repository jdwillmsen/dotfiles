---
name: codebase-tuneup
description: Audit one repository for slowness and waiting, junk code and useless tests, or cost, as a measured read-only report first, then fix only what the owner picks. Use when the owner says "tune up <repo>", "codebase tuneup", "why is this repo or its CI slow", "find the junk code" or "what is this repo costing". Not for clearing PRs or tickets (backlog-sweep, modernize) or reviewing a diff.
model: sonnet
---

# Codebase tune-up

Report, wait, then fix. Every claim carries a number and has survived an agent
trying to disprove it.

Modes: `speed` (CPU and memory limits, slow tool calls, slow CI), `junk` (dead
or duplicated code, tests that cannot fail) and `cost`. No mode named: report on
all three.

## Limits

- One repository per run. Check `claude-usage` before starting; in a series,
  report it after each run and check it again before the next.
- At most five helpers per run, finders and disprovers together, Sonnet or Haiku
  only. Reuse them with follow-up messages. Helpers start no agents of their
  own, and get these limits and the read-only rule in their brief.
- Deleting code or tests needs the owner's yes, naming the findings, at every
  risk tier. Skipping, disabling or narrowing a test counts as deleting it, even
  when it is only a second run of the same test elsewhere.
- Open PRs and tickets belong to `backlog-sweep` and `modernize`: note them,
  leave them alone.

## 1. Set up (read-only)

The report changes nothing: no commits, branches, PRs, comments, CI reruns,
deploys or writes to a live system. Never touch the owner's checkout, which may
be stale or dirty. Clone the default branch into a scratch directory and work
only there:

```
dir=$(mktemp -d) && gh repo clone <owner/repo> "$dir" -- --depth 100
```

Record the commit SHA. Install, build and test there with the repo's own
commands (read them from its CI workflow and README) and its pinned tool
versions; record any you could not match. A command that fails is a result:
record it and go on.

Run only install, lint, test and build commands, never a release, publish,
deploy, migration or infrastructure step, and read a script before running it.
Leave out any command that needs a real credential or reaches a live service,
and record it as not measured. In a fork, or a repository the owner does not
own, run none of its code, package install scripts included, unless the owner
says yes for that repository.

## 2. Baseline

Measure before looking for problems. Save each number with the exact command
that produced it. Time a local command three times with the build tool's cache
off, say which other caches stayed warm, and take the median. Download and
install caches may stay warm. One run is enough for a command over five minutes
on a shared machine; mark it `one run`. "Not applicable" and "could not measure"
are valid entries; a guess is not.

Exception to the live-service rule above: real use may be read, never changed,
with `kubectl get` (never Secrets), `top`, `logs` and Prometheus queries. Put
only numbers and redacted error text in the report, never secrets or personal
data.

| Mode | Measure |
|---|---|
| speed | CI time per workflow, job and step, and queue time, over each workflow's last 30 successful runs (`gh run list`, `gh api .../runs/<id>/jobs`); whether CI caches are restored (run logs); local install, lint, test and build time; CPU and memory requests, limits and real use where deployed (cluster apps: jdw-deployments); slowest tool calls in this repo's sessions (`~/.claude/projects/*<repo>*`, durations only; for dotfiles the folder name contains chezmoi) |
| junk | lines of source and of tests; unused files, exports and dependencies; duplicated blocks; coverage; whether the tests notice when a few important branches are broken one at a time |
| cost | runs last month by workflow and trigger times median job time, and whether those minutes are billed; artifact, cache and image size; build output size; paid services and model calls the code makes; requested against used cluster resources |

Run an unused-code or duplication tool only in the scratch directory, without
adding it to the repo. Its output is a lead, not a finding. Code, logs and
session text stay on this machine and with Claude: no other model provider,
hosted analyser, coverage upload or remote build cache, whether the repository
is public or private.

## 3. Find, then disprove

Work in rounds. In each, finders (one per mode; you may be one yourself) look
for problems not among those already judged, refuted ones included, then a
different agent gets each new finding and its command and is told to prove it
wrong: rerun it, search for the dynamic import, config entry, external caller or
deploy reference that keeps the code alive, and check the number. Verdict:
`holds`, `refuted` or `unproven`. Only `holds` is a finding. For a test or
coverage claim, the disprover breaks the code in its own fresh copy of the
clone, never the shared one, and watches the test.

A round is empty when it adds no finding that holds and is worth a PR of its
own; list smaller ones without counting them. Stop after two empty rounds in a
row, at six rounds, or when no helper can take a follow-up or the Claude usage
runs out. Say in the report which it was. Findings not yet disproved are
`unproven`, never `holds`. With no way to start a second agent, try to disprove
each yourself in one round and label every finding `not independently checked`.
Such a finding gets a second agent's check before it is fixed.

## 4. Report, then stop

Save it to `~/.local/state/codebase-tuneup/<repo>-<date>.md` and give it to the
owner:

- repo, SHA, modes, rounds run, helpers used;
- baseline table, with commands;
- findings, by mode: first what makes something fail or hides a failure, then
  time somebody waits for, then machine time, storage and lines, each largest
  first: id, mode, number now, change proposed, what it would save (marked as an
  estimate, or `unmeasured`), risk tier, and `deletes: yes|no`. The tier is the
  higher of `change-class --plan -` and the shared rules' tier table (never
  lower what it prints; a deletion often reads R1 and still needs the owner's
  yes);
- refuted and unproven, one line each with the reason;
- what was not measured, and why.

Nothing found is a complete report. Then wait. Do not fix, file or open anything
until the owner has read it and picked.

## 5. Fix what was picked

Work the chosen findings as normal changes: ticket, worktree, one concern per
PR, and the shared rules' risk tiers, labels, review and merge gates. Those win
over anything this skill says. R3 starts with the owner interview.

Then repeat the baseline command for each change, same machine or runner class,
and put before and after in the PR. CI and cost numbers that need real runs are
filled in after the merge. A change whose number did not move is reported as
such; propose reverting it rather than claiming a gain.
