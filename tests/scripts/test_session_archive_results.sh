#!/usr/bin/env bash
# session-archive check, status and restore-test: each case is a run that was
# killed, is too old, or saved something wrong, and must not be called "ok".
# $tmp, $conf and the like come from the sourced file.
# shellcheck disable=SC1091,SC2016,SC2088,SC2154
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
tool="$here/home/dot_local/bin/executable_session-archive"
. "$here/tests/session_archive_lib.sh"

for os in darwin win32; do
    rc=0; out="$(python3 -c 'import runpy, sys; sys.platform = sys.argv[1]; runpy.run_path(sys.argv[2])' "$os" "$tool" 2>&1)" || rc=$?
    if [ "$rc" != 2 ] || ! grep -q "runs on Linux only" <<<"$out"; then
        fail "$os needs a clear message, got $rc" "$out"
    fi
done

sessions
mkdir "$HOME/.claude/x.key"; echo chat >"$HOME/.claude/x.key/a.jsonl"
mkdir -p "$tmp/repo" "$conf"
echo login >"$conf/$host.login"; echo key >"$conf/repository.key"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=test \
    -keyout "$tmp/ca.key" -out "$conf/ca.crt" 2>/dev/null
echo "{\"server\": \"$tmp/repo\"}" >"$conf/config.json"; chmod 600 "$conf"/*
expect 0 restic version
real="$(echo "$HOME"/.local/share/session-archive/restic-*)"
"$real" -q -r "$tmp/repo/$host" --password-file "$conf/repository.key" init
expect 0 backup; expect 0 restore-test --target "$tmp/r-ok"; has "1 databases ok"

# ── check ──
cat >"$tmp/bin/bad-check" <<SH
#!/bin/sh
[ "\$1" = check ] && { echo "Fatal: repository contains errors" >&2; exit 1; }
exec "$real" "\$@"
SH
chmod +x "$tmp/bin/bad-check"
SESSION_ARCHIVE_RESTIC="$tmp/bin/bad-check" expect 1 check; has "restic check failed (1)"
cp -p "$HOME/.claude/projects/p/old.jsonl" "$tmp/keep"
printf 'OLD session\n' >"$HOME/.claude/projects/p/old.jsonl"; touch -r "$tmp/keep" "$HOME/.claude/projects/p/old.jsonl"
expect 1 check; has "claude: an older session does not match the archive"
cp -p "$tmp/keep" "$HOME/.claude/projects/p/old.jsonl"
sql() { python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute(sys.argv[2]); c.commit()' "$t3" "$1"; }
sql "INSERT INTO orchestration_v2_projection_threads VALUES('t2', '2026-01-02T00:00:00.000Z', NULL)"
expect 1 check; has "t3: the newest session is not in the archived database"
sql "DELETE FROM orchestration_v2_projection_threads WHERE thread_id = 't2'"
mv "$t3" "$tmp/t3.keep"
expect 1 check; has "t3: its database is gone"
expect 1 backup; has "t3: its database is gone"
expect 0 accept-removal "$t3"; expect 0 backup
mv "$tmp/t3.keep" "$t3"
expect 0 backup; expect 0 check

# ── H3: killed, missing and old runs ──
flock "$state/lock" sleep 60 & holder=$!
sleep 0.5
rc=0; out="$(timeout 5 python3 "$tool" backup 2>&1)" || rc=$?
[ "$rc" = 124 ] || [ "$rc" = 143 ] || fail "a second run did not wait for the first: $rc" "$out"
has "waiting for another"
pkill -P "$holder" sleep; wait "$holder" || true
printf '#!/bin/sh\necho up >"%s"; exec sleep 60\n' "$tmp/up" >"$tmp/bin/stuck"; chmod +x "$tmp/bin/stuck"
for command in backup check; do
    rm -f "$tmp/up"
    SESSION_ARCHIVE_RESTIC="$tmp/bin/stuck" python3 "$tool" "$command" >/dev/null 2>&1 & victim=$!
    await "$tmp/up"
    expect 0; has "$command: running since"
    pkill -KILL -P "$victim"  || true
    kill -KILL "$victim" 2>/dev/null || true; wait "$victim" 2>/dev/null || true
    # Killing its restic first can let the run record an ordinary failure.
    set_status "$command.finished" null; set_status "$command.problems" '[]'
    expect 1; has "$command: the run was killed before it finished"
    expect 0 backup; expect 0 check
done
long_ago="$(date -u -d '40 hours ago' +%Y-%m-%dT%H:%M:%S+00:00)"
set_status last_ok "\"$long_ago\""
expect 1; has "the last complete backup is 40 hours old"
expect 1 check; has "the last complete backup is 40 hours old"
expect 0 backup; expect 0 check; expect 0

# ── M1: restore-test fails when in doubt ──
SESSION_ARCHIVE_FREE_RESERVE=$((1 << 60)) expect 2 restore-test --target "$tmp/r-space"; has "restoring needs"
expect 1; has "restore-test: needs attention"
# damage DESCRIPTION FILE: restic restores correctly, then FILE is damaged.
damage() {
    printf '#!/bin/sh\n"%s" "$@" || exit\n[ "$1" = restore ] || exit 0\nf="$4%s"\n%s\n' "$real" "$1" "$2" >"$tmp/bin/damage"
    chmod +x "$tmp/bin/damage"; rm -rf "$tmp/r-damage"
    SESSION_ARCHIVE_RESTIC="$tmp/bin/damage" expect 1 restore-test --target "$tmp/r-damage"; has "$3"
    expect 1; has "restore-test: needs attention"
}
old="$HOME/.claude/projects/p/old.jsonl"
damage "$old" 'touch -r "$f" "$f.t"; : >"$f"; touch -r "$f.t" "$f"; rm "$f.t"' "size or date differs from the live file: ~/.claude/projects/p/old.jsonl"
damage "$state/staging$t3" 'printf "SQLite format 3\0garbage" >"$f"' "statev2.sqlite: integrity_check"
damage "$state/staging$t3" ': >"$f"' "statev2.sqlite: the copy is missing"
damage "$state/staging/manifest.json" 'rm "$f"' "the list of database copies cannot be read"
# A live file whose dates are older than the snapshot but which was not restored.
set_status backup.ok true
python3 - "$tool" "$HOME" "$tmp/r-ok" <<'PY' || fail "a file missing from the archive was not found"
import importlib.machinery, importlib.util, sys, time
loader = importlib.machinery.SourceFileLoader("sa", sys.argv[1])
sa = importlib.util.module_from_spec(importlib.util.spec_from_loader("sa", loader)); loader.exec_module(sa)
from pathlib import Path
target = Path(sys.argv[3]); live = Path(sys.argv[2]) / ".claude/projects/p/new.jsonl"
copies = {str(Path(sys.argv[2]) / ".t3/userdata/statev2.sqlite") + s for s in ("", *sa.SIDECARS)}
found = []; sa.find_missing(target, copies, time.time() + 60, found); assert found == [], found
sa.under(target, live).unlink()
sa.find_missing(target, copies, time.time() + 60, found)
assert found == ["not in the archive: ~/.claude/projects/p/new.jsonl"], found
PY
# The whole command must report it too. The snapshot is given a later time,
# because files changed within an hour of it are not expected in it.
cat >"$tmp/bin/damage" <<SH
#!/bin/sh
if [ "\$1" = snapshots ]; then
    "$real" "\$@" | sed -E 's/"time":"[^"]*"/"time":"$(date -u -d '3 hours' +%Y-%m-%dT%H:%M:%SZ)"/'
    exit
fi
"$real" "\$@" || exit
[ "\$1" != restore ] || rm "\$4$HOME/.claude/projects/p/new.jsonl" "\$4$HOME/.claude/x.key/a.jsonl"
SH
rm -rf "$tmp/r-damage"
SESSION_ARCHIVE_RESTIC="$tmp/bin/damage" expect 1 restore-test --target "$tmp/r-damage"
has "problems: 2"; has "not in the archive: ~/.claude/x.key/a.jsonl"; has "not in the archive: ~/.claude/projects/p/new.jsonl"
expect 0 restore-test --target "$tmp/r-last"; has "1 databases ok"; expect 0

# ── the only snapshot is too old ──
rm -f "$tmp/repo/$host/snapshots"/*
"$real" -q -r "$tmp/repo/$host" --password-file "$conf/repository.key" --no-cache backup --host "$host" \
    --time "$(date -d '40 days ago' '+%Y-%m-%d %H:%M:%S')" "$HOME/.claude"
expect 1 check; has "the newest snapshot is 9"
echo "PASS: session-archive results"
