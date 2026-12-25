# Service inventory — what runs on this box when nobody is logged in

[`persistence.md`](persistence.md) explains the *model*: tmux, linger and
resurrect, and why a plain SSH session dies. This is the *census*: the
long-lived daemons that model keeps alive, who owns each one, and the single
command that tells you whether it is healthy.

The gap this closes is an incident one. When something remote stops answering,
the question is never "how does linger work" — it is "what is supposed to be
running, and which layer just went away." Re-deriving that from `ps` under
pressure is how a five-minute outage becomes an hour.

The web UIs elsewhere in the homelab (Proxmox, ArgoCD, Grafana, Vault and the
rest), with where each login lives, are in [`homelab-urls.md`](homelab-urls.md).

## The inventory

| Service | Scope | Owned by | Enabled | Listens on | Health check |
|---|---|---|---|---|---|
| `tailscaled` | system | `scripts/provision-tailscale.sh` (root step, not `chezmoi apply`) | yes | UDP `41641` all interfaces; TCP `443` on the tailnet addresses (Serve); a random high port per family for the peer API | `tailscale status` |
| `t3code.service` | user | `npx t3@latest service install` — vendor-generated; the repo owns its provider-PATH drop-in | yes | `127.0.0.1:3773` | `systemctl --user status t3code` |
| `no-mistakes-daemon-<hash>.service` | user | `no-mistakes daemon start` — **unit vendor-generated**; the binary is repo-owned | yes | unix socket only (`~/.no-mistakes/socket`) | `no-mistakes daemon status` |
| `ssh.socket` → `ssh.service` | system | apt (`openssh-server`) | socket enabled, service `disabled` by design | `0.0.0.0:22`, `[::]:22` | `systemctl status ssh.socket` |
| `docker.service`, `containerd.service` | system | `run_once_49-install-dev-tools.sh.tmpl` (opt-in, via `chezmoi apply`) | yes | nothing — no containers, `docker0` is DOWN | `docker info` |
| `t3-session-expiry.timer` → `.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_51-enable-t3-session-expiry.sh.tmpl` — **repo-owned** | yes, installed by a home apply; a box that has not applied since the units landed reads `not-found` here | — | `systemctl --user list-timers t3-session-expiry` |
| `agent-audit-{weekly,biweekly,monthly,quarterly}.timer` → `agent-audit@.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_52-enable-agent-audit.sh.tmpl` — **repo-owned**; see [`agent-audit.md`](agent-audit.md) | yes, installed by a home apply; `not-found` until one runs | — | `systemctl --user list-timers 'agent-audit-*'` |
| `agent-metrics-collect.timer` → `.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_53-enable-agent-metrics.sh.tmpl` — **repo-owned**; see [`agent-metrics.md`](agent-metrics.md) | yes, installed by a home apply; `not-found` until one runs | — | `systemctl --user list-timers 'agent-metrics-*'` |
| `agent-report-{daily,weekly,biweekly,monthly,quarterly,yearly}.timer` → `agent-report@.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_54-enable-agent-report.sh.tmpl` — **repo-owned**; see [`agent-report.md`](agent-report.md) | yes, installed by a home apply; `not-found` until one runs | — | `systemctl --user list-timers 'agent-report-*'` |
| `agent-notify.timer` → `.service`, `agent-notify-digest.timer` → `.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_55-enable-agent-notify.sh.tmpl` — **repo-owned**; see [`agent-notify.md`](agent-notify.md) | yes, installed by a home apply; `not-found` until one runs | — | `systemctl --user list-timers 'agent-notify*'` |
| `agent-trends.timer` → `.service` | user | same directory and trigger as `agent-notify` — **repo-owned**; see [`agent-trends.md`](agent-trends.md) | yes, installed by a home apply; `not-found` until one runs | — (the page is a file; serving it is a manual `tailscale serve`) | `systemctl --user list-timers 'agent-trends*'` |
| `agent-label.timer` → `.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_56-enable-agent-label.sh.tmpl` — **repo-owned**; see [`agent-label.md`](agent-label.md) | yes, installed by a home apply; `not-found` until one runs | — | `systemctl --user list-timers 'agent-label*'` |
| `agent-propose-{daily,weekly,monthly}.timer` → `agent-propose@.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_57-enable-agent-propose.sh.tmpl` — **repo-owned**; see [`agent-propose.md`](agent-propose.md) | yes, installed by a home apply; `not-found` until one runs | — | `systemctl --user list-timers 'agent-propose-*'` |
| `merge-captain.timer` → `.service`, `agent-eval-collect.timer` → `.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_58-enable-agent-delivery.sh.tmpl` — **repo-owned**; see [`merge-captain.md`](merge-captain.md) | yes, installed by a home apply; `not-found` until one runs | — | `systemctl --user list-timers 'merge-captain*' 'agent-eval-collect*'` |
| `session-archive-{backup,check}.timer` → `.service` | user | `home/dot_config/systemd/user/` — **repo-owned units, enabled by hand per machine** with `session-archive enable`; see [`session-archive.md`](session-archive.md) | no, until a machine is set up | nothing — outbound HTTPS to the archive server | `session-archive` |
| `devbox-reboot-guard.timer` → `.service` | system | `scripts/provision-auto-maintenance.sh` (root step) — **repo-owned**; see [`provisioning.md`](provisioning.md#automatic-updates-and-reboots) | yes, once the script has run | — | `systemctl list-timers devbox-reboot-guard.timer` |
| `devbox-health-boot.timer` → `.service` | user | `home/dot_config/systemd/user/`, enabled by `run_onchange_58-enable-devbox-health-boot.sh.tmpl` — **repo-owned** | yes, installed by a home apply; fires only at the next boot | — | `systemctl --user status devbox-health-boot.service` |
| `claude-remote-control.service` | user | `home/dot_config/systemd/user/` — **repo-owned unit, enabled by hand per machine** | yes on `devbox`; elsewhere only after the steps under tier 2 | nothing — outbound HTTPS to Anthropic | `systemctl --user status claude-remote-control` |
| `atop.service`, `atopacct.service`, `atop-rotate.timer` | system | `scripts/provision-monitoring.sh` (root step) | yes | — | `atop -r /var/log/atop/atop_$(date +%Y%m%d)` |
| `user@1000.service` + linger | system/user | `scripts/provision-persistence.sh` (root step) | `Linger=yes` | — | `loginctl show-user dev-admin -p Linger` |

`Owned by` and `Enabled` answer different questions and can disagree. `Owned
by` is a property of the repo and stays true wherever you read this. `Enabled`
is a property of *this box* — unit state plus the presence of a `wants`
symlink, which is what was actually verified — so a repo-owned unit that no
apply has installed here reads `no`. Read a `no` as "not converged yet", not as
"lost". Neither column is evidence of surviving a reboot on its own —
enablement is a claim about intent, not about what a boot actually does.

That claim has since been tested rather than assumed. On 2026-09-03 this box
was rebooted deliberately, and everything `devbox-health` covers came back with
no intervention: the tailnet daemon and its SSH server, linger, both user units
it checks (`t3code.service` and `t3-session-expiry.timer`), the loopback
listener, the Serve mapping, and a real request to the HTTPS endpoint. Reboot
survival is therefore observed here, not inferred. Re-check it with
`devbox-health` after any future boot rather than trusting this paragraph — it
is a record of one boot, not a guarantee about the next.

Everything else in `systemctl list-units` is stock Ubuntu (journald, resolved,
logind, udev, cron, rsyslog, oomd, qemu-guest-agent, unattended-upgrades).
`t3-session-expiry.timer`, the four `agent-audit-*.timer`s,
`agent-metrics-collect.timer`, `claude-usage.timer`, the six `agent-report-*.timer`s, `agent-notify.timer`,
`agent-notify-digest.timer`, `agent-trends.timer`, `agent-label.timer`, the three `agent-propose-*.timer`s, `merge-captain.timer` and
`agent-eval-collect.timer` are the
only timers this repo owns. The report, notify, digest, trends and
propose timers run only on the host `agentMetricsReporter` names. Baseline for the
user manager is `launchpadlib-cache-clean.timer` and for the system manager is
apt/fwupd/logrotate housekeeping; a timer outside those and the repo-owned ones
is new.

## Three tiers of recoverability

"Managed by this repo" is not one thing, and the distinction is what this
document exists to preserve. Sorted by how much a rebuild gets for free:

**1. `chezmoi apply` recreates it.** `t3-session-expiry.timer` and its service
(and likewise the `agent-audit`, `agent-metrics`, `agent-report`, `agent-notify`,
`agent-trends`, `agent-label`, `agent-propose`, `merge-captain` and `agent-eval-collect` timers),
whose units are repo-owned and whose trigger enables them on a normal home
apply (the reporting ones only on the host `agentMetricsReporter` names) — which is why a box that reads them as `not-found` is still fully
recoverable: one apply is the whole remedy. And
`docker`/`containerd`, but only on a machine that answered `installDevTooling`.
Nothing else on the list.

**2. The repo can rebuild it, but you have to ask.** `tailscaled` and linger
are both `sudo scripts/provision-*.sh` steps. They are deliberately not
`run_` scripts — apt and `tailscale up` need root, and `chezmoi apply` runs
unattended in CI and first-boot bootstrap where a sudo prompt would hang it
(see [`provisioning.md`](provisioning.md#tailnet-access)). `chezmoi status`
will never tell you these are missing, so a rebuild that stops at `apply` is a
box with no tailnet.

`claude-remote-control.service` is also here. It lets the signed-in Claude
account start sessions in `~/projects` from claude.ai, Claude Duet or a phone,
with this user's full access, so no script enables it: each machine is a
separate decision. Its settings file starts sessions in auto mode, where a
classifier approves or blocks each action in place of a prompt, and locks no
mode out: bypass, which checks nothing, can be chosen remotely per session. Sign in with `claude`, accept trust for `~/projects`, run
`claude remote-control` there once to answer its first-run question, then
`systemctl --user enable --now claude-remote-control`. An apply that changes
the unit or its settings file needs a `daemon-reload` and a restart by hand,
because a restart ends the sessions it is running. To withdraw access:
`systemctl --user disable --now claude-remote-control`.

**3. Nothing in the repo recreates it.** Two services and one pile of state:

- **`t3code.service`** is written by `npx t3@latest service install`; the repo
  manages only `10-provider-path.conf` as a drop-in, detailed in
  [`t3code.md`](t3code.md#path). There is no `t3` binary on `PATH`; the runtime is vendored under
  `~/.t3/runtime/versions/<version>` and updates itself in place, so the active
  version moves with no repo action and nothing here pins it. Read it from
  `~/.t3/runtime` rather than from this page.
  That self-update is a known way to lose the service: an update stops the
  unit to swap versions, and a failed activation has been observed rolling the
  active version back while leaving the unit stopped. `Restart=always` does not
  cover it, because systemd does not restart a unit that was deliberately
  stopped — so the failure is silent and lasts until someone reaches for the
  harness. A deliberate `npx t3@latest service install` recovered the same
  version that had failed unattended. `devbox-health` is what surfaces it.
  [`t3code.md`](t3code.md) is the owner's manual — this document
  only claims the daemon exists and how to tell if it is up.
- **The `no-mistakes` unit** is written by `no-mistakes daemon start`. The
  *binary* is repo-owned (the `agentClis` table in `home/.chezmoidata.yaml`,
  installed by `run_onchange_43-install-agent-clis.sh.tmpl`), so a rebuild
  gets the CLI and no daemon. That split is deliberate upstream of us —
  consistent with `no-mistakes init` gating a repo rather than a machine — it
  just means the daemon is one more thing to start by hand.
- **The tailnet node's identity and authorisation**, in root-only
  `/var/lib/tailscale/tailscaled.state`. `provision-tailscale.sh` *joins* a
  machine to the tailnet; it cannot restore an existing node. Rebuilding means
  a fresh auth and a new node, with the old one left to be removed from the
  admin console. The Tailscale Serve mapping lives in that same state file, and
  the MagicDNS and HTTPS-certificate toggles the setup depends on are
  tailnet-wide admin-console settings that no repo can hold.

## Tailscale — the only way in that isn't the LAN

`tailscaled` is the load-bearing one. It provides Tailscale SSH (`RunSSH` is
true in its prefs, which is what `provision-tailscale.sh` converges), and its
Serve listener on `:443` is the sole path to the code server —
[`t3code.md`](t3code.md#where-it-fits) lays out that stack.

`tailscale serve status` shows a single `/ proxy http://127.0.0.1:3773` and no
Funnel, so nothing here is published to the public internet. That config is
stored in `tailscaled.state` rather than a config file, and it demonstrably
survives a daemon restart: Tailscale auto-updates itself
(`AutoUpdate.Apply` is true), restarted the daemon on 2026-08-29 when it
upgraded to 1.102.3, and came back with Serve intact.

If `tailscaled` dies, every remote path except plain SSH from the LAN goes with
it. That fallback exists and is worth knowing about before you need it: `sshd`
listens on all interfaces and no host firewall is enabled. Key-only auth
(`PasswordAuthentication no`) is what makes that acceptable rather than
alarming — it is the only thing standing there, so treat it as load-bearing
rather than as defence in depth.

The peer-API ports (`44334` and `55615` at the time of writing) are assigned
per daemon start. Do not treat those numbers as stable or firewall them by
value.

## t3code — the code server behind Serve

A `Type=simple` user unit with `Restart=always`, `RestartSec=5` and a
five-restarts-per-300s ceiling, so a crash loop stops rather than spinning. Tailscale
Serve reaches it over loopback, which means a t3code outage and a Tailscale
outage look identical from a browser and are told apart by `curl` on the box:

```bash
curl -sf -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3773/   # want 200
```

Two operational properties are not visible from the unit's `active (running)`
line:

- **Application output does not reach the journal.** Both `StandardOutput` and
  `StandardError` are `append:` to `~/.t3/userdata/logs/boot-service.log`, so
  `journalctl --user -u t3code` shows lifecycle lines and nothing else — read
  that file, not the journal, when the unit reads healthy and the server does
  not answer. Its rotation, and the rest of the `~/.t3` layout, are in
  [`t3code.md`](t3code.md#state-on-disk).
- **`ExecStart` names a versioned path** — T3's self-contained binary under
  `~/.t3/runtime/versions/<version>` — so T3 rewrites the unit on every version
  switch and a Node upgrade does not touch it. Repairing a unit that points at
  the wrong version is in [`t3code.md`](t3code.md#operating-notes).

## no-mistakes daemon — background half of the ship pipeline

Backs the `/no-mistakes` pipeline's out-of-band work (PR babysitting and
similar) between invocations. State is a SQLite database at
`~/.no-mistakes/state.sqlite`; the control channel is a unix socket, so this
daemon opens no port at all. It forks a `daemon log-sink` child — two processes
in `ps` is normal, not a duplicate.

The unit name carries a hash of `--root`, so each root gets its own unit. One
root, one unit, today. If you ever see two `no-mistakes-daemon-*` units, the
second one has a different root and is almost certainly unintended.

The version this box should run is declared in `.chezmoidata.yaml`, and
`run_onchange_43` compares installed against declared rather than merely
checking the binary exists — the presence check it replaced meant no tool ever
advanced once installed. The script re-runs when its rendered contents change,
so bumping a declared version is what triggers an upgrade; leaving the
declaration alone changes nothing on the next apply. `no-mistakes daemon
status` prints the available upgrade alongside the running state, which stays
the honest health check for what upstream has moved on to.

## The interactive layer

`Linger=yes` for `dev-admin` is what allows any of the user units above — and
the tmux server — to exist with zero logins. It is set once per machine by
`sudo scripts/provision-persistence.sh`. If `loginctl show-user dev-admin -p
Linger` ever reports `no`, both user services are already gone and so is every
detached tmux session; that is a single-cause outage worth checking first.
[`persistence.md`](persistence.md) covers the model in full.

## Long-lived processes that are not services

These show up in `ps` next to the real daemons and get mistaken for them.
Classifying them fast is most of the value of this section.

- **VS Code Remote-SSH servers** — `~/.vscode-server/code-<hash> … agent
  host`, each on its own loopback port assigned at start. Started by a
  Remote-SSH connection and deliberately outliving it, so expect *several* at
  once: there is one `code-<hash>` per client build that has ever connected,
  and a client upgrade adds a new one beside the old rather than replacing it.
  Neither the count nor the ports are fixed — map a mystery loopback listener
  back to one with `ss -tlnp`, whose process name is the truncated hash. No
  unit, no restart policy. Killing one is safe and costs the next connection a
  reconnect.
- **`sshd` holding `127.0.0.1:4713`** — a reverse-forwarded PulseAudio port
  from a client whose `~/.ssh/config` still carries the retired microphone
  forward (see [`voice-mode-ssh.md`](voice-mode-ssh.md)). In `ss -tlnp` it
  reads like a resident audio daemon. It is not one, nothing on this box
  listens for it any more, and the fix is on the client, not here.
- **`/tmp/tmp.<random>` sandbox homes, with nothing running in them** —
  residue from a leak that is closed. Each one is a *whole* applied HOME, not a
  stray file: `tests/smoke.sh` applies chezmoi into a throwaway home, so the
  tree holds the full dotfiles set plus everything an apply installs beneath
  it. Identify them by the applied dotfiles themselves, which every run leaves
  — `ls -d /tmp/tmp.*/.bashrc` — and *not* by the installed subdirectories
  under them, which differ by how old the run is: `.no-mistakes/` exists only
  in runs newer than that installer, so keying on it silently skips every
  older sandbox. Size the set with `du -csh $(ls -d /tmp/tmp.*/.bashrc | xargs
  -n1 dirname) | tail -1`; measure rather than trust a figure here, because
  the number moves with every run. The snapshot when this was written was 34
  homes totalling 7.7 GB, in two size classes: most are 100–200 MB, and a
  couple are ~1.7 GB each. That shape is the point — the tail is where the
  space is, so a cleanup can be worth it even when the count looks small. The
  parent temp root, not any subdirectory of it, is the thing to delete.

  The leak: the vendor installer that `run_onchange_43` pipes to `sh` starts a
  daemon under whatever HOME it installed into, and that daemon used to survive
  the run, orphaned to PID 1 under no unit. `tests/lib.sh`, which the smoke
  test sources, now roots every temp path under one per-run directory, traps
  `EXIT` plus `INT`/`TERM`/`HUP`, and on teardown sends `TERM` then `KILL` to
  every process whose argv mentions that root before unlinking the tree. CI
  re-checks the outcome: the smoke step fails the job if any `no-mistakes
  daemon` process survives it. What is left on the box predates that teardown,
  and no process is attached to any of it.

  Deleting a root is safe because the whole thing is a throwaway home that
  nothing references — not because it is empty. Do delete rather than leave
  them: an apply decrypts `encrypted_` sources, so each sandbox contains the
  plaintext products of the repo's encrypted files. The sandbox root is `0700`,
  so no other user can traverse into one and this is cleanup hygiene rather
  than an exposure — but plaintext with no owner and no expiry is not something
  to leave sitting in `/tmp` indefinitely.

  A run killed with `SIGKILL` can still leave one, since no trap catches that
  signal — if you do find a live daemon under a temp root, kill it by PID,
  because nothing restarts it and its SQLite database sits in a directory that
  will vanish under it at the next `/tmp` sweep.
- **Headless Chrome trees under `~/.cache/ms-playwright-mcp`** — spawned by the
  Playwright MCP server inside a Claude Code session and reaped with it. Several
  hundred MB resident each; they are agent state, not infrastructure.

## One sweep

`devbox-health` answers the yes/no question — is everything that should be
running actually running — and exits non-zero when it is not, so it works at a
prompt and in a conditional:

```bash
devbox-health
```

It checks the tailnet daemon and its SSH server, linger, the user units, SSH
at boot, the loopback listener, and a real request to the MagicDNS endpoint,
which it derives rather than hardcodes. Checking the loopback port separately
from the URL is deliberate — a dead server and a dead tunnel look identical
from a browser, and only the pair tells them apart. The port defaults to the
harness's `3773`; `DEVBOX_HEALTH_PORT` overrides it. An IPv4 or dual-stack
listener on every interface passes too, since it answers on loopback.

It reports three outcomes, not two. `skip` is genuine absence: a machine
without a unit is not failing it. `UNKN` is a check it could not run at all —
no `python3` to read the tailnet JSON, no reachable `systemctl --user` bus, or
a tool that answered with nothing — and it exits non-zero, because a check
that never ran must not read as one that passed. That distinction is the point
under `cron` or a system unit, where there is no user bus: without it a dead
`t3-session-expiry.timer` would report as merely not installed.

Reach for the commands below when it reports a failure and you want the
detail behind it:

```bash
loginctl show-user dev-admin -p Linger
systemctl --user list-units --type=service --state=running
systemctl status tailscaled ssh.socket docker --no-pager
tailscale status && tailscale serve status
curl -sf -o /dev/null -w 't3code %{http_code}\n' http://127.0.0.1:3773/
no-mistakes daemon status
ss -tlnp
```

`ss -tlnp` is last on purpose: it is the check that catches something listening
that no line of this document explains.
