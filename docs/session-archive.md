# Session archive

`~/.local/bin/session-archive` sends every AI session on a machine to an
append-only, encrypted archive on the NAS. Nothing is ever removed from it. The
reasons are in the
[design](superpowers/specs/2026-12-24-session-archive-design.md); the server
side is the runbook `scenarios/session-archive-nas.md` in `jdwlabs/infrastructure`.

**Installing this does nothing.** `chezmoi apply` places the files but never
starts the timers. A machine joins only through the steps below.

```sh
session-archive            # state, last runs, problems and the next step
session-archive backup     # one snapshot now
session-archive check      # the monthly check now
session-archive disable    # stop the timers and a run they started; the archive stays
```

## Set up a machine

Needs runbook steps 0 to 9 and the owner's approval. An agent can do 1 to 5.

1. Create the login (runbook step 4.1); the owner adds its hash on the NAS.
2. `session-archive setup --server https://ADDRESS:PORT --ca terraform/minio-ca.crt`
   downloads the pinned restic, creates this machine's key and its repository.
3. `session-archive backup`, by hand, while someone watches T3 for stalls. The
   first one reads and uploads everything. Note the total time and the time it
   prints for the databases. If T3 stalls, press Ctrl-C and lower
   `COPY_BYTES_PER_SECOND` in the script before going on.
4. `session-archive restore-test --target ~/restore-test` restores all of it,
   compares every file that has not changed, looks for live files that are
   missing from it, and checks every database. Anything it cannot show to be
   right is a failure, so run it straight after a complete backup. On devbox this
   needs about 35 GB. Keep the folder's path short: SQLite cannot open a very
   long one, and the test then fails. Open one session per tool from the folder,
   then delete it.
5. `session-archive enable` starts the nightly backup and the monthly check.
6. Owner: add and prove the recovery key (runbook step 10).

Until 4 and 6 have passed, remove no older copy, including
`~/.local/share/agent-archive/`.

## What is archived

Claude Code, Codex, Cursor, Antigravity, Grok, OpenCode, Muse, Qwen and T3: each
tool's whole data directory, minus a short list in the script, so a new kind of
file is kept by default. From VS Code only the Copilot chat folders are taken,
never the storage of other extensions. Old T3 and OpenCode database copies are
archived too, because they can hold threads that were deleted since.

**Left out:** login files, every `*.key` file, downloaded programs, plugins,
skills and caches, and in T3's directory `secrets/`, `speech/` and
`server-browser/` (a browser profile with cookies). T3's `logs/` are kept.

**The archive does contain secrets.** The T3 and OpenCode databases and tool
settings can hold tokens, and sessions and T3's logs hold whatever a tool or a
person printed. That is why it is encrypted.

Live databases are copied first with SQLite's own backup, checked, and archived
under `~/.local/state/session-archive/staging/`, followed by the original path.
The copies are deleted from disk after each run. The copy is limited to 40 MB/s,
because it shares T3's disk and disk priorities have no effect on it there. The
limit covers this copy only, not what restic reads afterwards.

The tool never changes a session or a database. SQLite can leave an empty `-wal`
and a small `-shm` file next to a database that no tool has open; both are
harmless.

Only Linux is supported so far. Elsewhere the command says so and does nothing.

## When something is wrong

`session-archive` lists the problems; the full record is
`~/.local/state/session-archive/status.json`. A run with problems still uploads
everything it could read. The command exits 1 while any problem is open, also
when the last complete backup is more than 36 hours old.

| Problem | Meaning |
|---|---|
| `not read` | A file could not be read. Files deleted during the run are only counted |
| `copy failed`, `quick_check` | The live database files were archived as they are instead. `may be locked` means a tool held the database for minutes |
| `killed before it finished` | Power loss, `kill -9` or out of memory. Run it again |
| `last complete backup is ... hours old` | Runs are missing or each one has a problem. See the timer and the other problems |
| `its database is gone` | The tool probably moved it. Find the new place and update the script. If the tool was removed on purpose, see below |
| `directory is gone` | A tool's directory that was there before is missing. If you removed it on purpose, see below |
| `not enough free disk space` | No copy was made; the live files were archived as they are |
| `newest session is not in the archive` | The tool may store sessions somewhere new |

**A tool was removed on purpose.** Until you say so, every backup reports it as
gone and `restore-test` cannot pass. Accept it with the path from the message:

```sh
session-archive accept-removal ~/.grok
session-archive backup
```

Only do this when you know who removed it: the message is also how a lost folder
is noticed. What is already archived stays, `session-archive` lists the accepted
removals, and the folder is watched again if it comes back.

Find and get back a file:

```sh
session-archive restic find '*SESSION_ID*'
session-archive restic restore latest --target DIR --include PATH
```

`session-archive restic` accepts only commands that cannot change history.

## Keys

`~/.config/session-archive/` holds the server login, the repository key and the
CA certificate, readable only by the owner's account. Agents run as that account
and can read them. If a key leaks, follow the table under Keys in the design.
**If the repository key and the recovery key are both lost, the archive cannot
be read.**

## Undo

`session-archive disable`, then revert the change. The archive stays readable
with the recovery key.
