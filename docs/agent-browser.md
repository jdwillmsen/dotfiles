# agent-browser

A logged-in browser that agents drive while the human controls every login. Built for
websites with no usable API: LinkedIn profile edits, GitHub settings pages (social
previews, org avatars), job sites.

## Pieces

| Piece | Binds to | Why |
|---|---|---|
| `Xvfb :99` | none (`-nolisten tcp`) | virtual display |
| Chrome, profile `~/.cache/agent-browser` | CDP on `127.0.0.1:9222` | CDP is full control of every logged-in session, so loopback only |
| `x11vnc` | `localhost:5900` | VNC never leaves the box |
| `websockify` + noVNC | tailnet IPv4 `:6080` | the human's viewer; refuses to start without a tailnet address |
| `~/.local/share/agent-browser/agent_browser.py` | none | Playwright helper that attaches a script to its lease's tab |

Packages: `xvfb`, `x11vnc`, `websockify`, `novnc`, `google-chrome-stable`, `curl`, `flock`,
plus `uv` for `check` and `py`. `run_once_42-install-cli-tools.sh` installs the display packages
on apt hosts with passwordless sudo, and `run_once_45-install-python-tools.sh` installs `uv`;
Chrome and tailscale are installed by hand. Runtime state (pids, logs, leases) lives in
`$XDG_RUNTIME_DIR/agent-browser`. The `novnc` package pulls in `nodejs` (a distro
`/usr/bin/node`); `novnc`'s own `postinst` creates a `nova` system user with a
disabled password (shell `/bin/bash`).

## Parallel agents: leases and slots

Several agent sessions use the browser at once. Before leases, every agent drove
`pages[-1]` (whichever tab was last, often another agent's) and the first agent to finish ran
`stop`, killing the browser under the rest.

- **Lease.** `start` records a lease (`$XDG_RUNTIME_DIR/agent-browser/leases/<id>`) and opens a tab only that lease
  drives. `stop <lease>` closes that tab and stops the slot only when no live lease remains.
  A bare `stop` is a safe no-op (`state: kept`) while leases are live; `stop --force` overrides.
  `py`, `check --lease` and `show` refresh a lease; one unused for `AGENT_BROWSER_LEASE_TTL` (2 h) expires, so a crashed
  agent cannot hold the browser up forever. `start`/`stop` serialise on a `flock`.
- **Slot.** Slot 0 is shared: the original ports and profile, which every plain `start` joins.
  `start --slot auto` takes the first free isolated slot (1 to `AGENT_BROWSER_MAX_SLOTS - 1`,
  default 3), preferring one whose profile already has logins. Slot N shifts every port by N
  (display `:99+N`, CDP `9222+N`, VNC `5900+N`, viewer `6080+N`) and uses profile
  `~/.cache/agent-browser-slotN`. Logins are per slot: profiles are never copied, since that
  would mean an agent handling cookies.

A viewer shows its whole slot, so an agent asking the human to sign in or click something
takes a slot of its own; the skill covers the case where the login must be in slot 0.

Use a slot when a task needs a clean session or cookie state no other agent can change (a
navigation or sign-out in slot 0 reaches every tab there). A slot does not isolate the
account's data on the server: two agents editing one LinkedIn profile conflict in any slot.
A slot's profile may be signed in to a different account from slot 0, so agents confirm the
signed-in user before acting there. Otherwise share slot 0. Each Chrome costs roughly
300-900 MB of memory.

**Memory.** Each component runs in its own systemd scope (`agent-browser-slotN-*`), capped at
4 GB (`AGENT_BROWSER_MEMORY_MAX`), so the browser no longer counts toward the cap of the agent
that started it and neither takes the other down. Over the cap, tabs die one at a time.
Chrome moves its own main process to an uncapped scope; its tabs stay under the cap. Without a
user systemd, or with a cap value systemd rejects, all of it runs uncapped, as before. Each browser start also drops the tabs
saved from last time: a synced "Continue where you left off" setting once reopened about 70.

**Guard.** Agents kept bypassing leases with scripts that connect to `127.0.0.1:9222` and
take a tab from `context.pages`, driving other agents' tabs and the human's login tab. The
Claude Code hook `~/.claude/hooks/guard-shared-browser.sh` denies, outside an `agent-browser`
command, anything that would connect to a slot's CDP port: a network tool given that URL
(except the `/json/version` health check), inline code or a heredoc fed to a runner, and
running a script that holds the URL without importing `agent_browser` or calling
`agent-browser start`. Commit messages, PR bodies, grep and files written by a heredoc pass.
Other CLIs follow the devbox map's rule in `~/AGENTS.md`.

## Use

```bash
agent-browser start https://github.com/login   # prints lease:, viewer: and cdp:
agent-browser check github --lease <lease>     # logged_in: yes|no, user
agent-browser py <lease> script.py             # Playwright attached to the lease's tab
agent-browser show <lease>                     # bring that tab to the viewer's front
agent-browser stop <lease>                     # closes the tab; last lease stops the viewer
agent-browser start --slot auto <URL>          # an isolated browser, own viewer and profile
agent-browser wipe --yes [--slot N]            # forget every login in a slot
```

`wipe` succeeds only when the profile is gone; if entries survive (a chrome
still writing, or a permission error) it prints `error: wipe_incomplete` with
the path and leftover count, and exits non-zero.

Scripts run through `py` get `AGENT_BROWSER_CDP`, `AGENT_BROWSER_TARGET`,
`AGENT_BROWSER_LEASE` and `AGENT_BROWSER_LEASE_FILE` in their environment;
`from agent_browser import page` turns them into the lease's Playwright page.
Tools that keep their own CDP code, such as `claude-usage`, open a
fresh page and release the lease that their `start` printed.

## Logging in with less friction

The profile persists, so each site needs a login roughly once per session lifetime
(weeks for most sites with "remember me"). To make that one login quick without an agent
ever touching a secret, install your password manager's extension in this profile, or
use a passkey: the secret goes from the manager to the site directly.

Each browser start turns Chrome's own password saving off in every profile folder
(`Default` and `Profile *`), so a sign-in never offers to store the password. A profile
added while the browser runs gets it at the next start, and a running browser needs
`agent-browser stop --force` and `start`. A damaged `Preferences` file is left untouched
with a warning, and saving stays on in that profile. Passwords already saved are kept.

## Security model

- Agents never read or store cookies, and type a password or one-time code only when the
  owner entered it into a private card for that login (the skill's "Signing in"). That keeps
  it out of chat and logs, not out of reach: a process running as this user can read the
  card's file until it is deleted.
- `check` decides from what a
  page renders (for GitHub, the `user-login` meta tag), not from the cookie store.
- The viewer has no VNC password; the tailnet is the access control, so release the lease
  after each task; the last release closes the viewer.
- Leases coordinate cooperating agents; they are not a security boundary. Any process as
  this user can reach every slot's CDP port.
- Anyone with shell access as this user can reach CDP on loopback and act as every
  logged-in session. Treat the devbox account as holding those sessions.
