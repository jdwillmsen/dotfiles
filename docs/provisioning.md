# Machine provisioning

`chezmoi apply` handles everything that can be installed as the logged-in user.
Anything needing root lives in `scripts/` and is run explicitly, once per
machine, so that `apply` never blocks on a sudo password — it runs unattended in
CI, devcontainers, and first-boot bootstrap.

## Swap and OOM handling

```bash
sudo scripts/provision-swap.sh
```

Idempotent; re-run it after a rebuild or a kernel upgrade. Environment
overrides: `SWAPFILE`, `SWAPFILE_SIZE`, `SWAPFILE_PRIORITY`, `ZRAM_ALGO`,
`ZRAM_PERCENT`, `ZRAM_PRIORITY`, `SWAPPINESS`, `VFS_CACHE_PRESSURE`.

What it sets up, and why it is shaped this way:

| Layer | Setting | Rationale |
|---|---|---|
| zram | zstd, 25% of RAM, priority 100 | Compressed RAM-backed swap. First tier because a swap-out is a RAM-to-RAM compress rather than disk I/O. |
| Swapfile | 16 GiB at `/swapfile`, priority 10 | Absorbs true overflow only, after zram is exhausted. Persisted in `/etc/fstab`. |
| Tuning | `vm.swappiness=60`, `vm.vfs_cache_pressure=50` | Swappiness is deliberately *high*. The usual "set it low" advice assumes a disk-backed tier; with zram in front, the kernel should reach for swap freely. Lower cache pressure keeps dentry/inode cache warm across large source trees. |
| OOM | `systemd-oomd` enabled | Pressure-based (PSI) kills, where a unit asks for them. The user's memory caps, which the kernel enforces, come from [`provision-persistence.sh`](#memory-containment). |

The non-obvious part is the kernel package. The `linux-image-virtual` flavour
that cloud images ship does not include the `zram` module, so `zram-tools`
fails to start with `modprobe: FATAL: Module zram not found`. The fix is
`linux-modules-extra-*`, which is versioned per kernel release — installing
only the running version means the next kernel upgrade silently drops zram
back to swapfile-only. The script installs the `linux-generic` meta-package,
which carries modules-extra forward across upgrades, plus the running kernel's
modules-extra so zram works before the reboot. There is no
`linux-modules-extra-virtual` meta-package to use instead.

This matters most on a machine running parallel agents across git worktrees:
each carries its own language servers, which are ideal swap candidates while
idle, and parallel builds spike hard but briefly. Without swap, any overshoot
became an abrupt OOM kill with no warning window.

## Session persistence

```bash
sudo scripts/provision-persistence.sh
```

Idempotent; re-run it any time, since it never restarts the running user manager.
Environment override: `TARGET_USER` (defaults to the user that invoked
`sudo`).

Enables `loginctl enable-linger` for the target user, so their systemd
instance — and anything running under it, a detached tmux server included —
survives the last SSH session closing rather than being torn down with it.
Without this, a devbox with no other persistence layers still loses
everything the moment nobody is logged in, even with tmux in front of it: a
detached tmux server has no active login session to hide behind. See
[`persistence.md`](persistence.md) for how this combines with tmux and
tmux-resurrect/continuum into the full model, and why each layer alone is
insufficient.

It also sets up the memory containment below.

## Memory containment

The goal when memory runs out: one agent or build dies, the box stays reachable,
and the user manager (T3 Code and every other agent) keeps running.

| Setting | On | Does |
|---|---|---|
| `MemoryMax=8G` (`4G` below 18.5 GiB of RAM), `MemorySwapMax=1G` | every `t3code-*.scope` | An agent that runs away, builds included, hits its own cap and the kernel kills inside it. |
| `MemoryMax=` 512 MiB under T3's `MemoryHigh`, `MemorySwapMax=4G` | `app-t3code.slice` | Bounds all agents together. |
| `MemoryMax=85%`, `MemorySwapMax=6G` | `user-<uid>.slice` | Backstop for shells and services outside the agents. |
| `ManagedOOMMemoryPressure=auto` | `user@<uid>.service` | Stops `systemd-oomd` choosing victims from the user manager, its own `init.scope` included. |
| `Restart=always` | `user@<uid>.service` | Brings the manager back if it dies anyway. Linger only starts it at boot. |

In 1e9 bytes, by VM size:

| VM | One agent | All agents | User cap | Left under the user cap | Left outside it |
|---|---|---|---|---|---|
| 16 GB | 4.3 | 9.8 | 14.3 | 4.5 | 2.5 |
| 20 GB | 8.6 | 14.1 | 17.9 | 3.8 | 3.2 |

The room under the user cap is for T3 Code (2.3 at its peak), the manager and
shells. The room outside it is for system services, compressed swap and the
kernel. The script writes the agent caps as fixed sizes taken from `MemTotal`,
so run it again after a VM resize. Raising what one agent may use does not raise
what all of them may use together: two agents cannot both reach 8 GiB on 20 GB.

A host whose shared agents cap would be under 4 GiB (RAM below 9 GiB) gets
no caps, only `Restart=always` and `ManagedOOMMemoryPressure=auto`, and loses any
cap file an earlier run wrote. devbox2 is one: with 1967 MB the agents cap would
be about 470 MiB, under the roughly 900 MB T3 Code already uses there. It has no
protection from a runaway agent beyond the manager restarting.

