# Agent burn

`~/.local/bin/agent-burn` spends Claude plan quota that would otherwise expire
unused. Every 30 minutes `agent-burn.timer` runs `agent-burn run`; if every gate
passes, it takes one task from a queue and runs it with `claude -p` (Sonnet) in a
fresh worktree on its own branch. It never pushes and never opens a PR: the
branch waits for a human or the `/no-mistakes` pipeline.

```sh
agent-burn status            # the decision and every gate's value
agent-burn run --dry-run     # same, as the timer would see it
agent-burn run               # start one task if the gates allow
```

## Gates

| Gate | Stops when |
|---|---|
| reading | the newest `claude-usage` reading is older than 90 minutes |
| pace | weekly use is not at least 10 points behind the linear pace line |
| five-hour | the five-hour window is at 60% or more |
| cap | weekly use is at 90% or more |
| daily | four runs have already started today (UTC) |
| queue | nothing is queued |

The pace line here is linear in time, unlike `agent-pace`, which may weight by
hour of week; this tool reads `claudeai.jsonl` directly because `agent-pace`'s
quota input can be days stale.

## Queue

`~/.local/state/agent-burn/queue/<name>.md`. First line `repo: <git checkout>`,
optional second line `base: <ref>`, then the brief. Tasks move to `running/`,
then `done/` or `failed/`; `runs.jsonl` and `logs/` hold the record.

## Limits

- Bash is allowed inside the run except `git push`, `gh`, `curl`, `wget`, `ssh`,
  `scp`, `sudo`, `kubectl` and `rm -rf`. The deny list is best-effort, so queue
  only R0/R1 work in repos you are content to have edited unattended.
- A task is cut off after 75 minutes.
- Output is a local branch in `~/worktrees/<owner>/<repo>/burn-*`; review it
  and ship it by the usual route. Remove with `git worktree remove`.
- `agent-burn.timer` is the kill switch: `systemctl --user disable --now agent-burn.timer`.
