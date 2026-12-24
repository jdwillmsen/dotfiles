#!/usr/bin/env bash
# session-archive when the server, a database or a file cannot be read: each case
# must end in a problem and a non-zero exit, never in "ok". Uses a real restic
# and a small HTTPS server that asks for a login and refuses deletes.
# $tmp, $conf and the like come from the sourced file.
# shellcheck disable=SC1091,SC2016,SC2088,SC2154
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
tool="$here/home/dot_local/bin/executable_session-archive"
. "$here/tests/session_archive_lib.sh"

# ── an HTTPS server with the parts of the restic protocol that are used here ──
cat >"$tmp/server.py" <<'PY'
import base64, http.server, os, re, ssl, sys
root, cert, key, ready, user, password = sys.argv[1:]
want = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def answer(self, code, body=b"", kind="application/octet-stream", size=None):
        self.send_response(code); self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body) if size is None else size)); self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def handle_any(self):
        data = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.headers.get("Authorization") != want: return self.answer(401)
        path, _, query = self.path.partition("?")
        if ".." in path or not path.startswith(f"/{user}/"): return self.answer(403)
        p = root + path
        if self.command == "POST":
            if "create=true" in query:
                for d in ("data", "index", "keys", "locks", "snapshots"): os.makedirs(p + d, exist_ok=True)
                return self.answer(200)
            if os.path.exists(p): return self.answer(403)
            with open(p, "wb") as f: f.write(data)
            return self.answer(200)
        if self.command == "DELETE":
            if "/locks/" not in path: return self.answer(403)
            if os.path.exists(p): os.unlink(p)
            return self.answer(200)
        if path.endswith("/"):
            import json
            names = os.listdir(p) if os.path.isdir(p) else []
            rows = [{"name": n, "size": os.path.getsize(p + n)} for n in names]
            return self.answer(200, json.dumps(rows).encode(), "application/vnd.x.restic.rest.v2")
        if not os.path.isfile(p): return self.answer(404)
        body = open(p, "rb").read()
        m = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
        if m:
            part = body[int(m[1]):int(m[2]) + 1 if m[2] else None]
            return self.answer(206, part)
        self.answer(200, body)
    do_GET = do_HEAD = do_POST = do_DELETE = handle_any
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(cert, key)
s.socket = c.wrap_socket(s.socket, server_side=True)
with open(ready + ".tmp", "w") as f: f.write(str(s.server_address[1]))
os.rename(ready + ".tmp", ready); s.serve_forever()
PY
for ca in good other; do
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj "/CN=$ca ca" \
        -keyout "$tmp/$ca.key" -out "$tmp/$ca.pem" 2>/dev/null
done
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=server \
    -keyout "$tmp/server.key" -out "$tmp/server.csr" 2>/dev/null
openssl x509 -req -in "$tmp/server.csr" -CA "$tmp/good.pem" -CAkey "$tmp/good.key" -CAcreateserial -days 1 \
    -extfile <(echo "subjectAltName=IP:127.0.0.1") -out "$tmp/server.pem" 2>/dev/null
mkdir -p "$tmp/served" "$conf"
python3 "$tmp/server.py" "$tmp/served" "$tmp/server.pem" "$tmp/server.key" "$tmp/port" "$host" right &
await "$tmp/port"; url="https://127.0.0.1:$(cat "$tmp/port")"

# ── setup over TLS ──
echo right >"$conf/$host.login"; chmod 600 "$conf/$host.login"
SECONDS=0
expect 2 setup --server "$url" --ca "$tmp/other.pem"; has "certificate"
[ ! -e "$conf/config.json" ] || fail "a refused server was saved"
echo wrong >"$conf/$host.login"
expect 2 setup --server "$url" --ca "$tmp/good.pem"; has "refused this machine's login (401)"
[ "$SECONDS" -lt 30 ] || fail "setup took ${SECONDS}s to refuse a server"
echo right >"$conf/$host.login"
expect 0 setup --server "$url" --ca "$tmp/good.pem"; has "created: repository"
expect 0 setup --server "$url" --ca "$tmp/good.pem"; has "this machine's key opens it"
expect 1; has "no complete backup yet"

# ── a clean run over TLS ──
sessions
expect 0 backup; has "backup: ok"; has "databases: 1 copied in"; has "deleted while the backup ran: 0 files"
expect 0 check; expect 0 restore-test --target "$tmp/r-ok"; expect 0
real="$(echo "$HOME"/.local/share/session-archive/restic-*)"

# ── the certificate is checked on every run, not only in setup ──
cp "$conf/ca.crt" "$tmp/ca.keep"; cp "$tmp/other.pem" "$conf/ca.crt"
rc=0; out="$(timeout 5 python3 "$tool" restic cat config --no-cache 2>&1)" || rc=$?
[ "$rc" != 0 ] || fail "a server signed by another authority was accepted" "$out"
cp "$tmp/ca.keep" "$conf/ca.crt"
expect 0 restic cat config --no-cache