Why it is shaped this way:

- `systemd-oomd` kills nothing here. On systemd 255 its kill of a
  multi-threaded cgroup reports failure after killing it, so it moves on to the
  next candidate and can take them all.
- T3 Code throttles the agents slice with `MemoryHigh`. A slice throttled with
  its swap full stalls without ever reaching a kill, and T3 rewrites the value,
  so the cap goes on the parent slice just below it.
- The kernel kills the largest process, not the culprit. Without a cap per
  agent, a runaway made of many small processes takes its neighbours first.
- The 16 GiB swapfile stays. The swap caps bound what the user can put in it,
  and need no `swapoff` on a busy box.

A killed child stops its whole agent: T3 starts scopes with `OOMPolicy=stop`,
so the agent process, its MCP servers and every running command and background
task end. Files on disk stay.

A build that takes its agent over the cap is killed too: an `nx run-many` build
here reached about 6.6 GiB on 2026-12-24, which fits under 8 GiB but not under
4 GiB. Run a build that large in its own capped scope, ranked to die before any
agent, so that a runaway build never takes the agent with it:

```bash
systemd-run --user --scope -p MemoryMax=8G -p MemorySwapMax=2G -p OOMPolicy=stop \
  choom -n 900 -- <build command>
```

The score of 900 is 600 above an agent's, which outweighs any process an agent
can hold under its own cap.

Not covered:

- Containers and system services (`system.slice`) have no cap.
- When several agents together, none over its own cap, reach the shared cap, the
  kernel kills the largest process, which may belong to an innocent one.
- A large build in a plain login shell without that command, or a Docker build,
  is not contained and can take T3 Code down. In a plain shell it ranks below
  the agents, so the kernel kills agents first, then T3 Code.
- File-cache thrashing against a cap has not been tested.
- A renamed T3 Code slice or scope loses its cap. `devbox-health` reports it
  hourly. After first applying the hourly schedule, it starts at the next boot
  or with `systemctl --user restart devbox-health-boot.timer`.

### Applying to a running box

Run it when few agents are working. Nothing is restarted, but the caps reach
running agents at once, so one already over a cap is killed or starts swapping.
The byte limits below suit a 16 GB host. On 20 GB use 13000000000 for `$u` and
11500000000 for `$t`; the per-agent and swap limits stay the same. Where
`systemctl is-active systemd-oomd` says `inactive`, skip the `oomctl` steps.
The script overwrites any earlier `50-oom-recovery.conf`. On a host too small for
the caps, such as devbox2, skip the checks below: run the script and confirm it
says the caps were skipped.

Before (abort on any `OVER`):

```bash
u=/sys/fs/cgroup/user.slice/user-$(id -u).slice
t=$u/user@$(id -u).service/app.slice/app-t3code.slice
chk() { awk -v l="$2" -v n="$1" '$1=="anon"{print ($2<l?"ok   ":"OVER ") n, $2}' "$1/memory.stat"; }
chk "$u" 10000000000
chk "$t" 8000000000
for s in "$t"/app-t3code-agents.slice/*/*.scope; do chk "$s" 3000000000; done
cat $u/memory.swap.current   # under 5000000000
cat $t/memory.swap.current   # under 3000000000
for s in "$t"/app-t3code-agents.slice/*/*.scope; do cat $s/memory.swap.current; done  # each under 800000000
systemctl --user show t3code.service -p MainPID   # note it
```

Apply with `sudo scripts/provision-persistence.sh`. It ends by printing
`Restart=always`, `ManagedOOMMemoryPressure=auto`, the user slice's two limits
and the two agent caps.

Verify (abort and roll back on any miss):

```bash
cat $u/memory.max $u/memory.swap.max   # about 14.3e9 on 16 GB, 17.9e9 on 20 GB, then 6442450944
cat $t/memory.max $t/memory.swap.max   # about 9.8e9 on 16 GB, 14.1e9 on 20 GB, then 4294967296
for s in "$t"/app-t3code-agents.slice/*/*.scope; do cat $s/memory.max; done  # 4294967296 on 16 GB, 8589934592 on 20 GB
systemctl --user show t3code.service -p MainPID   # unchanged
devbox-health | grep -E 'agent|soft'   # all ok
oomctl                                 # lists nothing under user@<uid>.service
```

If `oomctl` still lists `user@<uid>.service`, run
`sudo systemctl try-restart systemd-oomd` and check again after a minute.

Proof, at a quiet time. The hog is several threaded processes, which is what
agents and builds look like, and only its own scope may die:

```bash
systemd-run --user --scope --unit=t3code-oomproof --slice=app-t3code-agents.slice -p OOMPolicy=stop \
  timeout 180 python3 -c 'import os, threading, time
for i in range(3):
    if os.fork() == 0:
        break
for i in range(8):
    threading.Thread(target=time.sleep, args=(600,), daemon=True).start()
k = []
while True:
    k.append(os.urandom(32 << 20)); time.sleep(0.2)'
journalctl --user -u t3code-oomproof.scope -n 10
```

Expected within about a minute: the log says a process of
`t3code-oomproof.scope` was killed by the OOM killer and the unit failed with
result `oom-kill`, every other agent is still listed by
`systemctl --user list-units 't3code-*'`, and T3's `MainPID` is unchanged. Abort
from a second shell with `systemctl --user kill -s KILL t3code-oomproof.scope`.
Before a second run, clear the failed unit with
`systemctl --user reset-failed t3code-oomproof.scope`. The kernel's own kill
report needs `sudo journalctl -k`.

