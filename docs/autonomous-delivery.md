# Autonomous delivery

How work flows when the owner brings ideas and agents do the rest: classify by
risk, route each task to a model lane by rule, spend the weekly plan quota on
purpose, and measure every model so the choice improves. The design and its
reasoning are in `docs/superpowers/specs/2026-10-23-autonomous-delivery-design.md`;
the options considered and the data behind them are in
[`ticket-driven-agent-workflow.md`](ticket-driven-agent-workflow.md).
The JDWLABS two-week planning cycle is in [`cadence.md`](cadence.md).

## The pieces

| Piece | What it does | Where |
|---|---|---|
| `change-class` | Classifies a plan, ticket, diff or PR as R0–R3 with tags. No model call. | `~/.local/bin/change-class`, policy `~/.config/agents/change-risk.toml` |
| `agent-pace` | Reads the plan-quota log, works out where the week should be, and picks a lane for each task. | `~/.local/bin/agent-pace`, lanes `~/.config/agents/lanes.toml` |
| `agent-eval` | Keeps the assignment and outcome ledgers, collects T3 delegated-task history, scores each lane per task class, advises keep, probation or promote. | `~/.local/bin/agent-eval`, ledgers `~/.local/state/agent-eval/` |
| `merge-captain` | Reviews and rebase-merges R0–R2 pull requests by tier, labels R3 for the owner; every listed repo live at R2, the org repos once their owner has a token. See [`merge-captain.md`](merge-captain.md). | `~/.local/bin/merge-captain`, config `~/.config/agents/merge-captain.toml`, log `~/.local/state/merge-captain/` |
| `models` report section | Puts the scoreboard and pace in the daily to yearly agent reports. | `agent-report` |
| Rules and skills | Risk tiers, stuck protocol, ticket-per-thread, dispatch. | shared `AGENTS.md`, skills `jira-followup`, `task-dispatch` |

## Risk tiers

| Tier | Merge gate | Human |
|---|---|---|
| R0 trivial | green CI | no |
| R1 low | one agent review in a fresh context | no |
| R2 medium | Sonnet-or-better review, bot findings resolved | no |
| R3 critical | Opus review | interview before work, approval before merge |

Highest tier wins and a rule can only raise it. R3 covers production config and
promotion, infrastructure that gets applied, auth and secrets, data and
migrations, network policy, the agent rules themselves, repository governance,
the Trivy ignore policy and config, and game servers. Size alone lifts a change
to at most R2.

The one way down is an `[[exception]]` in the policy, and only an owner ruling
adds one. It names the path rules it may lower, the repos it covers and the
path globs of its scope, and lowers a hit only when that path is in scope.
Every other path keeps its own tier, so a mixed change stays high. Plans are
never lowered, because no word list can prove a sentence stays in scope, so a
plan for scoped work still gets the R3 interview. Content rules (secrets, keys,
cluster RBAC, destructive commands, FWB names and FWB or fwb-seed ports) can
never be lowered, so a path is lowered only when its changed lines were read in
full: `--files`, a binary diff, a truncated line or file and an unknown repo
lower nothing.

`fwb-reference` (both repos) matches FWB's name and `fwb-port`
(jdw-deployments only) its ports, both skipping comment-only lines and
repo-level docs and tests. `fwb-port` covers FWB's ports (31132, 31134,
31160-31179, 19132) and fwb-seed's (31300, 31301, 31310-31329, 19135) in
decimal or hex, with or without `_` or leading zeros. It stays out of gameops
because 19132 is also Bedrock's default, which crew code uses locally. Ports
written any other way are not caught. `fwb-reference` also matches `crew-23`,
the unit that plays on fwb-seed, so a template that singles it out by id
(`eq .id "crew-23"`) is R3; a new fwb-seed unit needs adding there too.

