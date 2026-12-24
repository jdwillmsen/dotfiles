# Session archive — design

Keep every AI session from every machine forever, with numbers for all tools
and a private search. Measured on 2026-12-24; nothing here is built yet.

**Recommendation:** restic on each machine, sending encrypted nightly
snapshots to `rest-server --append-only` on the NAS. Nothing is ever pruned.

## What is at risk today

- **Deleting a T3 thread destroys its text.** All 15 deleted threads on devbox
  have no messages left; the 70 archived ones keep theirs. Until step 2 runs,
  archive threads, do not delete them.
- **Claude Code deletes at 30 days by default.** Fixed on devbox and devbox2.
  The laptop and Windows PCs still lose transcripts.
- **The only backup is short.** The nightly VM image covers devbox with 7
  dailies. devbox2 is left out of it by design, and the PCs have nothing.
- **The hard links in `~/.local/share/agent-archive/` are not a backup.** They
  survive a deletion, but not a truncated file or a lost disk.

## Archiver

| | restic + rest-server (chosen) | borg over SSH |
|---|---|---|
| Append-only | The server refuses deletes and overwrites, except lock files | `borg serve --append-only`; a client can still mark archives deleted, and undoing that is manual |
| Windows | Native; already in the gaming-rig app manifest | Only WSL or Cygwin, both "experimental" |
| On the NAS | One container | borg plus an SSH account per machine |

**NAS side.** One dataset used by nothing else, with a 2 TB quota and no NFS or
SMB share. One container, version pinned, with `--append-only`,
`--private-repos` and TLS from the existing internal CA. Each machine gets its
own repository and login. A daily ZFS snapshot, kept 30 days, covers mistakes
made on the NAS itself.

**Limits of append-only**

- It protects snapshots made before a client is compromised, not later ones.
- It does not stop anyone with NAS admin rights, who can also destroy the ZFS
  snapshots. Step 1 lists every route to NAS admin and closes those that
  existing storage does not need. The owner accepts or refuses what is left
  before step 2 starts.
- One client can fill the shared quota and stop every machine's backups. What a
  tool deletes meanwhile is lost.

**Client run**, nightly at low I/O priority, away from the VM backup:

1. Copy each live SQLite file with the backup API (Python's
   `Connection.backup`, all pages in one step) into an emptied `0700` staging
   directory, then run `PRAGMA quick_check`. A copy that fails the check is
   archived anyway and marked. This needs 5.7 GB free on devbox and 0.1 GB on
   devbox2.
2. `restic backup` staging plus each tool's whole data directory, minus an
   exclude list: login files (`auth.json`, `.credentials.json`, T3's
   `secrets/`), downloaded programs, caches, and the raw database, `-wal` and
   `-shm` files. A new kind of file is then kept by default. The OpenCode and T3
   databases still contain tokens, which is one more reason to encrypt.