### Rolling back

These steps remove the caps, so they kill nothing. Reverting and rerunning an
older script instead lowers them under running work: a build above the old agent
cap is killed, and a user slice above its old limit is squeezed. Before that,
stop the agents, or run the checks under "Before" against the older limits.

```bash
uid=$(id -u)
printf '[Service]\nRestart=always\n' |  # keeps the manager coming back
  sudo tee /etc/systemd/system/user@$uid.service.d/50-oom-recovery.conf >/dev/null
sudo rm /etc/systemd/system/user-$uid.slice.d/50-oom-containment.conf \
  /etc/systemd/user/app-t3code.slice.d/50-oom-containment.conf \
  '/etc/systemd/user/t3code-.scope.d/50-oom-containment.conf'
sudo systemctl daemon-reload && systemctl --user daemon-reload
u=/sys/fs/cgroup/user.slice/user-$uid.slice
t=$u/user@$uid.service/app.slice/app-t3code.slice
grep . $u/memory.{,swap.}max $t/memory.{,swap.}max $t/app-t3code-agents.slice/*/*.scope/memory.{,swap.}max  # all max
systemctl show user@$uid.service -p Restart -p ManagedOOMMemoryPressure  # always, kill
oomctl
```

This puts back the distribution's setting: `systemd-oomd` watches all of
`user@<uid>.service` again and kills from it above 50% pressure, which is how
the manager died before. `oomctl` should list it; if it does not, run
`sudo systemctl try-restart systemd-oomd`. No reboot is needed and linger stays.

## Workload monitoring

```bash
sudo scripts/provision-monitoring.sh
```

Two tools, split by when you need the answer:

| Tool | Installed by | Answers |
|---|---|---|
| `btop` | `chezmoi apply` (CLI tool table, every platform) | What is loading the box *right now* — CPU, memory, per-disk I/O, per-process detail |
| `atop` | this script (root, Linux only) | What was loading it *at 01:55 last night* |

The recorded half exists because the failures worth diagnosing are rarely
on screen when they happen. A T3 Code client showing "reconnecting" was traced
to multi-second disk stalls on this box's virtual disk: T3 Code writes SQLite
synchronously, so a slow write freezes the whole server, WebSocket included.
Live tools showed only the aftermath.

atop logs to `/var/log/atop` every 60 seconds instead of the package's 600,
and keeps 14 days. A ten-minute average hides a stall of a few seconds; a
one-minute one still dilutes it but leaves the process responsible visible.
`atopacct` is enabled too, so processes that start and exit between samples
are still recorded. Environment overrides: `ATOP_INTERVAL`,
`ATOP_GENERATIONS`, `ATOP_LOGPATH`. The first two must be positive whole
numbers of at most nine digits — atop reads a zero interval as "sample only
on demand" — and the log path an absolute one of letters, digits, `.`, `_`,
`-` and `/`, because a shell and systemd both parse the file and would
disagree on anything else. A bad value stops the run before anything is
installed or written. The config always lands at `/etc/default/atop`, the one
path every atop consumer reads.

Replaying a window:

```bash
atop -r /var/log/atop/atop_20261003 -b 01:50   # then t / T to step samples
atop -r /var/log/atop/atop_20261003 -b 01:50 -d   # disk view: which process wrote
```

`/proc/pressure/io` is the quickest live yes/no on whether the disk is the
bottleneck: a `full` average in the tens of percent means tasks are stalled
waiting on I/O for that share of the time.

## Automatic updates and reboots

```bash
sudo scripts/provision-auto-maintenance.sh
```

unattended-upgrades ships enabled but installs only `-security`, and never
reboots, so a patched kernel waited until someone noticed the login banner —
over a week, the first time it was checked. This script closes both gaps.

| Piece | What it does |
|---|---|
| `/etc/apt/apt.conf.d/52devbox-unattended` | Appends `${distro_codename}-updates` to the allowed origins, so every stable update installs daily. Sets `Automatic-Reboot "false"`: the reboot is the guard's call. A drop-in, because editing the shipped conffile turns each package upgrade into a conffile prompt. |
| `devbox-reboot-guard.timer` (system) | Hourly at :30 from 08:00 to 12:00 UTC, the owner's quiet stretch. No `Persistent=`, so a run missed while the box was off never fires at boot, mid-day. |
| `/usr/local/sbin/devbox-reboot-guard` | Reboots only when `/var/run/reboot-required` exists **and** no apt/dpkg is running, no agent transcript (`~/.claude/projects`, `~/.codex/sessions`, `~/.local/share/opencode`) changed in the last `IDLE_MINUTES`, and no terminal the user owns (SSH login or tmux pane) took keyboard input in that time — tty atime, the same signal `w` shows as IDLE. A tmux client left attached overnight does not block; that is how the box is usually left. |
| `devbox-health-boot.timer` (user, via `chezmoi apply`) | Five minutes after the user manager starts — at boot, with linger — and hourly after that, runs `devbox-health` and keeps any failing lines in `~/.local/state/devbox-health.fail`. |
| `maintenance_notice` (login shell) | Prints the guard's notice once a reboot has been deferred for `ESCALATE_DAYS` within one boot — only while `/var/run/reboot-required` still exists, so a manual reboot silences it — and the health marker until a healthy run clears it. Silent otherwise. |

