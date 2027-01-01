# claude-standin

When Claude stops answering, `~/.local/bin/claude-standin` starts a stand-in on
the Grok lane so safe work carries on, and stops it when Claude is back. No model
decides when: a systemd user timer runs `claude-standin tick` every ten minutes.
What the stand-in may do is its playbook,
[`~/.config/agents/standin.md`](../home/dot_config/agents/standin.md).

## How "out" is decided

`agent-pace status` reports `claude.state`, from the session transcripts on this
box (last 12 hours):

| State | Meaning |
|---|---|
| `out` | The lead's model family (Opus) has a limit refusal with no later reply, and its stated end (or 75 minutes, when it states none) has not passed |
| `ok` | No such refusal, and Claude replied in the last 30 minutes |
| `unknown` | Neither. Starts nothing |

A quota percentage never decides this: it is only as fresh and complete as T3
Code's own check. A refusal that names a model counts for that family only.
`agent-pace` leaves the refused families' lanes off every ladder and defers work
only they may do.

## What happens

The stand-in runs in its own empty folder, registered in T3 as the **Stand-in**
project by `on` or `drill`, so its session does not start among private repos.

1. `out` on two ticks in a row, with at least two refusals: a thread titled
   **Stand-in: Claude is out** appears in T3 Code.
2. It gets one round every 30 minutes. Each round writes a state file under
   `~/projects/jdwillmsen/reports/free-models/state/`.
3. It is told to stop when Claude replies, or when the refusal's end is 75
   minutes past with no new refusal. The lead thread, if set, is told once the
   stand-in's last turn has ended.

Claude is not probed. Scheduled runs on Claude threads are what show whether it
answers again.

**If Grok cannot run**, nothing stands in and a thread says so: the lane is
paused in `lanes.toml`, two rounds failed, or its thread was unreadable or
waiting for an hour.

## Commands

```sh
claude-standin                      # switch, current stand-in, Claude's state
claude-standin on --lead <thread>   # let the timer act; tell this thread after
claude-standin off                  # stop now and stay off
claude-standin threads              # public threads, no titles; the stand-in's only list
claude-standin drill --note <text>  # one supervised, read-only practice round
claude-standin check --run <id>     # used by the stand-in: exit 3 means stop
```

The switch is per box and off until turned on. Turn it on where the lead runs,
and nowhere else, so there is only ever one stand-in.

## What the stand-in sees

Public work only until its account's Privacy Mode is confirmed. `threads` lists
a thread from the last day only when every pull request on it is in a public
repo, or the stand-in started it; a thread with more pull requests than T3 lists
is left out. It starts new work only from `state/ready.md`, where the lead lists free tickets.
A practice round writes to `free-models/practice/`, not `state/`.

## Limits

The stand-in's rules are instructions. Nothing technically stops its session from
running a command the playbook forbids or opening a thread it should not. A
thread qualifies by its pull requests, not by what is written in it.