3. Any unreadable file (restic's exit 3), failed copy or missing directory
   fails the run. The rest is still uploaded.

No client script contains `forget` or `prune`. A thread created and deleted
between two runs is lost; nightly is the accepted gap.

**Alerts**

- **Missed run:** the cluster's Prometheus scrapes rest-server's
  `rest_server_blob_write_total{type="snapshots"}` and pages when devbox or
  devbox2 has written no snapshot for 36 hours. The counter restarts with the
  server, so the rule must also fire when a machine's series is absent or the
  scrape is down. A second rule covers the quota at 80%.
- **Partial run:** it still writes a snapshot, so the rule above misses it. The
  run writes a status file, and the daily `agent-report` turns that into a flag.
- **PCs and the laptop:** they have no `agent-notify`. An always-on machine
  checks that their latest snapshot is complete and under 14 days old.
- **Disk:** no alert exists for either box. Add a daily `agent-report` flag at
  85% used. devbox is at 83% (83 GB free), devbox2 at 78% (6.7 GB free).

**Restore checks**

- **First full restore, before anything relies on the archive.** On devbox,
  restore everything to a temporary directory, compare hashes for files
  unchanged since the snapshot, run `integrity_check` on each database, and open
  one session per tool. Then the owner reads the dataset directly from another
  computer, using only what is stored offline. Repeat per machine. Only after
  that may the owner decide about the hard links.
- **Monthly.** Find each tool's newest *live* session in the latest snapshot,
  which catches a tool that moved its files. Restore one older session per tool.
  Run `restic check --read-data-subset=N/12`, which reads everything once a
  year. A failure raises the same flag.

## Keys

| Question | Answer |
|---|---|
| Daily key | A random password per machine, in a `0600` file. It opens only that machine's repository |
| Who can read it | The owner's account, so also any agent running as it |
| Recovery key | A second restic password on every repository, added by the owner in their own terminal and stored only offline, together with the NAS admin login. Never stored on a machine, in Vault or in git |
| devbox and cluster both lost | The two offline items and any restic binary read the dataset directly. No server is needed |
| One machine's key leaked | Change the login and start a new repository; `restic copy` moves the history. Removing the old password is not enough, because the master key stays the same. Data already copied stays readable |
| All keys lost | The archive is unreadable for good. There is no back door |

If the NAS is lost, the archive is lost, and what remains is whatever each
machine still holds. devbox2's own disk is on the same NAS.

## Laptop and Windows PCs

**Copy first, before opening Claude Code or running `chezmoi apply`** (which
itself runs `claude`). Either may start the 30-day cleanup.

1. Owner: copy `projects`, `plans`, `file-history`, `paste-cache` and `uploads`
   from `%USERPROFILE%\.claude` to a folder outside it. Compare file counts and
   sizes.
2. Owner: `chezmoi update`, not only `apply`, because an old dotfiles checkout
   does not have the setting. Then check that `cleanupPeriodDays` is 36500.
3. An agent can do the rest: a daily scheduled task that catches up after the
   machine was off, and archives both the copy and the live folders.

A machine with the `work` role is left out.

## Numbers for every tool

This replaces the open question in JDW-406: Codex and OpenCode collection stays.

- Rows go in a new `tool-sessions/YYYY-MM.jsonl`, not in `sessions/`. Today's
  budget code aborts on a row with no cost, and its baseline must stay
  Claude-only.
- One row per `tool` + `machine` + `session_id`: start, end, model, token
  counts, cost and its source, repo, and `cwd_hash`. A number the tool does not
  record is `null`, never 0. No titles, prompts or paths.
- The tool's own files are the source. T3's turn table only fills gaps, and a
  T3 thread is never counted as a second session.
- Backfill: 117 Codex threads and 169 OpenCode sessions from 2026-09-09, 37
  Grok sessions, and the Cursor and Antigravity sessions without tokens.
- Other machines' rows need read access to their archives (see the ticket).

## Search

- **What:** a command-line tool on devbox over one SQLite FTS5 file, `0600` in
  a `0700` directory. No server and no port. It can be rebuilt, so it is not
  archived. Covering other machines needs the same read access.
- **Who:** only the owner's account. Agents run as that account and can already
  read the raw transcripts, so this does not hide anything from them.
- **Indexed:** prompts, replies and tool inputs, not tool output. For Claude
  that is 0.38 GB of 5.7 GB raw. Expect an index under 1.5 GB (estimate).
- **Secrets:** `gitleaks` with `--redact` scans the extracted text first. A
  matching line is not indexed. A `0600` report lists file, line and rule, never
  the value, so the owner can rotate it. Patterns miss some secrets, and the
  archive keeps old ones forever: rotate them, do not edit history.

## Size

| | Now | Growth |
|---|---|---|
| Claude, devbox | 5.7 GB (4.2:1 with zstd) | 1.2–2.0 GB a month raw |
| T3 database, devbox | 3.7 GB (about 7:1), plus 0.47 GB old database, 0.3 GB attachments | 99% of 1 MiB blocks changed in 4 days, so assume a full upload nightly: about 0.5 GB |
| OpenCode, devbox | 1.5 GB | almost none since October |
| Codex, Grok, Cursor, Antigravity, devbox | 45 MB, 30 MB, 17 MB, 152 MB | small |
| devbox2, all tools | under 0.3 GB | small |
| Laptop and Windows PCs | unknown | unknown |

**NAS estimate: 0.2–0.4 TB a year**, nearly all of it nightly T3 copies, against
35 TiB usable. Current free space was not checked.

## Order of work

| # | PR | Tier | If it goes wrong | Undo |
|---|---|---|---|---|
| 1 | `infrastructure`: runbook for the dataset, container, TLS, logins and NAS admin routes. The owner runs it | R3 | New dataset and port on the NAS; existing shares untouched | Stop the container; keep the dataset |
| 2 | This repo: backup, restore checks and timers for devbox and devbox2, then the first full restore | R3 | Extra disk I/O at night; T3 is sensitive to stalls. Sources are only read | Disable the timer |
| 3 | `platform`: missed-run and quota alerts, ready to merge with step 2 | R2 | A false page | Revert |
| 4 | This repo: disk and failed-run flags | R1 | A false flag | Revert |
| 5 | This repo: Windows and laptop client | R3 | One scheduled task per PC | Remove the task |
| 6 | This repo: `tool-sessions` and backfill | R1 | Extra files in the private store; existing reports unchanged | Revert the commit in the store |
| 7 | This repo: secret scan, then search | R3 | A second readable copy of session text on devbox | Delete the index |

The owner's transcript copy on the PCs needs no PR and should happen first.

## Decisions (owner, 2026-12-24)

- **The plan is approved.** Each step still needs its own approval.
- **Recovery key:** kept offline, together with the NAS admin login. If every
  key is lost, the archive cannot be read.
- **NAS:** a new dataset used by nothing else, owned by a new no-login user. It
  does not wait for the planned tenant datasets.
- **Work machines** are left out.

Which machines may read the others' archives, and what to do about existing
backups, is recorded on the ticket because this repo is public.

## Tools

Windows paths are the same folders under `%USERPROFILE%` unless noted. Only
Claude Code's is documented; the others are **unverified**.

| Tool | Where (Linux) and format | Deletes or compacts? | Numbers per session |
|---|---|---|---|
| Claude Code | `~/.claude/projects/` (JSONL, plus large tool results as files); prompts in `history.jsonl` | Yes, 30 days by default. `cleanupPeriodDays: 36500` stops it; 0 is rejected ([docs][cc]) | Model, tokens, time, project; cost from list prices |
| Codex | `~/.codex/sessions/**/*.jsonl`, `archived_sessions/`, `state_5.sqlite`, `thread_history_1.sqlite` | No age limit found. Can compress files older than 7 days to `.zst` without loss ([source][cx]); none here | Model, tokens, time, project; no cost |
| OpenCode | `~/.local/share/opencode/opencode.db` (SQLite) | No age limit in its [config schema][oc]. Compaction shortens what the model sees; whether old rows stay is **unverified** | Model, tokens, cost, time, project |
| Grok | `~/.grok/sessions/<dir>/<id>/` (JSON, JSONL) | Off unless `storage.cleanup_ttl_days` is set (bundled docs); unset here | Model, tokens, cost, time, project; 30 of 37 sessions have usage |
| Cursor | `~/.cursor/chats`, `acp-sessions/*/store.db`, `projects/*/agent-transcripts`. The Windows app also uses `%APPDATA%\Cursor` | **Unverified.** Files from September are still here | Time, project; no tokens found |
| Antigravity | In T3: `~/.t3/userdata/providers/antigravity` (SQLite, `.pb`). Its own app: `~/.gemini/antigravity` | **Unverified**, no official statement found | Time, project; tokens on 1 of 10 T3 turns |
| Gemini CLI | `~/.gemini/tmp/<hash>/chats/`; not installed here | Yes, 30 days. `general.sessionRetention.enabled: false` stops it ([docs][gm]) | **Unverified** |
| Muse | Only start-up logs in `~/.local/share/muse`; no sessions here | **Unverified** | **Unverified** |
| T3 Code | `~/.t3/userdata/statev2.sqlite`, `state.sqlite`, `attachments/` | Deleting a thread purges its messages, items and title; archiving keeps them. Every 6 hours it also prunes old internal events, not messages (read from the 0.1.17 binary). No setting found | Tokens and time per turn, model on some; all tools run through it |
| Claude cloud | Anthropic's servers; no local file | Kept when archived; deleting is permanent ([docs][cw]). How long they are kept otherwise is **unverified** | Not available locally |

Claude cloud sessions are **not covered**: the only documented way out is
`claude --teleport`, one session at a time.

[cc]: https://code.claude.com/docs/en/claude-directory
[cw]: https://code.claude.com/docs/en/claude-code-on-the-web
[cx]: https://github.com/openai/codex/blob/main/codex-rs/rollout/src/compression.rs
[gm]: https://geminicli.com/docs/cli/session-management
[oc]: https://opencode.ai/config.json

Other sources: restic [append-only][ra], [keys][rk] and [threat model][rt], rest-server
[README][rs], borg [append-only][ba] and [Windows][bw].

[ra]: https://restic.readthedocs.io/en/stable/060_forget.html#security-considerations-in-append-only-mode
[rk]: https://restic.readthedocs.io/en/stable/070_encryption.html
[rt]: https://github.com/restic/restic/blob/master/doc/design.rst
[rs]: https://github.com/restic/rest-server
[ba]: https://borgbackup.readthedocs.io/en/stable/usage/notes.html#append-only-mode-forbid-compaction
[bw]: https://borgbackup.readthedocs.io/en/stable/installation.html