Transcript mtimes are the activity signal because they cover every way an
agent runs here, including T3 Code sessions driven from a phone with no
terminal attached. tmux-resurrect restores panes after the reboot, but not the
processes in them, which is why idleness gates the reboot rather than a clock.

Overrides, all baked into the units at provision time: `MAINT_USER` (defaults
to `SUDO_USER`; root is refused), `IDLE_MINUTES` (60), `ESCALATE_DAYS` (7),
`REBOOT_WINDOW` (`08..12`, UTC hours). Re-run the script after editing
`scripts/devbox-reboot-guard`; the installed copy does not track the repo.

```bash
sudo MAINT_USER=$USER /usr/local/sbin/devbox-reboot-guard --dry-run   # what it would do now
cat /var/lib/devbox-maintenance/state.json                         # last decision and why
systemctl list-timers devbox-reboot-guard.timer
journalctl -u devbox-reboot-guard.service -n 20
```

## Tailnet access

A first run on an unauthenticated node prints a one-time login URL — an
authorization credential, since whoever opens it attaches this node to a
tailnet. Run it in your own terminal, not an agent's shell tool, which would
persist that URL in a transcript and its logs.

```bash
sudo scripts/provision-tailscale.sh
```

Idempotent; re-run it any time. Environment overrides: `TS_HOSTNAME` (defaults
to `devbox`), plus `OS_RELEASE`, `KEYRING`, `SOURCES` and `BASE_URL`, which
exist so the script's real behaviour can be exercised against stubs without
root.

Installs Tailscale from the vendor apt repo, enables `tailscaled`, and joins
the tailnet as `devbox` with Tailscale SSH on. This is the reach layer for
[`t3code.md`](t3code.md) — an agent harness server that a phone drives over the
tailnet — and it deliberately opens no router port and adds no LAN-facing
bind.

Two things here are less obvious than they look. The re-run check is
capability-based rather than liveness-based: `tailscale status` succeeding only
proves the node is authenticated, not that it carries the pinned hostname and
has SSH enabled, so the script compares the reported MagicDNS name and the
`RunSSH` pref against what it wants and re-runs `tailscale up` with the full
flag set whenever either has drifted. Skipping on liveness alone would leave a
node joined under an inferred hostname — which moves the HTTPS URL out from
under every paired device — and without the SSH break-glass that re-pairing
depends on once a T3 Code session hits its hard 30-day TTL.

The keyring and sources list are also published by atomic rename rather than
streamed into place. `curl >dest` truncates the destination before the body
arrives, so an interrupted transfer would leave partial bytes that still
satisfy the "already present" guard, and apt would then fail GPG verification
on every later run until someone deleted the file by hand.

## LAN name resolution

```bash
sudo scripts/provision-lan-dns.sh
```

Idempotent; re-run it any time. Environment overrides: `RESOLVER` (defaults to
`192.168.1.199`), `DOMAIN` and `DROPIN`.

Writes a `systemd-resolved` drop-in that routes `jdwlabs.com` to the dnsmasq
resolver on the HAProxy VM, then verifies `cluster.jdwlabs.com` actually
resolves there. Without it the box gets the public answer for that name, which
is the WAN address — and the Kubernetes apiserver port is not forwarded there,
so a LAN machine resolving publicly has no path to the cluster at all. The
gateway's admin UI has no per-name override page, which is why this is a
resolver setting per machine rather than one router change.

The drop-in uses a routing domain (`Domains=~jdwlabs.com`) instead of replacing
the machine's default nameservers. That is the whole safety argument: if the
resolver on the HAProxy VM goes down, only `jdwlabs.com` stops resolving, and
every other name resolves exactly as before.

The block deliberately has no gateway fallback. `systemd-resolved` stays on
whichever server last answered, so a fallback turns one blip on the HAProxy VM
into a permanent switch to the public WAN answer — and the gateway's NAT
loopback rewrites every hairpinned connection to the same source address and
port, so it drops nearly all of them for about 30 seconds after each one.
Losing the VM loses the cluster and every ingress on the LAN regardless of
which address the name resolves to. A machine provisioned while the fallback
existed keeps it until the script is re-run, which rewrites the drop-in.

The script verifies with `resolvectl query` rather than trusting the file it
just wrote — a correct drop-in still loses to a VPN client rewriting
`resolv.conf` or a stale stub, and the file alone cannot tell you which
resolver won.

## User-level toolchain

These run as part of `chezmoi apply` and need no root:

| Script | Installs |
|---|---|
| `run_before_29-install-claude-code.sh` | Claude Code's native build, the only install that updates itself (migrates a winget/brew/npm install with `claude install`); on Windows also moves `~/.local/bin` to the front of the user PATH. Runs every apply so a failed first install is retried |
| `run_once_42-install-cli-tools.sh` | ripgrep, delta, fd, eza, zoxide, starship, fzf, direnv, nvim, btop, sox (Claude Code voice mode's recorder, useful only on a host that has a microphone of its own), cmake, bubblewrap (Codex sandbox), xvfb, x11vnc, novnc (agent-browser's display stack, on apt hosts) |
| `run_onchange_43-install-agent-clis.sh.tmpl` | the CLIs the agent skills drive — version-pinned, see below |
| `run_once_45-install-python-tools.sh` | uv, pipx |
| `run_once_46-install-cloud-clis.sh` | terraform (kept at or above a minimum version), aws, gcloud, az |
| `run_once_47-install-go.sh` | Go toolchain |
| `run_once_49-install-dev-tools.sh.tmpl` | docker, node/pnpm, rust, helm, gh, kubectl, talosctl, sops, age, Java — opt-in only |