# ── H1: databases that are locked, stuck or damaged ──
hold_lock() {
    rm -f "$tmp/locked" "$tmp/release"
    python3 - "$HOME/.codex/locked.sqlite" "$tmp" <<'PY' &
import os, sqlite3, sys, time
os.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True)
c = sqlite3.connect(sys.argv[1], isolation_level=None)
c.execute("CREATE TABLE IF NOT EXISTS a(b)"); c.execute("BEGIN EXCLUSIVE")
open(sys.argv[2] + "/locked", "w").close()
while not os.path.exists(sys.argv[2] + "/release"): time.sleep(0.1)
PY
    holder=$!; await "$tmp/locked"
}
hold_lock
SECONDS=0
SESSION_ARCHIVE_COPY_SECONDS=3 expect 1 backup
has "backup: partial"; has "~/.codex/locked.sqlite: copy failed: not finished after 3 s"
[ "$SECONDS" -lt 30 ] || fail "a locked database held the backup for ${SECONDS}s"
expect 1 restore-test --target "$tmp/r-locked"
has "~/.codex/locked.sqlite: not copied by the backup"; has "not from a complete backup"
python3 "$tool" backup >/dev/null 2>&1 & stuck=$!
for _ in $(seq 100); do pgrep -P "$stuck" -f _copy-db >/dev/null && break; sleep 0.1; done
SECONDS=0; kill -TERM "$stuck"; wait "$stuck" && fail "a stopped run exited 0"
[ "$SECONDS" -lt 5 ] || fail "a run waiting for a lock ignored SIGTERM for ${SECONDS}s"
touch "$tmp/release"; wait "$holder"; rm -r "$HOME/.codex"
set_status known_roots '[".claude", ".t3/userdata"]'

# quick_check sees a broken page. An index that disagrees with its table passes
# quick_check, so only integrity_check can find it.
python3 - "$HOME" <<'PY'
import sqlite3, sys
def make(name, fill):
    p = f"{sys.argv[1]}/.claude/{name}"; c = sqlite3.connect(p)
    c.execute("CREATE TABLE a(b)"); c.execute("CREATE INDEX i ON a(b)")
    c.executemany("INSERT INTO a VALUES(?)", [(fill % n,) for n in range(400)]); c.commit(); c.close()
    return p
p = make("page.db", "x%0200d"); d = bytearray(open(p, "rb").read()); d[8 * 4096:8 * 4096 + 200] = b"\xff" * 200
open(p, "wb").write(d)
p = make("index.db", "needle%04d"); d = open(p, "rb").read(); at = d.index(b"needle0007")
open(p, "wb").write(d[:at] + b"noodle" + d[at + 6:])
PY
expect 1 backup; has "~/.claude/page.db: quick_check"
rm "$HOME/.claude/page.db"
expect 0 backup
expect 1 restore-test --target "$tmp/r-index"; has "~/.claude/index.db: integrity_check"
rm "$HOME/.claude/index.db"
expect 0 backup; expect 0 restore-test --target "$tmp/r-again"; expect 0

# ── M2: the copy is paced, and a busy writer cannot make it start again ──
python3 - "$HOME/.claude/big.db" "$tmp" <<'PY' &
import os, sqlite3, sys, time
c = sqlite3.connect(sys.argv[1], isolation_level=None); c.execute("PRAGMA journal_mode=WAL")
c.execute("CREATE TABLE a(b)"); c.execute("BEGIN")
for _ in range(80): c.execute("INSERT INTO a VALUES(randomblob(1000000))")
c.execute("COMMIT"); open(sys.argv[2] + "/busy", "w").close()
while not os.path.exists(sys.argv[2] + "/calm"):
    c.execute("INSERT INTO a VALUES(1)"); time.sleep(0.005)
PY
busy=$!; await "$tmp/busy"
SESSION_ARCHIVE_COPY_SECONDS=20 expect 0 backup
seconds="$(sed -n 's/^databases: .* copied in \([0-9]*\) s$/\1/p' <<<"$out")"
[ "$seconds" -ge 2 ] || fail "80 MB were copied in ${seconds}s, which is not paced" "$out"
touch "$tmp/calm"; wait "$busy"; rm "$HOME"/.claude/big.db*

# ── H2: unreadable is not deleted ──
if [ "$(id -u)" != 0 ]; then
    chmod 600 "$HOME/.claude/projects/p"
    expect 1 backup; has "not read: ~/.claude/projects/p/new.jsonl"
    chmod 700 "$HOME/.claude/projects/p"
fi
cat >"$tmp/bin/vanish" <<SH
#!/bin/sh
[ "\$1" = backup ] && echo '{"message_type":"error","error":{"message":"gone"},"during":"scan","item":"$HOME/.claude/gone"}' >&2
exec "$real" "\$@"
SH
chmod +x "$tmp/bin/vanish"
SESSION_ARCHIVE_RESTIC="$tmp/bin/vanish" expect 0 backup; has "deleted while the backup ran: 1 files"

echo "PASS: session-archive faults"
