# Devbox Map

Personal devbox (`dev-admin`). Every agent working under `$HOME` inherits
this file. It says where things live on this box; workflow rules are in
`~/.config/agents/AGENTS.md` (plus `~/.claude/CLAUDE.md` for Claude Code).

## Dotfiles — chezmoi, not a plain clone

Source of truth: `~/.local/share/chezmoi` (`cd "$(chezmoi source-path)"`).

- Edit files under the source dir, then `chezmoi apply -v`. `chezmoi apply`
  overwrites the deployed target (`~/.config/...`, `~/.claude/...`) from
  source, so an edit made there vanishes.
- Any devbox config change (shell, tmux, SSH setup, env vars, editor config)
  is mirrored into the source and committed. If `git status` in the source
  dir is dirty after a change, that change is not standardized yet.
- Reference docs live in its `docs/`. There is no standalone `~/dotfiles`
  clone, and none should be made: it drifts from this source.

## Projects — `~/projects/<owner>/<repo>`

One grouping folder per GitHub owner. Each owner is a separate business
stream with its own Jira project; a repo's folder, worktree namespace and
Jira project all follow its owner.

- `~/projects/jdwillmsen/` — personal projects and brand, `JDW`; the `career`
  repo files to `CAREER`.
- `~/projects/jdwlabs/` — the `jdwlabs` org, `JDWLABS`: `apps/`,
  `deployments/`, `infrastructure/`, `platform/`. Independent sibling repos,
  not a monorepo.
- `~/projects/dotablaze-tech/` — the `dotablaze-tech` org, `DOTA`.

`stream key` prints the Jira project for the current repo and
`stream status <owner>` its open PRs and alerts; the map is
`~/.config/streams.json`. A fork whose origin is upstream is assigned with
`git config stream.owner <owner>`. Streams reference each other with Jira
issue links, never by sharing an Epic. Alert tickets are filed automatically
into a separate `OPS` project that belongs to no stream; planned work never
goes there. Detail: dotfiles `docs/streams.md`.

## Worktrees — `~/worktrees/<owner>/<repo>/<branch>`

`gwta` namespaces by the repo's GitHub owner, so `jdwlabs/deployments` and
`dotablaze-tech/deployments` cannot collide. `WT_BASE` (default `~/worktrees`)
may not exist until the first `gwta` run. A T3 Code thread starts in its
stream's grouping folder and takes a `gwta` worktree before it touches code;
a terminal session in a worktree is started with `cj` (it names the session
after the ticket key — never alias it to `claude`, which breaks
`claude agents --json`).

## Shared browser — `agent-browser` leases only

The noVNC browser (Chrome, CDP `127.0.0.1:9222` + slot) is shared by every
agent session and the human, and a hook denies a direct connection to its CDP
port. Take a lease with `agent-browser start <URL>`, drive only that tab via
`agent-browser py <lease> script.py`, and release it with
`agent-browser stop <lease>`. Details: the `agent-browser` skill.

## Credential-minting commands — the human's terminal

A command that mints, prints or exchanges a credential (pairing tokens, auth
codes, QR codes, API keys, recovery codes, session tokens) never runs through
an agent's shell: the output is kept in transcripts and logs, and a printed
credential cannot be un-printed. Do the install and config up to that point,
then give the human the exact command for a terminal outside the agent
session (a separate SSH login, a tmux pane). Claude Code's `! <command>` is
not outside it: its output lands in the transcript too, so a credential that
went through it is revoked afterwards. Worked example: dotfiles
`docs/t3code.md`. A website sign-in or `sudo` with a password or
one-time code the owner typed into a private secret card is the one
exception, on the terms in the shared rules (`~/.config/agents/AGENTS.md`,
Devbox). No command-line login that creates or stores a token is covered.