A `gaming` machine runs only `42` from this table (plus `44` the Nerd Font): `43`, `45`, `46`, `47` and `49` are ignored for that role in
`home/.chezmoiignore`, by script *target* name (`47-install-go.sh`), which is
what chezmoi matches ignore patterns against. Without `47` there is no Go, so
the statusline build is ignored too and Claude Code keeps its default
statusline.

Since the `xvfb`, `x11vnc` and `novnc` rows are apt-only, every apt host
with passwordless sudo now gets agent-browser's display stack (`novnc` pulls
in `websockify`); a host without apt or passwordless sudo skips it.

`42` is table-driven across brew, winget, scoop, apt, and cargo, in that order —
prebuilt-binary managers first, cargo last because it compiles from source. The
apt branch is used only when `sudo -n` succeeds, so a machine without
passwordless sudo falls through to the next manager rather than hanging the
apply on a password prompt. Where a Debian package installs a tool under a
different binary name than upstream (`fd-find` ships `fdfind`), the table
carries a `pkg>binary` override and the script symlinks the expected name into
`~/.local/bin`; without that, every apply would see the tool as missing and
reinstall it.

ripgrep sits in that table rather than in a script of its own because as its
own script it knew only brew/winget/scoop/cargo, so an apt-only machine got
`ripgrep requires brew, winget, scoop, or cargo`. The cargo branch installs `--locked`: without it cargo re-resolves every
transitive dependency to its newest semver-compatible release, so a crate the
tool never pinned can break a build that succeeds from the tool's own lockfile.
That is exactly how eza failed to compile `palette` on a toolchain where
`--locked` built the same version fine.

`45` and `46` follow the same no-root rule. uv installs to `~/.local/bin` with
`INSTALLER_NO_MODIFY_PATH=1`, since the shell rc files are chezmoi-managed and
must not be edited by a vendor installer. pipx installs *through* uv: recent
distros mark the system interpreter externally-managed (PEP 668) and refuse
`pip install --user`. The cloud CLIs unpack under `~/.local/opt` with entry
points symlinked into `~/.local/bin`, deliberately avoiding the vendor
installers that would register root-owned apt repositories and signing keys.
`az` is a Python application, so it installs as a uv tool.

Terraform is the one cloud CLI held to a version. The jdwlabs infrastructure
tree declares a `required_version`, and a binary below it fails `terraform init`
outright — which is how a devbox that had terraform "installed" could not plan
during an outage. `46` therefore carries `TERRAFORM_MIN_VERSION` and compares
it, component by component, against what `terraform version` reports: at or
above it the script skips, below it (or unreadable) it upgrades. On Linux that
means downloading the newest release — or `TERRAFORM_FALLBACK_VERSION` when the
release index is unreachable — and replacing `~/.local/bin/terraform` only
after the checksum matches, so a failed or unverifiable upgrade leaves the old
binary working. Under brew, winget or scoop the manager owns the binary, so the
script runs that manager's upgrade — or its install, when the old binary is one
the manager never installed and so will not upgrade — and then re-reads the
version; a package that is itself older than the minimum is reported rather
than passed off as upgraded.

Raising the minimum is a one-line edit, and the edit is also what delivers it:
a `run_once_` script is keyed on its content, so changing the constant makes the
next `chezmoi apply` run `46` again on every machine that already recorded it.
Keep the fallback at or above the minimum — a test enforces it — or an offline
machine would upgrade to a version the next run rejects.

`47` exists because the statusline is a Go binary built from
`scripts/claude-status` during an apply: without a toolchain that build is
skipped and Claude Code silently falls back to its default statusline, so Go is
a dependency of this repo rather than a preference. It comes from the upstream
tarball, not a distro package — `go.mod` pins a toolchain that distro packages
trail by a release or more, which would fail the build rather than skip it. The
build script runs in its own process, so it prepends `~/.local/bin` to `PATH`
before probing for `go`; without that it cannot see a toolchain the same apply
just installed.

## Dev tooling catalog

`49` is the layer above `42`: the tooling a machine needs to build and operate
things — Docker, Node via nvm with pnpm through corepack, Rust via rustup, helm,
gh, kubectl, talosctl, sops, age and a JDK. It exists because provisioning a dev
VM otherwise meant installing eleven tools by hand over SSH, one at a time.

It is **opt-in**, gated on an `installDevTooling` prompt answered at `chezmoi
init` time. A personal laptop has no business growing a Docker daemon and a
kubectl because it applied dotfiles. `.chezmoiignore` lists `49` unless the
prompt was answered true, and the script is also a template
(`run_once_49-install-dev-tools.sh.tmpl`) whose first lines are
`{{ if not .installDevTooling }}exit 0{{ end }}`. The ignore rule keeps a
skipped run out of chezmoi's run-once bookkeeping, so opting in later still
installs; the guard covers running the rendered script by hand.

Ignore entries name a script by its *target* name (`49-install-dev-tools.sh`,
not the `run_once_` source name); a source name matches nothing.