| Exception | Tops out at | Scope | Stays R3 |
|---|---|---|---|
| `lab-pg-crew` | R2 | `jdwillmsen/jdw-deployments` `charts/crew-lab`, `charts/proving-grounds` and their `tools/` scripts; `jdwillmsen/gameops` `minecraft/crew`, `minecraft/crew-control`, `minecraft/lab-packs`, `packs/lab-mods-*` | FWB, `fwb-seed`, `argocd/prd/config.yaml` (it also carries FWB), `minecraft/agent` (FWB's chat agent), `charts/crew-lab/values-fwb-seed-unit.yaml` (crew-23, the unit that plays on fwb-seed; rule `fwb-seed-unit`), any changed non-comment line naming FWB (`fwb-reference`) or, in jdw-deployments, an FWB or fwb-seed port (`fwb-port`), and every plan (production, restarts, money and the rest) |
| `dotfiles-skills` | R2 | The five everyday `jdwillmsen/dotfiles` skills named one by one in the policy | Everything not named, including any new skill, every install script, rule files, merge-captain, `agent-pace`, `agent-eval`, `agent-burn`, hooks, mods and settings; the browser, PR, backlog and dispatch skills; a skill edit that grants tools, adds hooks or runs shell on load (`skill-permissions`); and any changed line another content rule matches |

Tuning: a false R3 is a rule to narrow (add an `exclude`, tighten a glob), not a
reason to lower the tier. A missed R3 is a rule to add, and that is a
rules-file change, which is itself R3.

## Pacing the week

`agent-pace status` shows where the 7-day window should be by now. Under the
line, more tasks go to Sonnet and Opus until the quota is used by the end of
the window; over it, work shifts to free lanes.

At 85% of the five-hour window Claude lanes pause until it resets. Opus is
capped at 20% of dispatches. Targets, gain and caps are in `lanes.toml` under
`[pacing]`.

### Quota readings

A session with no five-hour block repeats a lagging weekly value, so
`used_pct` is the highest reading of the current window from the 24 hours up to
the newest one, not the newest itself. A line whose reset time lies more than
one window plus an hour after the reading is corrupt: it is dropped and counted
in `quota_skipped`.

### The pace curve

The line is not straight in time; it follows when work actually happens.
`agent-pace curve` prints an hour-of-week weight table (UTC, 1 is an average
hour) learned from the last 28 days (`curve_history_days`) of quota readings:
the local log plus the metrics store's monthly hourly rollups.

- The rise in the weekly percent is the use in between, spread evenly over a
  gap when no status line was running.
- Only a reading with a five-hour value is fresh. A session whose payload has
  no five-hour block repeats a lagging weekly value for hours, so such a
  reading counts only when it is a new high.
- Each rise above the window's running high is spread back to the last
  reading that set or freshly confirmed that high. Falling readings, and stale
  ones equal to the high, are ignored, so a window's credited use is its peak.
- A window's baseline is its opening 0% when that is within the 28 days,
  otherwise its first fresh reading. Reset times a few seconds apart are one
  window.
- Each hour of day and each weekday is shrunk toward the average, the
  hour-of-day profile is smoothed over neighbouring hours, and no hour weighs
  less than a quarter of an average one.

Under a week of history the line stays linear and `status` says why. If
learning the curve fails, the line is linear, `status` carries a
`curve.warning` and `agent-pace curve` exits 1; dispatch carries on. `status`
shows the weighted share of the window gone (`curve.elapsed_weighted_pct`) and
the linear line for comparison; the end-of-window floor on the multiplier
still keys off clock time. Set `curve = "flat"` under `[pacing]` to go back to
a straight line.

## Choosing a lane

Eligibility first: the lane lists the task class, may implement the tier, is
available, not cooled down and under its concurrency cap. Two lane fields add a
limit from the provider's terms. `public_only` leaves the lane out unless
`--repo` names a repository GitHub says is public; no answer counts as private.
`trial_only` leaves it out unless the caller passes `--trial`, which says the
result will not ship. Then weight:
`share × pacing × evidence × exploration`. Evidence is the lane's quality
record for that class, shrunk toward its prior until it has enough samples.
Under-sampled lanes get a small boost on R0 and R1 work only, which is how new
models are tried without risking anything that matters. Free lanes implement
up to R1; the scoreboard can advise allowing R2, and the owner accepts that by
editing `max_risk` in `lanes.toml`.

## Review cadence

All of these come from `agent-report` once the `models` section is in.

| Cadence | Look at | Decide |
|---|---|---|
| Daily | pace gap, cooldowns, dispatch mix, unmapped models | nothing, unless a lane is stuck in cooldown |
| Weekly | scoreboard per lane and class, completion, quality, cost | whether the share mix moved the right way |
| Biweekly | verdicts, promotion advice, retry and escalation rates | promote or demote a lane's `max_risk` or class list |
| Monthly | fitness per lane over the month, R3 interview rate, false-positive notes on the rules | keep, probation or drop a lane; retune baseline shares and `change-risk.toml` |

A lane's quality score counts only capability: quota, rate-limit, timeout and
retired-model failures are availability and are tracked separately, so a
free model is not marked down for a provider outage.

## Adding a model

Add a `[[lane]]` to `lanes.toml` with `status = "explore"`, `max_risk = "R0"` and
a low share. Set `public_only` if the provider keeps or trains on prompts, or if
nobody has read its terms, and `trial_only` if its terms bar production use. The lane receives only R0 work. When the scoreboard has enough samples,
`agent-eval verdicts` says keep, probation or drop; to widen it, change
`status` to `active` and raise `max_risk` one step at a time.

## Running it

Live since 2026-10-23. Two systemd user timers drive it:

| Timer | When | What |
|---|---|---|
| `merge-captain.timer` | every 15 minutes | classify open PRs, review, merge R0–R2 where the repo is live |
| `agent-eval-collect.timer` | daily 06:45 | `agent-eval collect` then `enrich`, so reports have outcomes |

Every listed repo is live (up to R2). The six jdwlabs and dotablaze-tech repos set
`require_token`, so they wait (`token-required`, no GitHub call) until their owner has
run `merge-captain auth <owner>`, then start by themselves. A `dry-run` repo is
classified and logged and nothing is written. Read what the captain did:

```sh
merge-captain status                       # config in force, caps used, last runs
tail -n 20 ~/.local/state/merge-captain/log.jsonl
merge-captain explain jdwillmsen/gameops#210    # what it would do for one PR, no side effects
agent-pace status                          # where the week should be, and the model mix
agent-pace curve                           # the hour-of-week weights the pace line follows
agent-eval scoreboard                      # how each model is doing per task class
```

An assignment from `agent-pace assign` stays open until an outcome with the same
id exists. It closes when the task's `clientRequestId` equals the assignment id
(`agent-eval collect` then records the task under it, with the assignment's lane,
class and risk) or when `agent-eval record --id <assignment>` is called. The
link holds only for the first thread created at or after the assignment that ran
on its lane's model; any other thread reusing the id is recorded under its own
hash, and so is the thread of an assignment that was closed by hand. An
unclosed assignment holds its lane's concurrency for 4 hours, so a dispatch that
skips both can fill a lane and leave the merge captain with no review lane.

Stop it at once with `merge-captain pause --reason "why"`; `resume` undoes it.
To take another repo live, change its `mode` in `merge-captain.toml` in the
dotfiles source (a change to that file is R3, so a person approves it).

## Known limits

- A review the captain trusts is one its own ledgers back. A process running as
  the same unix user can still forge that; the guard hook stops accidents and
  injected shortcuts under Claude Code only. A separate account and a
  fine-grained token are the real fix (JDW-209).
- Reviewers are Claude lanes only. `opencode run` cannot be locked down to no
  tools, so free-model reviewers are off. Free lanes still build and are scored.
- The captain does not yet know which model wrote a PR; it reads commit
  trailers for that (`Assisted-by:`), and falls back to "unknown" without them.
- GitHub search allows 30 calls a minute, and `agent-eval enrich` needs two per
  ticket per owner, so a large backlog takes several daily runs. Each ticket's
  result is saved as it is found. A limit hit is retried after 60 seconds, up to
  three times in a row and never past the time budget (`--max-minutes`). A run
  that then stops on the limit, its budget or a timeout leaves the rest unchecked, and the next one
  starts with the never-checked and then the longest-unchecked tickets
  (`enrich-state.json` beside the ledgers). A ticket with a merged or closed
  result is looked at again only weekly, or when it gets a new attempt.

## Not built yet

- GitHub rulesets keyed to the risk tier, and a Jira field for it.
- Mirroring the ledgers into the metrics store.
- A rollback safety net for production services: a last-known-good record and an
  automatic revert on a failed health check.
