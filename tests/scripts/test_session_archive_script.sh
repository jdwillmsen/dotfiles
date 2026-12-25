#!/usr/bin/env bash
# session-archive against a real restic and a repository on disk, with a fake
# home. systemctl is a stub, so no timer of the live user is touched.
# Quoted ~ and $ below are literal text that the tool prints or stores.
# shellcheck disable=SC2016,SC2088
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
tool="$here/home/dot_local/bin/executable_session-archive"
units="$here/home/dot_config/systemd/user"
trigger="$here/home/run_onchange_60-reload-session-archive.sh.tmpl"
fail() { echo "FAIL: $1"; [ $# -gt 1 ] && echo "$2"; exit 1; }
tmp="$(mktemp -d)"
# shellcheck disable=SC2064
trap "touch '$tmp/stop'; kill \$(jobs -p) 2>/dev/null || true; chmod -R u+rwX '$tmp'; rm -rf '$tmp'" EXIT

if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then
    echo "SKIP: session-archive is Linux x86_64 only"; exit 0
fi

mkdir -p "$tmp/bin" "$tmp/home"
cat >"$tmp/bin/systemctl" <<SH
#!/bin/sh
echo "\$*" >>"$tmp/systemctl.log"
[ "\$2" = is-enabled ] && echo disabled
exit 0
SH
chmod +x "$tmp/bin/systemctl"
export PATH="$tmp/bin:$PATH" HOME="$tmp/home" SESSION_ARCHIVE_FREE_RESERVE=0
host="$(hostname -s)"
conf="$HOME/.config/session-archive"
# The limit is far above any normal run: a fault must fail the test, not hang it.
run() { timeout 90 python3 "$tool" "$@"; }
# Runs the tool, expecting an exit code; output lands in $out.
expect() {
    local want=$1 rc=0; shift
    out="$(run "$@" 2>&1)" || rc=$?
    [ "$rc" = "$want" ] || fail "'$*' exited $rc, wanted $want" "$out"
}
has() { grep -qF -- "$1" <<<"$out" || fail "output lacks '$1'" "$out"; }
listing() { run restic ls latest; }

# ── before setup ──
expect 0; has "set up: no"
expect 2 backup; has "not set up"
[ ! -e "$HOME/.local/share/session-archive" ] || fail "restic was downloaded before setup"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=test \
    -keyout "$tmp/ca.key" -out "$tmp/ca.pem" 2>/dev/null
expect 2 setup --server http://127.0.0.1:1 --ca "$tmp/ca.pem"; has "must start with https"
expect 2 setup --server https://127.0.0.1:1 --ca "$tmp/ca.pem"; has "$host.login is missing"
mkdir -p "$conf"; echo login >"$conf/$host.login"
expect 2 setup --server https://127.0.0.1:1 --ca "$tmp/ca.pem"; has "cannot reach"
expect 2 enable; has "no complete backup yet"

# ── a home with sessions, logins and live databases ──
python3 - "$HOME" <<'PY'
import os, sqlite3, sys, time
home = sys.argv[1]
def put(path, text="x\n", age=7200):
    p = os.path.join(home, path); os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f: f.write(text)
    os.utime(p, (time.time() - age,) * 2)
put(".claude/projects/p/old.jsonl", "old session\n", 9 * 86400)
put(".claude/projects/p/new.jsonl", "new session\n")
put(".claude/projects/p/odd [$HOME]*.jsonl", "odd name\n", 8 * 86400)
put(".claude/unknown-new-thing/file", "kept by default\n")
put(".claude/plugins/skip/file"); put(".claude/.credentials.json", "SECRET")
put(".codex/auth.json", "SECRET"); put(".codex/sessions/2026/a.jsonl", "codex\n")
put(".t3/userdata/secrets/key", "SECRET"); put(".t3/userdata/speech/a.wav")
put(".t3/userdata/server-browser/Default/Cookies", "SECRET")
for name in ("mcp-auth.json", "oauth_creds.json", "acp_token.json", "antigravity-oauth-token", "control.key"):
    put(".gemini/antigravity/" + name, "SECRET")
put(".gemini/antigravity/conversations/a.pb"); put(".t3/userdata/logs/provider/a.log", "log\n")
put(".qwen/projects/p/chats/a.jsonl"); put(".vscode-server/data/User/workspaceStorage/w/GitHub.copilot-chat/a.json")
put(".vscode-server/data/User/workspaceStorage/w/other.extension/session", "SECRET")
put(".vscode-server/data/User/workspaceStorage/w/state.vscdb", "SECRET")
put(".vscode-server/data/User/globalStorage/other.extension/token", "SECRET")
put(".claude/sessions/1.2.key", "SECRET")
for name in ("codex-login.log", "codex-login.log.1", "codex-login-2026.log", "acp-login-1.log.1"):
    put(".codex/log/" + name, "SECRET")
put(".codex/log/codex-tui.log")
put(".t3/userdata/providers/a/log/acp-login-20260101_1-2.log", "SECRET")
put(".t3/userdata/providers/a/log/acp-session.log"); put(".t3/userdata/providers/a/cache/acp-auth-state.json", "SECRET")
# A folder can have a login file's name and still hold sessions.
put(".claude/$x [1].key/a.jsonl"); put(".claude/$x [1].key/deep/inner.key/b.jsonl")
put(".claude/$x [1].key/1.2.key", "SECRET"); put(".claude/$x [1].key/deep/inner.key/deep/1.2.key", "SECRET")
put(".claude/$x [1].key/deep/auth.json", "SECRET"); put(".t3/backup-1/old.key/c.jsonl")
put(".t3/backup-3.key/copy3.jsonl"); put(".t3/backup-3.key/auth.json", "SECRET")
put(".vscode-server/data/User/workspaceStorage/w2.key/GitHub.copilot-chat/chat2.json")
# Two tools' folders inside one folder with a login file's name.
for link, real in (("muse", "real.key/m"), ("agent-archive", "real.key/a")):
    put(real + "/in.key/" + link + ".jsonl"); put(real + "/in.key/auth.json", "SECRET")
    os.makedirs(home + "/.local/share", exist_ok=True); os.symlink(home + "/" + real, home + "/.local/share/" + link)
# Names that restic's exclude file cannot hold as they are, next to what they would drop.
put(".claude/nl/beside-nl.jsonl"); put(".claude/nl\nz.key/in-nl.jsonl"); put(".claude/cr\r\nz.key/in-cr.jsonl")
put(".claude/acp-login-a.log /in-space.jsonl"); put(".codex/db/beside-db.jsonl"); put(".codex/space.db", "beside\n")
def db(path, *sql):
    p = os.path.join(home, path); os.makedirs(os.path.dirname(p), exist_ok=True)
    c = sqlite3.connect(p); c.execute("PRAGMA journal_mode=WAL")
    for s in sql: c.execute(s)
    c.commit(); return c
db(".t3/userdata/statev2.sqlite",
   "CREATE TABLE orchestration_v2_projection_threads(thread_id, created_at, deleted_at)",
   "INSERT INTO orchestration_v2_projection_threads VALUES('t1', '2026-01-01T00:00:00.000Z', NULL)").close()
db(".local/share/opencode/opencode.db", "CREATE TABLE session(id, time_created)",
   "INSERT INTO session VALUES('s1', 1000)").close()
db(".cursor/chats/$odd [name]/store.db", "CREATE TABLE a(b)").close()
db(".codex/db\nx/nl.db", "CREATE TABLE a(b)").close(); db(".codex/space.db ", "CREATE TABLE a(b)").close()
db(".codex/state.key/d.db", "CREATE TABLE a(b)").close()
db(".t3/statev2-pre-1.sqlite", "CREATE TABLE a(b)").close()
PY
mkdir -p "$conf" "$tmp/repo"
echo login >"$conf/$host.login"; echo key >"$conf/repository.key"
echo "{\"server\": \"$tmp/repo\"}" >"$conf/config.json"; cp "$tmp/ca.pem" "$conf/ca.crt"
chmod 600 "$conf"/*
expect 2 check
expect 0 restic version
# setup creates the repository; here the address is a path, which setup refuses.
restic_bin="${SESSION_ARCHIVE_RESTIC:-$(echo "$HOME"/.local/share/session-archive/restic-*)}"
"$restic_bin" -q -r "$tmp/repo/$host" --password-file "$conf/repository.key" init

mv "$tmp/repo/$host/config" "$tmp/config"
expect 2 backup; has "Fatal: repository does not exist"
mv "$tmp/config" "$tmp/repo/$host/config"

chmod 644 "$conf/repository.key"
expect 2 backup; has "can be read by other users"
chmod 600 "$conf/repository.key"

# ── a clean backup, with a writer holding uncheckpointed rows ──
python3 - "$HOME" "$tmp" <<'PY' &
import os, sqlite3, sys, time
c = sqlite3.connect(sys.argv[1] + "/.t3/userdata/statev2.sqlite")
c.execute("PRAGMA wal_autocheckpoint=0")
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES('t2', '2026-01-02T00:00:00.000Z', NULL)")
c.commit(); open(sys.argv[2] + "/ready", "w").close()
while not os.path.exists(sys.argv[2] + "/stop"): time.sleep(0.1)
PY
writer=$!
while [ ! -e "$tmp/ready" ]; do sleep 0.1; done
expect 0 backup; has "backup: ok"
files="$(listing)"
for f in .claude/projects/p/new.jsonl .claude/unknown-new-thing/file .codex/sessions/2026/a.jsonl \
    .t3/userdata/logs/provider/a.log .qwen/projects/p/chats/a.jsonl workspaceStorage/w/GitHub.copilot-chat/a.json \
    .t3/statev2-pre-1.sqlite "/staging$HOME/.t3/userdata/statev2.sqlite" 'odd [$HOME]*.jsonl' \
    "/staging$HOME/.cursor/chats/\$odd [name]/store.db" codex-tui.log acp-session.log \
    '.claude/$x [1].key/a.jsonl' '.claude/$x [1].key/deep/inner.key/b.jsonl' .t3/backup-1/old.key/c.jsonl \
    "/staging$HOME/.codex/state.key/d.db" copy3.jsonl chat2.json in.key/muse.jsonl in.key/agent-archive.jsonl \
    beside-nl.jsonl in-nl.jsonl in-cr.jsonl in-space.jsonl beside-db.jsonl; do
    grep -qF -- "$f" <<<"$files" || fail "not archived: $f" "$files"
done
paths="$(grep "^/" <<<"$files")"
for f in auth.json .credentials.json oauth_creds.json acp_token.json antigravity-oauth-token control.key \
    /secrets plugins speech server-browser other.extension state.vscdb 1.2.key codex-login acp-login-1.log.1 acp-login-20260101 acp-auth-state.json "$HOME/.t3/userdata/statev2.sqlite-wal"; do
    ! grep -F -- "$f" <<<"$paths" || fail "must not be archived: $f"
done
! grep -xF "$HOME/.cursor/chats/\$odd [name]/store.db" <<<"$paths" || fail "raw database archived too"
grep -qxF "$HOME/.codex/space.db" <<<"$paths" || fail "a file beside a database whose name ends in a space was left out"
! grep -xF "$HOME/.codex/space.db " <<<"$paths" || fail "raw database archived too"
[ -z "$(ls -A "$HOME/.local/state/session-archive/staging" 2>/dev/null)" ] || fail "database copies left on disk"
[ "$(stat -c %a "$HOME/.local/state/session-archive/status.json")" = 600 ] || fail "status file mode"
run restic dump latest "$HOME/.local/state/session-archive/staging$HOME/.t3/userdata/statev2.sqlite" >"$tmp/copy.db"
[ "$(python3 -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('select count(*) from orchestration_v2_projection_threads').fetchone()[0])" "$tmp/copy.db")" = 2 ] \
    || fail "rows still in the -wal file are missing from the copy"
touch "$tmp/stop"; wait "$writer"

# ── restore ──
expect 0 restore-test --target "$tmp/restore"; has "restore-test: ok"; has "6 databases ok"
expect 2 restore-test --target "$tmp/restore"; has "not empty"
echo tampered >"$HOME/.claude/projects/p/old.jsonl.tmp"
touch -r "$HOME/.claude/projects/p/old.jsonl" "$HOME/.claude/projects/p/old.jsonl.tmp"
printf 'OLD session\n' >"$tmp/x"; touch -r "$HOME/.claude/projects/p/old.jsonl" "$tmp/x"
cp -p "$HOME/.claude/projects/p/old.jsonl" "$tmp/keep"; cp -p "$tmp/x" "$HOME/.claude/projects/p/old.jsonl"
expect 1 restore-test --target "$tmp/restore2"; has "differs from the live file"
cp -p "$tmp/keep" "$HOME/.claude/projects/p/old.jsonl"; rm "$HOME/.claude/projects/p/old.jsonl.tmp"

# ── monthly check ──
# It ignores files newer than an hour before the snapshot, which the fixture respects.
expect 0 check; has "check: ok"; has "claude: ok"; has "t3: ok"; has "newest session found"
echo late >"$HOME/.claude/projects/p/missed.jsonl"; touch -d '90 minutes ago' "$HOME/.claude/projects/p/missed.jsonl"
expect 1 check; has "claude: the newest session is not in the archive"
rm "$HOME/.claude/projects/p/missed.jsonl"

# ── faults are reported, and the rest is still uploaded ──
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$HOME/.claude/projects/p/new.jsonl"
    expect 1 backup; has "backup: partial"; has "not read: ~/.claude/projects/p/new.jsonl"
    chmod 600 "$HOME/.claude/projects/p/new.jsonl"
fi
printf 'SQLite format 3\0garbage' >"$HOME/.codex/broken.sqlite"
expect 1 backup; has "~/.codex/broken.sqlite: "
files="$(listing)"
grep -qx "$HOME/.codex/broken.sqlite" <<<"$files" || fail "a database that cannot be copied must be archived as it is"
rm "$HOME/.codex/broken.sqlite"
mv "$HOME/.codex" "$tmp/codex"
expect 1 backup; has "directory is gone: ~/.codex"
mv "$tmp/codex" "$HOME/.codex"

# ── a tool that was removed on purpose ──
expect 0 backup
expect 2 accept-removal "$HOME/.t3/userdata"; has "~/.t3/userdata still exists"
mv "$HOME/.t3/userdata" "$tmp/userdata"
expect 1 backup; has "directory is gone: ~/.t3/userdata"; has "t3: its database is gone"
expect 1 backup; has "directory is gone: ~/.t3/userdata"
expect 2 accept-removal "$HOME/.grok"; has "~/.grok is not reported as gone"
mv "$HOME/.t3" "$tmp/t3"
expect 2 accept-removal "$HOME/.t3"; has "~/.t3 is not reported as gone"
mv "$tmp/t3" "$HOME/.t3"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$HOME/.t3"
    expect 2 accept-removal "$HOME/.t3/userdata"; has "~/.t3/userdata still exists or cannot be looked at"
    chmod 700 "$HOME/.t3"
fi
expect 0 accept-removal "$HOME/.t3/userdata"; has "accepted: ~/.t3/userdata"
expect 0 backup
expect 0 restore-test --target "$tmp/restore3"
expect 0 check; expect 0; has "removal accepted: ~/.t3/userdata, 20"
expect 2 accept-removal "$HOME/.t3/userdata"
mv "$tmp/userdata" "$HOME/.t3/userdata"
expect 0; ! grep -F "removal accepted" <<<"$out" || fail "status shows a removal of something that is back"
expect 0 backup
mv "$HOME/.t3/userdata" "$tmp/userdata"
expect 0; ! grep -F "removal accepted" <<<"$out" || fail "an old removal was accepted again"
expect 1 backup; has "directory is gone: ~/.t3/userdata"
mv "$tmp/userdata" "$HOME/.t3/userdata"
expect 0 backup
rm -r "$HOME/.vscode-server/data/User/workspaceStorage/w"
expect 0 backup

SESSION_ARCHIVE_FREE_RESERVE=$((1 << 60)) expect 1 backup; has "not enough free disk space"
expect 1; has "backup: needs attention"; has "last complete backup: 20"
expect 0 backup

# ── a run that is stopped is recorded as failed ──
cat >"$tmp/bin/slow-restic" <<SH
#!/bin/sh
[ -e "$HOME/.local/state/session-archive/staging" ] && echo early >"$tmp/early"
echo up >"$tmp/up"; exec sleep 30
SH
chmod +x "$tmp/bin/slow-restic"
SESSION_ARCHIVE_RESTIC="$tmp/bin/slow-restic" python3 "$tool" backup >/dev/null 2>&1 &
stopped=$!
while [ ! -s "$tmp/up" ]; do sleep 0.1; done
[ ! -e "$tmp/early" ] || fail "databases were copied before the server answered"
kill -TERM "$stopped"; wait "$stopped" && fail "a stopped run exited 0"
expect 1; has "stopped: SystemExit(143)"
expect 0 backup

# ── nothing here can remove history ──
for c in forget prune rewrite "repair snapshots" init ""; do
    # shellcheck disable=SC2086
    expect 2 restic $c; has "not allowed"
done
! grep -nE '"(forget|prune|rewrite)"' "$tool" || fail "the client must not name a command that removes history"

# ── timers ──
expect 0 enable
expect 0 disable
grep -qx -- "--user stop session-archive-backup.service session-archive-check.service" "$tmp/systemctl.log" \
    || fail "disable must stop a running backup and check"
grep -q -- "--user enable --now session-archive-backup.timer session-archive-check.timer" "$tmp/systemctl.log" || fail "enable"
for u in backup check; do
    grep -qx "ExecStart=%h/.local/bin/session-archive $u" "$units/session-archive-$u.service" || fail "$u ExecStart"
    grep -qx 'ConditionPathExists=%h/.config/session-archive/config.json' "$units/session-archive-$u.service" \
        || fail "$u must do nothing on a machine that is not set up"
    grep -qx 'Persistent=true' "$units/session-archive-$u.timer" || fail "$u timer must catch up"
done
! grep -E '^[^#]*systemctl .*(enable|start)( |$)' "$trigger" || fail "chezmoi apply must not start the archive"
if command -v systemd-analyze >/dev/null 2>&1; then
    mkdir -p "$HOME/.local/bin"; cp "$tool" "$HOME/.local/bin/session-archive"
    verify="$(systemd-analyze verify --user "$units"/session-archive-*.{service,timer} 2>&1)" || fail "units" "$verify"
fi
shellcheck -s bash "$trigger"
echo "PASS: session-archive"
