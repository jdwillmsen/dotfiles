# Agent metrics store

`~/.local/bin/agent-metrics` keeps one row of numbers per AI tool session
(Claude Code and the [other tools](#other-tools)) in a private git repo, logs the plan quota as a time series, and answers
whether the audit may spend on a model call. It calls no model itself.

It is the first piece of the workflow audit loop: reports, the PR author and
session labelling all read from this store. The design is in
`docs/superpowers/specs/2026-10-09-agent-metrics-store-design.md`.

## What a run does

`agent-metrics collect` runs daily from a systemd user timer, at 06:30 on the
reporting host and 05:00 on any other (see "More than one box"):

1. Takes a lock, so a timer firing during a manual run waits for it.
2. Refuses a store with changes outside its own `sessions/`, `quota/` and
   `ledger/` directories, then pulls fast-forward only. Uncommitted changes
   inside them are leftovers of a run that died, and this run commits them.
3. Finds main transcripts under `~/.claude/projects` where the file or any of
   its subagent files changed in the last 3 days (`--since`), and builds one
   row for each. It does the same for every [other tool](#other-tools)'s
   sessions changed in that window.
4. Upserts rows by session id into `sessions/YYYY-MM.jsonl`. A session that
   is not rescanned keeps its row, so history survives a
   transcript that has been deleted.
5. Folds finished hours of the quota log into `quota/YYYY-MM.jsonl`.
6. Runs `agent-eval enrich` (joins outcomes to pull requests by ticket key; a
   failure is reported as `eval_enrich: failed` and never fails the run, and
   `--no-enrich` skips it), then mirrors the delivery ledgers (below). The
   timer and the report service pass `--no-enrich`: `agent-eval-collect` runs
   the one daily pass at 06:45, and a later collect mirrors what it found.
7. Commits when anything changed and pushes.

A failed push exits 1 with the commit kept; the next run delivers it. The
collector commits straight to the store's `main`. That is a deliberate
exception to the PR-only rule: the store is machine-written data with
nothing to review.

## What a row holds

Numbers and identifiers only. No prompt, code, tool output, command text or
transcript reaches the store.

| Group | Fields |
|---|---|
| Identity | `tool`, `session_id`, `entrypoint`, `cli_version`, `started_at`, `ended_at`, `population`, `pipeline`, `repo`, `cwd_hash` |
| Effort | `wall_s`, `active_s`, `idle_s`, `wait_human_s`, `prompts`, `interrupts` |
| Usage | `models` (per model, split into `main` and `subagent`), `cost_usd`, `unpriced_models`, `subagent_runs`, `subagent_types`, `skills`, `tools`, `mcp` |
| Cache | `cache_read_share`, `model_switches`, `compactions` |
| Friction | `tool_errors`, `denials`, `rate_limits`, `api_errors` |
| Output | `commits`, `pushes`, `prs_created`, `pr_links` |
| Quality | `bad_lines` |

The table is a Claude Code row; [other tools](#other-tools) record less.

Reading the numbers:

- **`population`** is `interactive` for sessions started from the terminal
  or T3 Code (entrypoints `cli`, `sdk-ts` and `t3-code`) and `scripted` for everything
  a pipeline launched. Most sessions are
  scripted, so averages across both mean little; always split them.
- **`cost_usd`** is an estimate at the list prices in
  `~/.config/agent-metrics/pricing.json`. On a subscription it is an index
  of relative use, not a bill. A model missing from the file is named in
  `unpriced_models` and left out of the total.
- **`active_s`** sums gaps of five minutes or less between records;
  **`idle_s`** sums the longer ones. **`wait_human_s`** is the idle time that
  ended in a prompt. It includes sessions left open overnight, so it is an
  upper bound.
- **`interrupts`** matches one message format and probably undercounts.
- **Identifier fields** (skill, tool, MCP server, subagent type, model) are
  cut to 64 characters. A value with any character outside
  `[A-Za-z0-9:_.@/-]` is stored as `_invalid`, and one shaped like a common
  credential as `_redacted`.
- **`session_id`** is the transcript's file name.
- **Not handled:** forked or resumed sessions are not de-duplicated, and a
  session resumed across months stays in the month it started.

## Other tools

`tool` names the tool a row came from; a row without one is Claude Code's,
written before the field existed. Parsers are in
`~/.local/lib/agent-metrics/tool_sessions.py`.

**Readers stay Claude-only.** Reports, trends, labels, findings and the budget
base read rows through `claude_rows`, so another tool never changes their
totals. Splitting by tool is for a reader that asks for it.

A counter a tool does not record is **absent**, never 0. A field name means the
same as in a Claude row, except that cache writes are one `cache_write` count
(no 5-minute and 1-hour split) and `cost_usd` is only a cost the tool itself
recorded. Nothing is priced from `pricing.json`. Every row has `session_id` and
`started_at`.

| `tool` | History read | Recorded | Not recorded |
|---|---|---|---|
| `codex` | `~/.codex/sessions`, `archived_sessions` rollouts | tokens per model, tools, MCP, errors, interrupts, compactions, git and gh outcomes | cost |
| `opencode` | `~/.local/share/opencode/opencode.db` | tokens per model, tools, errors, compactions, git and gh outcomes | MCP, interrupts; its cost column is 0 for the models used here |
| `grok` | `~/.grok/sessions` | tokens and cost per model, tools, MCP, errors, interrupts, git and gh outcomes; compactions when `signals.json` exists | tokens and cost when no turn finished |
| `antigravity` | conversation databases under `~/.t3/userdata/providers/antigravity` and `~/.gemini/antigravity` | tokens per model, tools, MCP, failed tool steps | cost, command outcomes, interrupts |
| `pi` | `~/.pi/agent/sessions` | tokens, cost, tools, errors, interrupts, compactions, git and gh outcomes | MCP |
| `cursor` | `store.db` under `~/.cursor/acp-sessions` and `chats` | prompts, tool names, start time | end time, model, tokens, tool failures |
| `muse` | `~/.local/share/muse/sessions` | times, prompts, model, failed model calls | tokens, tools |
| `qwen` | `~/.qwen/projects/*/chats` | times, prompts, model, failed model calls | tokens, tools |
| `copilot` | VS Code Copilot Chat's `session-store.db` | times, prompts | model, tokens, tools |

- Muse and Qwen had no session with a model reply when their parsers were
  written, so where they put token counts is unknown.
- Antigravity publishes no schema. Its protobuf field and step numbers were
  read off local conversations, so a new version may need them checked; a
  record that no longer decodes is counted in `bad_lines`.
- `population` is set only where the history tells: `codex`, `grok`, and an
  OpenCode child session. Codex subagent threads are rows of their own,
  `scripted`, because a rollout does not name its parent.
- A Cursor session that never sent a message has no `store.db` and no row.
- **No readable history:** the Copilot CLI (`~/.copilot` holds only process
  logs). The other directories under `~/.gemini` hold no conversation.
- **Not collected:** Aider. `.aider.chat.history.md` writes answers unescaped,
  so a line quoted in one reads as a model name or a token count.
- **Not collected:** Claude Code under another config directory
  (`~/.claude-*`).
- A session that cannot be read, such as one holding text that is not UTF-8,
  is skipped with one line naming the tool and the error type, and counted in
  `tool_sessions_skipped`. A database that cannot be read at all, or that a
  writer has locked, is one line and no rows.
- SQLite stores are opened read-only. A write-ahead-log database with no log is
  read as an immutable file, so that reading creates nothing beside it.

The same [identifier filter](#what-a-row-holds) applies to every string, and
for these tools a value is also stored as `_invalid` when it looks like an email
address or starts like a path or file URL (`/`, `~`, `./`, `../`, a drive
letter or `file:`). A relative path with no such mark, such as `home/u/.env`,
cannot be told from a model name like `vendor/model` and is kept. No title, prompt, answer, command, path or
account column reaches a row.

### Rolling out `tool`

A version of `agent-metrics` from before `tool` cannot share a store with these
rows: its `budget check` exits 2 on them, and it matches rows by session id
alone. A normal run also adds `"tool":"claude"` to the Claude rows it rescans.
So update every box that shares the store at once:

1. On every box, stop the timers that run `collect`, and let a running one
   finish. `agent-report@.service` collects first, so its timers count:

   ```sh
   systemctl --user stop agent-metrics-collect.timer 'agent-report-*.timer' 'agent-propose-*.timer'
   ```
2. Run `chezmoi apply` on every box, then check that it restarted none of them
   (`systemctl --user list-timers 'agent-*'`).
3. Start them again on every box (`agent-report-*` and `agent-propose-*` run on
   the reporting host only):

   ```sh
   systemctl --user start agent-metrics-collect.timer
   systemctl --user start agent-report-{daily,weekly,biweekly,monthly,quarterly,yearly}.timer
   systemctl --user start agent-propose-{daily,weekly,monthly}.timer
   ```
4. From the reporting host, fill in the history without touching Claude rows:

   ```sh
   agent-metrics collect --no-claude --since 2000 --no-enrich
   ```

## Quota log

The dollar figures cannot say how close the plan is to its limit. The status
line can: Claude Code hands `claude-status` the five-hour and seven-day used
percentages on every refresh, and it appends them to
`~/.local/state/agent-metrics/quota.jsonl` at most once every five minutes.
T3 Code sessions draw no status line, so `providers snapshot` (below) also
appends the Claude windows T3 last checked, dated at that check. The
provider's name does not matter, and a check over 30 minutes behind the newest
is ignored. `agent-pace` reads
this log and the store's hourly `quota/` rollup to learn when in the week the
quota is used, and bends its pace line to match.

Claude's own plan numbers as claude.ai reports them (including usage that
never reaches a local transcript, such as cloud routines) are logged by
[`claude-usage`](claude-usage.md).

## Provider limits

T3 Code keeps each provider's plan and quota windows fresh in
`~/.t3/caches/*.json`. `agent-metrics providers snapshot` appends one reading
per provider to `~/.local/state/agent-metrics/providers.jsonl`, and
`agent-metrics-providers.timer` runs it every 15 minutes. It calls no provider
itself, so a reading is only as fresh as T3's own check, and none are logged
while T3 Code is not running. `collect` folds finished hours into
`providers/YYYY-MM.jsonl` in the store, keeping the highest percent per window
in each hour; the local log keeps 35 days.

A row holds the provider id, display name, plan label, model count, whether it
is signed in, and per window an id, label, kind, length in minutes, reset time
and `used_pct`. The account address T3 also caches is never read into a row,
and labels that are not plain words are dropped.

What a provider reports varies, and a missing window is not a clean bill:

- **Claude** reports a five-hour, a weekly and a per-model weekly window.
- **Codex** reports one monthly window for the free plan.
- **Cursor** reports a monthly total split into Cursor models and other models.
  That is the legacy plans' layout. The X Subscription plans have one weekly
  pool for Grok and Composer; how T3 reports it is unchecked.
- **Grok, Antigravity, OpenCode** report no windows. Grok does enforce a limit
  (a session here failed with "usage limit reached"); T3 just cannot see it.

Providers give a percent, never tokens or dollars, so cost stays Claude-only.
`agent-metrics providers` prints the newest local reading of each; the trends
page charts them.

## Delivery ledgers

The agent-eval and merge-captain ledgers are local files that rotate or get
edited, so `collect` mirrors them into `delivery/<kind>/YYYY-MM.jsonl` (month
of the row's `at`) for the trends Delivery page. `agent-metrics delivery sync`
does only this step, with no session scan and no GitHub call, and commits just
`delivery/`.

| Kind | Source | Key |
|---|---|---|
| `captain-log` | `log.jsonl.1` and `log.jsonl` | the decision without its time: a poll repeating a verdict is one row, at its first sighting |
| `captain-reviews`, `captain-approvals`, `captain-rollouts` | `reviews.jsonl`, `approvals.jsonl`, `rollouts.jsonl` if present | the whole row; a rollout is keyed by repo and PR, the last line wins |
| `eval-outcomes`, `eval-assignments` | agent-eval `outcomes.jsonl`, `assignments.jsonl` | `id`; the last line wins, so an enriched outcome replaces the earlier one |

Re-running changes nothing, and stored rows outlive a ledger's rotation. Only
numbers and identifiers are copied. A merge-captain reason becomes a fixed code
(`checks-failed`, `unresolved-threads`, `tier-above-max` with the risk classes
as `detail`, `review-changes` with `n`, and so on; anything else is `other`),
so check names and GitHub's refusal text never arrive. A pull request is its
repo and number, a head is 12 characters, and an outcome id that is not
identifier-shaped (T3 thread ids embed escaped command text) is stored as a
hash. Notes, titles, bodies and review ids are never read. The captain's `run`
summary lines are dropped. A rollout row (merge-captain's
`rollouts.jsonl`, appended on every state change) is kept as repo, pr, tier,
kind, state (a fixed set; anything else is `unknown`), `merged_at` (stored as
`at`, so the row stays in one month), `checked`, `deadline`, `closed`, and
counts of failures and alerts and the commit count. The latest row per repo
and PR wins. Failure text, reason, fingerprint and head and base are not
copied.

State directories follow the tools' own overrides
(`AGENT_EVAL_STATE`, the merge-captain state variable, else
`$XDG_STATE_HOME`). Nothing here changes how either tool behaves.

## Budget

The audit's own model spend is capped by `~/.config/agent-metrics/budget.json`:

| Key | Default | Meaning |
|---|---|---|
| `plan_pct` | 1 | Planned spend, as a share of the trailing 30 days of estimated usage |
| `hard_pct` | 5 | Hard stop, same base |
| `weekly_quota_cutoff_pct` | 85 | Hold model work while the weekly plan quota is at or above this |

The base floats, so the allowance shrinks as usage does. Spend is counted
per calendar month from `ledger/YYYY-MM.jsonl` and never carries over.

| State | Meaning | `budget check` exit |
|---|---|---|
| `ok` | Within the plan | 0 |
| `critical-only` | Over the plan, within the hard stop | 0 with `--critical`, else 3 |
| `stopped` | Would pass the hard stop | 3 |
| `quota-hold` | Weekly quota at or above the cut-off and not yet reset | 3 |
| `no-baseline` | No priced sessions in the last 30 days | 3 |

The hold uses the newest reading that carries a weekly percentage. When that
reading has no usable reset time, it holds until the reading is 7 days old.
An unknown quota does not block, because readings stop when neither a terminal
session nor T3 Code is running; the dollar caps still apply and the output says the quota is
unknown. A ledger, config file or stored cost that cannot be read as a
finite, non-negative amount exits 2: it is never treated as an allowance.

Anything that spends on a model runs `budget check` first and
`budget record` after. `budget.json` is not for agents to edit.

## Running it by hand

```sh
agent-metrics                               # store, last commit, latest quota
agent-metrics collect --dry-run             # counts only; writes nothing
agent-metrics collect --since 90            # one-time backfill
agent-metrics collect --no-claude           # the other tools only
agent-metrics collect --no-enrich           # skip the GitHub search per ticket
agent-metrics delivery sync                 # mirror the delivery ledgers only
agent-metrics providers                     # newest local reading per provider
agent-metrics providers snapshot            # log a reading now
agent-metrics budget                        # state and the numbers behind it
agent-metrics budget check --need 5         # exit 0 when $5 may be spent
agent-metrics budget record --usd 3.2 --run weekly
agent-metrics row <transcript.jsonl>        # the row one transcript produces
```

Exit codes: 0 success, 1 runtime failure, 2 usage or setup error, 3 budget
denied.

## First-time setup

```sh
gh repo create jdwillmsen/agent-metrics --private
agent-metrics init
agent-metrics collect --since 90
```

`init` clones the repo named in `~/.config/agent-metrics/config.json` to
`~/.local/share/agent-metrics/store`. Until it has run, the daily timer fails
with a message naming it.

## Scheduling

`agent-metrics-providers.service` and `.timer` take the provider snapshot
every 15 minutes. They have no backfill to read first, so the enable script
starts them at once. `agent-metrics-collect.service` and `.timer` live in
`home/dot_config/systemd/user/`, and
`run_onchange_53-enable-agent-metrics.sh.tmpl` enables the timer on a home
apply without starting a run. Like the audit timers, it needs linger to run
without a login session.

```sh
systemctl --user list-timers 'agent-metrics-*'
journalctl --user -u agent-metrics-collect -n 50
```

### More than one box

Every box collects into the same store. `agentMetricsReporter` in
`home/.chezmoidata.yaml` names the one host that also runs the report, notify,
digest, trends and propose timers; the enable scripts switch them off everywhere
else. Each box labels its own sessions, because transcripts never leave it.

Rows are keyed by session, hour or ledger entry, so two boxes never count the
same thing twice. Where both saw the same provider-hour, the row keeps the
signed-in or fuller one and the highest percent per window, ignoring a window
that had already reset. That assumes both boxes use the same account with a
provider. A quota hour keeps the row stored first.

Timers that were off keep their old `Persistent=` stamps, so switching them on
again, by moving the reporter or reverting this, starts every missed run at
once. Remove the stamps in `~/.local/share/systemd/timers/` first.

The reporter collects at 06:30 and labels at 06:50; every other box does so at
05:00 and 05:25, because a push that loses a race leaves that clone diverged and
its next fast-forward-only pull fails. If that happens, run `git pull --rebase` in the store by hand. With more
than one collect-only box, give each its own times.

A box needs the commit signing key, or every collect fails at the commit.