That template guard reads the value with `get` rather than a bare
`.installDevTooling`, because a machine initialised before the prompt existed
has no such key in its persisted config — a direct reference is a hard
template error there, which would break every apply on every older machine
instead of leaving the catalog off. Answering the prompt on an existing
machine means re-running `chezmoi init`.

Like `42` it is a table, but each row also carries an install *kind*, because
these tools do not share one distribution channel:

| Kind | Used by | Why |
|---|---|---|
| `apt` | age, Java | The distro package is current enough and needs no new trust root. |
| `apt-repo` | gh, kubectl | Vendor ships a signed apt repo and the distro package trails it by releases. The key lands in `/etc/apt/keyrings` and the source is pinned to it with `signed-by=`, so no other key on the machine can sign for that repo. |
| `script` | docker, node (nvm), rust (rustup), helm | Vendor publishes only a curl-pipe installer. |
| `binary` | talosctl, sops | A bare release asset, with no packaged repo at all. |

A kind may carry a `+root` suffix (docker, helm) for an installer that elevates
internally, so that fact lives in the row rather than as a tool name hardcoded
in the dispatcher. Everything needing root still goes through `sudo -n` and
skips rather than prompting, so an apply on a machine without passwordless sudo
degrades to a list of skips instead of hanging.

`binary` rows are pinned to a version and verified against the vendor's own
checksum file, refusing anything unverifiable — a release asset has no signed
repository behind it, and talosctl in particular has to match the cluster it
talks to rather than track latest. Go is deliberately *not* in this table: `47`
already owns it from the upstream tarball, and an `apt` row would quietly
reintroduce the older distro toolchain that `go.mod` outruns.

`46` is skipped on ephemeral machines (see `home/.chezmoiignore`), and both `46`
and `47` are skipped whenever `CI` is set. The ephemeral rule covers machines
initialised with that role; the `CI` rule catches the smoke test, which
deliberately applies with a real machine role into a throwaway `HOME`. The
gcloud tarball alone is a few hundred megabytes, so without it every CI run
would pay for that download. `47` is otherwise enabled for ephemeral machines,
which still render a statusline.

The `CI` skip is an ignore rule rather than only the runtime `[ -z "${CI:-}" ]`
guard the scripts still carry, because chezmoi records a `run_once_` script as
executed whenever it exits 0 — including the exit that reports "skipping". A
machine that ever applied with `CI` set would then never install those tools
again. An ignored script leaves no such state behind. `49` is ignored under `CI`
on the same grounds — a Docker daemon and a cluster CLI are dead weight in a CI
container. The runtime guards remain
for anyone running a script directly.

### Node on PATH without nvm's aliases

