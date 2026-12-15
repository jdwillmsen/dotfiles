# Agent burn

`~/.local/bin/agent-burn` spends Claude plan quota that would otherwise expire
unused. Every 30 minutes `agent-burn.timer` runs `agent-burn run`; if every gate
passes, it takes one task from a queue and runs it with `claude -p` (Sonnet) in a
fresh clone on its own branch. It never pushes and never opens a PR: the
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

- The run is wrapped in bubblewrap: a cleared environment (no session bus, ssh or gpg agent, tokens), an empty `/run` (no tailscaled, resolved, docker, snapd or bus sockets), `$HOME` replaced by an empty tmpfs with only `~/.claude` (read-only, private scratch for session state, writable login file), `~/.local/{bin,npm-bin,opt}`, the Claude install and toolchains read-only, and only the clone writable. The task has a private network namespace: its only route out is a CONNECT proxy on the host that allows the Anthropic API hosts on port 443, so tailnet machines, the LAN and loopback services are unreachable. Anything readable inside can still be sent to those hosts; the login file is the main such secret.
- Accepted risks: the task can read `~/.claude/history.jsonl` and similar files and could send them out through the Anthropic API itself, which the host allow-list cannot stop; it can corrupt `~/.claude/.credentials.json`, which the CLI refreshes in place; and its log under `~/.local/state/agent-burn/logs` is untrusted text with no size cap.
- Bash is allowed inside the run except `git push`, `gh`, `curl`, `wget`, `ssh`,
  `scp`, `sudo`, `kubectl` and `rm -rf`. The deny list is best-effort, so queue
  only R0/R1 work in repos you are content to have edited unattended.
- A task is cut off after 75 minutes.
- Output is a local branch in the source repo; ship it by the usual route. The task works in a clone that shares the source repo's objects read-only. The branch is fetched back into the source repo as data and the clone is deleted, so the result is the local branch `chore/burn-*` in the source repo. Review it before running anything from it (Makefiles, `.envrc`, `.claude/settings.json` hooks).
- `agent-burn.timer` is the kill switch: `systemctl --user disable --now agent-burn.timer`, and `systemctl --user stop agent-burn.service` to end a run already in progress.
