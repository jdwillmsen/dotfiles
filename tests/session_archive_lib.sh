# shellcheck shell=bash disable=SC2016,SC2034,SC2154
# Shared by the session-archive fault tests: a fake home, a stub systemctl and
# a few helpers. Sourced, after $tool is set.
fail() { echo "FAIL: $1"; [ $# -gt 1 ] && echo "$2"; exit 1; }
if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then
    echo "SKIP: session-archive is Linux x86_64 only"; exit 0
fi

tmp="$(mktemp -d)"
cleanup() {
    # shellcheck disable=SC2046
    kill $(jobs -p) 2>/dev/null || true
    chmod -R u+rwX "$tmp"; rm -rf "$tmp"
}
trap cleanup EXIT
mkdir -p "$tmp/bin" "$tmp/home"
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/systemctl"; chmod +x "$tmp/bin/systemctl"
export PATH="$tmp/bin:$PATH" HOME="$tmp/home" SESSION_ARCHIVE_FREE_RESERVE=0 PYTHONDONTWRITEBYTECODE=1
host="$(hostname -s)"; conf="$HOME/.config/session-archive"; state="$HOME/.local/state/session-archive"
# The limit is far above any normal run: a fault must fail the test, not hang it.
run() { timeout 90 python3 "$tool" "$@"; }
expect() {
    local want=$1 rc=0; shift
    out="$(run "$@" 2>&1)" || rc=$?
    [ "$rc" = "$want" ] || fail "'$*' exited $rc, wanted $want" "$out"
}
has() { grep -qF -- "$1" <<<"$out" || fail "output lacks '$1'" "$out"; }
await() { local i; for i in $(seq 200); do [ -e "$1" ] && return; sleep 0.1; done; fail "timed out waiting for $1 ($i)"; }
# set_status KEY VALUE: a dotted key in the status file; the value is JSON.
set_status() {
    python3 - "$state/status.json" "$1" "$2" <<'PY'
import json, sys
path, key, value = sys.argv[1:]; d = node = json.load(open(path)); *parents, last = key.split(".")
for p in parents: node = node[p]
node[last] = json.loads(value); json.dump(d, open(path, "w"))
PY
}

# A few sessions and one live database.
sessions() {
python3 - "$HOME" <<'PY'
import os, sqlite3, sys, time
home = sys.argv[1]
def put(path, text, days):
    p = os.path.join(home, path); os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f: f.write(text)
    os.utime(p, (time.time() - days * 86400,) * 2)
put(".claude/projects/p/old.jsonl", "old session\n", 9); put(".claude/projects/p/new.jsonl", "new session\n", 1)
def db(path, *sql):
    p = os.path.join(home, path); os.makedirs(os.path.dirname(p), exist_ok=True)
    c = sqlite3.connect(p); c.execute("PRAGMA journal_mode=WAL")
    for s in sql: c.execute(s)
    c.commit(); c.close()
db(".t3/userdata/statev2.sqlite",
   "CREATE TABLE orchestration_v2_projection_threads(thread_id, created_at, deleted_at)",
   "INSERT INTO orchestration_v2_projection_threads VALUES('t1', '2026-01-01T00:00:00.000Z', NULL)")
PY
t3="$HOME/.t3/userdata/statev2.sqlite"
}