nvm's `default` alias is `lts/*`, and nvm rewrites its `lts/*` aliases to the
newest upstream release whenever it fetches the remote list (`nvm ls-remote`,
`nvm install`). From then until that exact release is installed, `default`
resolves to `N/A`, sourcing `nvm.sh` falls back to `system`, and no shell has
`node` or `npx`. Agent sessions inherit the PATH of the shell that launched
them, so every npx-launched MCP server (Playwright's, for one) fails with
`Executable not found in $PATH: npx` — the symptom shows up there, not in the
shell.

`node-fallback.sh`, which bashrc and zshrc source right after nvm, therefore
prepends the bin directory of the newest *installed* node, but only when nvm
left no `npx` on PATH. The guard is `npx`, not `node`: Ubuntu's `nodejs`
package installs `/usr/bin/node` without npm, which is exactly what this box
had, so a `node` on PATH does not mean npx resolves. It must run after nvm
rather than before: nvm keeps any nvm node it finds already on PATH and reads
its `default` alias only when there is none, so an earlier prepend would
override an explicit `nvm alias default`.
Running after, a resolvable default always wins. To bring the alias itself back
in line, run `nvm install --lts`.

Only shells that source the rc files get this: interactive bash (tmux panes,
SSH logins) and zsh. `bash -c` and other non-interactive children inherit it.
A process started with a scrubbed environment (`env -i`, a systemd unit) does
not; those name their PATH explicitly, as the t3code drop-in does.

## Agent CLI versions

`43` installs the CLIs the agent skills drive, from the `agentClis` table in
`home/.chezmoidata.yaml`. Each row declares a `version`, and that declaration
does two jobs: it is the version the script converges the machine to, and —
because it is rendered into the script — it is also what makes the script run
again. Upgrading is a one-line edit to the table, reviewed in a diff like any
other change, rather than a machine-local act nobody else can see.

It guards on *version*, not on presence. The guard used to be `command -v`, so
any installed build read as done and no apply ever advanced a tool again: a
machine sat months behind while the CLI itself printed an upgrade banner on
every invocation. Every row now prints its installed-versus-declared pair
before deciding anything, so a machine that is behind says so even in the cases
where nothing can be done about it automatically.

`run_onchange_` rather than `run_once_`, because of rollbacks. `run_once_` keys
its state on every content hash it has *ever* run, so bumping a pin re-runs but
putting it back does not — the one case where a pin must not be a no-op.
`run_onchange_` keys on the script name and re-runs whenever the contents
differ from the last run, in either direction.

npm 12 does not run install scripts for global packages unless they are
allow-listed, so a row whose package has a postinstall (grok, opencode) sets
`allowScripts: true` and the script passes `--allow-scripts` for it. Without it
the install succeeds but the binary is broken.

An `npm` row may name `replaces`, an npm package that owns the same binary
name. OpenCode 2.x (`@opencode/cli`) and 1.x (`opencode-ai`) both install an
`opencode` bin, so npm fails with EEXIST over the old one; the script removes
`replaces` first, and that is a no-op once it is gone. If the install then
fails it reinstalls `replaces`, so the binary is never left missing. Rolling the
OpenCode row back to 1.x is not automatic: reverting drops `replaces`, so run
`npm uninstall -g @opencode/cli` by hand before the next apply, or npm fails
with EEXIST and the machine stays on 2.x.

OpenCode 2.x starts a lasting `opencode serve --service` on the first `run` and
later runs reuse it, so a caller that sets per-run environment (for example
merge-captain's `OPENCODE_CONFIG_CONTENT`) must pass `--standalone`. It shares
`~/.local/share/opencode/opencode.db` with 1.x, so copy that file before the
first apply if a rollback to 1.x must stay possible.

A `script` row is piped to `sh` unless it names a `shell`. Cursor's installer
is the reason the field exists: it declares `#!/usr/bin/env bash` and uses a
`[[ ]]` conditional, which the dash behind `sh` on Debian parses without
complaint and then cannot run.

Rows exist here for two audiences. Some CLIs back an agent skill; the rest are
the providers T3 Code spawns, listed in
[`t3code.md`](t3code.md#providers) with their sign-in commands. A separate
script, `52`, turns those on inside T3 and gives the service a `PATH` that can
reach them — see the same document.

Installing those providers also widened what no-mistakes itself can review
with: `no-mistakes doctor` reports every agent binary it recognises, and until
codex, grok and opencode were on the box, `claude` was the only one. Script
`54` sets its `agent` key to the list declared as `noMistakesAgent`. That list
is `claude` alone, because the pipeline reviews code at every risk tier and in
private repos, which no other lane is cleared for. At a Claude usage limit the
run stops, and `no-mistakes axi retry --run <id>` continues it from the failed
step once the window reopens. Script `56` adds `quota_routing`, which would
move a run on to the next agent at a usage limit; with one agent listed it has
nothing to switch to.

That key lives in `~/.no-mistakes/config.yaml`, which the tool ships full of
documented defaults and extends on upgrade. Script `54` rewrites the one line
and leaves the rest byte for byte, the same reasoning as `52` and T3's
`settings.json`: chezmoi managing a file the application owns freezes it at
whatever version wrote the copy in the source dir. The daemon reads its config
at startup, so the change lands on `no-mistakes daemon restart`, run
while no pipeline is active; until then it keeps using the old list.

Script `55` adds `commit.trailers` to the same file, from
`noMistakesCommitTrailers`, so the fix commits the pipeline makes name the
agent and model behind them like every other AI-assisted commit here. It writes
a block fenced by marker comments and replaces only that block on later runs.
It skips, and says why, while the installed binary predates v1.88.0: an older
one rejects the unknown key and would fail every run at config load. It runs on
every apply rather than on change, so a box that was too old picks the trailers
up on the first apply after it upgrades. A hand-written top-level `commit:`
section, or damaged block markers, are left for a human to fix, since a second
`commit:` is a duplicate YAML key.

The declared version is then enforced as far as each channel allows, and no
further:

| Kind | Pin | Why |
|---|---|---|
| `npm` | exact, `npm install -g <pkg>@<version>` | the registry addresses versions directly |
| `script` | checked afterwards, not passed in | the vendor ships a curl-pipe installer that resolves its own "latest" and accepts no version input |
| `script` with `selfUpdate` | as `script`, then the tool's own updater | the installer only reaches the latest stable release; no-mistakes is pinned to a pre-release, which `no-mistakes update --beta` reaches. The updater restarts the daemon and refuses while a pipeline run is active. An apply during one reports the failure with the command to finish it, `no-mistakes update --beta --yes`. A pin ahead of the newest published pre-release is reported the same way: the updater succeeds short of it, and the apply says to rerun that command once the pin is out. Either way this script does not re-run until the declared version changes |

That asymmetry is announced rather than hidden: a `script` row re-reads the
tool's version after installing and reports a mismatch against the declared
value, so an installer that overshot the pin is visible instead of quietly
redefining it. Reconciling that means bumping the declared version, which is
again a repo edit. Pinning such a row properly would mean this repo
reimplementing the vendor's installer around a checksummed release asset — the
`binary` shape `49` already uses — which is worth doing only if the vendor
keeps publishing latest-only installers.

Nothing here fails an apply: a missing `curl` or `npm`, a failed install and an
overshoot all print and continue, since `chezmoi apply` runs unattended. An
installer runs only when a tool is absent or its version differs from the
declared one, so a converged machine touches no network and no package manager.

## Download integrity

Two of these scripts fetch an archive and put its contents on `PATH`, so both
verify it against the vendor's own digest and refuse an artifact they cannot
check, rather than installing it anyway:

| Artifact | Digest source |
|---|---|
| Go tarball (`47`) | the `sha256` field of the object naming that file in the version index — not the first `sha256` in the document, which belongs to the source archive |
| terraform zip (`46`) | `terraform_<version>_SHA256SUMS` alongside the release |
| talosctl and sops binaries (`49`) | the checksum file published alongside each pinned release |

Go's pinned fallback version carries a pinned digest with it, so a machine that
cannot reach the version index still installs a verified archive. Go earns the
stricter treatment because it lands ahead of the system directories on `PATH`
*and* builds `claude-status`, which Claude Code executes on every statusline
render — a swapped archive there compromises every later build.

Four paths remain unverified, and knowingly so: the uv installer is a
pipe-to-shell, the AWS CLI publishes only a detached GPG signature (which needs
a key imported before it means anything), `az` comes from PyPI through uv, and
the agent CLI installers in `43` are vendor pipe-to-shell scripts that resolve
their own version. All are HTTPS fetches from vendor-controlled hosts, so the
exposure is a vendor or CDN compromise rather than anything a network attacker
can reach.

## Testing

All layers are covered by the script unit tests, which run in CI:

```bash
bash tests/scripts/test_provision_swap_script.sh
bash tests/scripts/test_toolchain_scripts.sh
bash tests/scripts/test_provision_persistence_script.sh
bash tests/scripts/test_provision_tailscale_script.sh
bash tests/scripts/test_tmux_plugins_script.sh
bash tests/scripts/test_agent_toolchain_scripts.sh
bash tests/scripts/test_t3_providers_script.sh
bash tests/scripts/test_no_mistakes_agent_script.sh
bash tests/template/test_opencode_config.sh
```

They shellcheck each script and assert the invariants that are easy to break by
accident: the zram tier outranking the swapfile, `linux-generic` rather than a
version-pinned module package, six fields per row in the tool table, `sudo -n`
on every privileged call, no `cond && action` line continuations (which abort
the whole script under `set -e` whenever the condition is false), the
persistence script's root check running before it enables linger with a
`$SUDO_USER` fallback, seven fields per row in the dev tooling table with every
apt package *and* every vendor host on a reviewed allowlist and every `binary`
row pinned and checksum-backed, and the tmux plugin installer being keyed to
`dot_tmux.conf` changes with resurrect/continuum actually declared and
auto-restore on.
`tests/scripts/test_shell_script_coverage.sh` keeps that list honest: it
shellchecks every shell file in the repo and fails if a new `scripts/` or
`home/run_*` script has no test referencing it, so a provisioner cannot ship
untested and unlinted the way one silently could before. The two halves are
deliberately asymmetric about templates: a `.sh.tmpl` is skipped by the lint
sweep, because Go template source is not valid shell until chezmoi renders it,
but it is still required to have a test — one that renders it via `chez_render`
and asserts behaviour, which is where its shellcheck coverage comes from.

`tests/scripts/test_agent_toolchain_scripts.sh` covers `43` the same way: it
renders the template and runs it against stub `curl`, `npm` and CLI binaries on
a sealed `PATH`, asserting that an absent tool installs at the declared
version, a tool already at that version invokes no installer at all, a stale
one advances rather than being skipped, and a vendor installer landing past the
declared version is reported. Reading the script's source could not have caught
the bug it exists for — a presence check and a version check look alike until
you run them against a tool that is present but old.

`tests/scripts/test_toolchain_scripts.sh` runs `46` the same way for terraform:
stub `curl`, `unzip` and `brew` on a sealed `PATH`, with a terraform that
reports a chosen version. It asserts that versions below the minimum are
replaced and versions at or above it touch nothing — including `1.9.9` and
`1.16.10`, the pair a string comparison ranks backwards — that an unreachable
release index installs the fallback, and that a bad or missing checksum leaves
the existing binary in place.

Sealing a test's own `PATH` is not sufficient on its own, though, because every
`chez_apply` caller — two template tests, `tests/smoke.sh` and CI's verify
step — does a full `chezmoi apply` into a throwaway `HOME`, and that runs the
real install scripts. `HOME` does not contain them: `npm install -g` takes its
prefix from the node installation rather than from `HOME`, and a vendor
installer that cannot write its link directory escalates with sudo — on a box
with passwordless sudo that leaves a root-owned symlink in `/usr/local/bin`
pointing into the throwaway `HOME`, which outlives the test and then dangles.
Both escaped that way once the agent CLI installer started converging versions
instead of skipping any tool that was merely present. `chez_apply` now pins
`npm_config_prefix` inside the destination and puts a failing `sudo` ahead of
the real one, which lands every privileged script on the "needs passwordless
sudo — skipping" path it already handles. That covers the npm prefix, the
vendor link directory and anything needing elevation — but not an install
channel that writes a shared prefix without it: where `brew`, `winget` or
`scoop` is on `PATH`, `42`'s CLI-tool installs still reach that prefix, so the
containment is real but partial and a full-apply test on such a machine can
still install into it.

The Tailscale test is the pattern to copy for anything new. Rather than reading
the script's source, it puts stub `id`, `curl`, `apt-get`, `systemctl` and
`tailscale` binaries on a sealed `PATH` and runs the real script against them,
asserting on what the run does: that the root and Ubuntu guards fire before
anything is mutated, that a converged node touches neither apt nor `tailscale
up`, that an authenticated node with SSH off or an inferred hostname is still
converged, and that a truncated keyring download leaves no file behind to
poison the next run. Sealing the `PATH` matters — inheriting the caller's would
let a real `tailscale` on the test machine answer for the stub, and the cases
that matter would silently assert nothing.
