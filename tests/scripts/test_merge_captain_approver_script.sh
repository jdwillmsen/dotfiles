#!/usr/bin/env bash
# Covers executable_merge-captain and its shipped merge-captain.toml. Both are named here because agent-propose picks
# a changed file's tests by searching each test for the name, and does not follow the sourced harness.
# shellcheck disable=SC2015,SC2016  # `A && B || fail` exits; fixtures are deliberately unexpanded
# shellcheck disable=SC2034,SC2154  # variables cross the sourced harness, which lint does not follow
set -euo pipefail
# shellcheck disable=SC1091  # dynamic path resolved at runtime
. "$(cd "$(dirname "$0")/.." && pwd)/merge_captain_lib.sh"

# ── The approver App: the captain approves as a separate identity, on the reviewed commit only ──
# The App's key is a throwaway generated here; no credential-shaped literal exists in this file. The gh stub verifies
# the JWT (claims and RS256 signature) against the matching public key before it hands out an installation token.
APP_ID=424242
INST_ID=7070707
GS="gh""s_"
# GitHub's installation tokens are now ~380 characters and carry "." and "-", so the stub mints that shape.
INST_TOKEN="${GS}$(printf 'Inst-allation.Token_%.0s' $(seq 19))00"
openssl genrsa -out "$tmp/app_key.pem" 2048 2>/dev/null
openssl rsa -in "$tmp/app_key.pem" -pubout -out "$tmp/app_pub.pem" 2>/dev/null
export STUB_PUB="$tmp/app_pub.pem"
STUB_NOW_EPOCH="$(date -u -d "$NOW" +%s)"
export STUB_NOW_EPOCH
openssl genrsa -out "$tmp/other_key.pem" 2048 2>/dev/null
cat >"$bin/openssl" <<'SH'
#!/usr/bin/env bash
# A recording stand-in for openssl; with swap_key present it replaces the key file just before signing.
echo "$*" >>"$STUB_DIR/openssl.log"
echo "$PATH" >>"$STUB_DIR/openssl.path"
if [ -e "$STUB_DIR/swap_key" ]; then mv -f "$STUB_DIR/other.copy" "$(cat "$STUB_DIR/swap_key")"; fi
exec /usr/bin/openssl "$@"
SH
chmod +x "$bin/openssl"
cat >"$tmp/apisrv.py" <<'PY'
import base64, hashlib, http.server, json, os, subprocess, sys, tempfile
S = os.environ["STUB_DIR"]


def rd(name, default=None):
    p = f"{S}/{name}"
    return open(p).read() if os.path.exists(p) else default


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, obj=None):
        body = json.dumps(obj).encode() if obj is not None else b""
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def note(self, body):
        auth = self.headers.get("Authorization", "")
        with open(f"{S}/api.log", "a") as f:
            f.write(json.dumps({"method": self.command, "path": self.path, "body": body,
                                "auth_sha": hashlib.sha256(auth.encode()).hexdigest()}) + "\n")

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.loads(raw) if raw else None
        self.note(body)
        if self.path != f"/app/installations/{rd('installation_id')}/access_tokens":
            return self.send(404, {})
        jwt = self.headers.get("Authorization", "").removeprefix("Bearer ")
        os.makedirs(f"{S}/realtokens", exist_ok=True)
        open(f"{S}/realtokens/jwt", "w").write(jwt)
        if rd("mint_fail") is not None:
            return self.send(401, {"message": "bad credentials " + jwt})
        head, payload, sig = jwt.split(".")
        b = lambda t: base64.urlsafe_b64decode(t + "=" * (-len(t) % 4))
        now = int(rd("now_epoch"))
        ok = json.loads(b(head)) == {"alg": "RS256", "typ": "JWT"} and json.loads(b(payload)) == {
            "iat": now - 60, "exp": now + 540, "iss": int(rd("app_id"))}
        with tempfile.TemporaryDirectory() as d:
            open(f"{d}/sig", "wb").write(b(sig))
            ok = ok and subprocess.run(["openssl", "dgst", "-sha256", "-verify", os.environ["STUB_PUB"], "-signature", f"{d}/sig"],
                                       input=f"{head}.{payload}".encode(), capture_output=True).returncode == 0
        if not ok:
            return self.send(401, {"message": "Bad credentials"})
        if body != {"repositories": [rd("mint_repo", "live")], "permissions": {"pull_requests": "write"}}:
            return self.send(422, {"message": "unexpected scope"})
        with open(f"{S}/minted", "a") as f:
            f.write("1\n")
        self.send(201, {"token": rd("realtokens/inst_token"), "expires_at": "2026-10-23T21:00:00Z"})

    def do_DELETE(self):
        self.note(None)
        if self.path == "/installation/token" and self.headers.get("Authorization") == "Bearer " + rd("realtokens/inst_token", ""):
            with open(f"{S}/revoked", "a") as f:
                f.write("1\n")
            return self.send(204)
        self.send(401, {})


srv = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(srv.server_port))
srv.serve_forever()
PY
export no_proxy=127.0.0.1 NO_PROXY=127.0.0.1
python3 -I "$tmp/apisrv.py" "$tmp/api.port" &
API_PID=$!
for _ in $(seq 1 50); do [ -s "$tmp/api.port" ] && break; sleep 0.1; done
[ -s "$tmp/api.port" ] || fail "the stub API did not start"
APIURL="http://127.0.0.1:$(cat "$tmp/api.port")"
KEYBODY="$(sed -n 2p "$tmp/app_key.pem")"
[ "${#KEYBODY}" -ge 32 ] || fail "the throwaway key has no body line to search for"
mkapp() {  # the App's files exactly as `auth-app` leaves them, and what the stub must hand out
    mkdir -p "$TOKDIR" "$S/realtokens"
    chmod 700 "$TOKDIR"
    cp "$tmp/app_key.pem" "$TOKDIR/approver.key"
    chmod 600 "$TOKDIR/approver.key"
    printf '{"app_id":"%s","installation_id":"%s","saved_at":"2026-10-01T00:00:00Z"}\n' "$APP_ID" "$INST_ID" >"$TOKDIR/approver.json"
    chmod 600 "$TOKDIR/approver.json"
    printf '%s' "$APP_ID" >"$S/app_id"
    printf '%s' "$INST_ID" >"$S/installation_id"
    printf '%s' "$INST_TOKEN" >"$S/realtokens/inst_token"
    printf '%s' "$STUB_NOW_EPOCH" >"$S/now_epoch"
}
newcase_app() { APPROVER=1 newcase "$@"; mkapp; }
apr_pr() {  # N tier [fx pr args...]: held by the ruleset for one approval, with its review queued from R1 up
    local n="$1" tier="$2"
    shift 2
    fx pr "$n" reviewDecision=REVIEW_REQUIRED mergeStateStatus=BLOCKED "$@"
    if [ "$tier" = R0 ]; then
        fx class "$n" R0 tags=docs reasons=docs:R0:README.md
    else
        fx class "$n" "$tier"
        fx pace 1 lane=claude-sonnet provider=claudeAgent model=claude-sonnet-5-5
        fx rev claude 1 approve
    fi
}
posts() { if [ -s "$S/reviews_posted.jsonl" ]; then wc -l <"$S/reviews_posted.jsonl"; else echo 0; fi; }
no_app_activity() {  # nothing was minted, posted or merged
    [ ! -e "$S/minted" ] && [ "$(posts)" = 0 ] && [ "$(count '^pr merge' "$S/gh.log")" = 0 ] ||
        fail "$1: the App was used or a merge happened" "$(cat "$S/gh.log")"
}
app_strays() {  # files holding the key body, an installation token or the JWT, other than the fixtures that are meant to
    grep -rlF --exclude-dir=tokens --exclude-dir=realtokens --exclude=app_key.pem --exclude=src.pem --exclude=merge_fail \
        -e "$KEYBODY" -e "$INST_TOKEN" ${1:+-e "$1"} "$tmp" || true
}
head_of() { printf '%040x' "$1"; }

# Approval happens on the reviewed head only, after the tier's review, before the merge, as the App.
newcase_app
apr_pr 30 R1
want 0 run
expect 30 merged "review approve by claude-sonnet; approved by merge-captain-approver"
[ "$(posts)" = 1 ] || fail "exactly one approval expected" "$(cat "$S/reviews_posted.jsonl" 2>/dev/null)"
python3 -I - "$S/reviews_posted.jsonl" "$(head_of 30)" "$(sha "$INST_TOKEN")" <<'PY' || fail "approval content" "$(cat "$S/reviews_posted.jsonl")"
import json, sys
row = json.loads(open(sys.argv[1]).readline())
f = row["fields"]
assert row["pr"] == "30" and f["event"] == "APPROVE" and f["commit_id"] == sys.argv[2], row
assert f["body"] == f"merge-captain approval: tier R1, reviewer lane claude-sonnet, sha {sys.argv[2]}", f["body"]
assert row["token_sha"] == sys.argv[3], "the approval was not made with the installation token"
PY
[ "$(wc -l <"$S/minted")" = 1 ] && [ "$(wc -l <"$S/revoked")" = 1 ] || fail "one installation token per approval, revoked after it"
python3 -I - "$S/api.log" "$(sha "$INST_TOKEN")" <<'PY' || fail "token exchange content" "$(cat "$S/api.log")"
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert [r["method"] for r in rows] == ["POST", "DELETE"], rows
assert rows[0]["body"] == {"repositories": ["live"], "permissions": {"pull_requests": "write"}}, rows[0]
PY
! grep -qE 'Bearer|access_tokens|Authorization' "$S/gh.log" || fail "a JWT or exchange went through gh" "$(grep -E 'Bearer|access_tokens' "$S/gh.log")"
review_line="$(grep -n '^api -X POST repos/acme/live/pulls/30/reviews ' "$S/gh.log" | cut -d: -f1)"
merge_line="$(grep -n '^pr merge 30 ' "$S/gh.log" | cut -d: -f1)"
[ -n "$review_line" ] && [ -n "$merge_line" ] && [ "$review_line" -lt "$merge_line" ] || fail "approve before merge" "$(cat "$S/gh.log")"
grep -qx "pr merge 30 --repo acme/live --rebase --match-head-commit $(head_of 30)" "$S/gh.log" || fail "merge not pinned to the approved head"
python3 -I - "$S/gh.calls" "$(sha "$DEFAULT_TOKEN")" <<'PY' || fail "the merge must run as the captain's own identity, not the App"
import json, sys
for line in open(sys.argv[1]):
    c = json.loads(line)
    if c["argv"][:2] == ["pr", "merge"]:
        assert c["gh_token_sha"] == sys.argv[2], c
PY
python3 -I - "$STATE/approvals.jsonl" "$(head_of 30)" "$S/reviews_posted.jsonl" <<'PY' || fail "approval ledger" "$(cat "$STATE/approvals.jsonl")"
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert [r["status"] for r in rows] == ["attempted", "confirmed"], rows
for row in rows:
    assert {k: row[k] for k in ("repo", "pr", "head", "tier", "lane")} == {"repo": "acme/live", "pr": 30, "head": sys.argv[2], "tier": "R1", "lane": "claude-sonnet"}, row
    assert row["at"], row
assert rows[1]["review_id"] == 1, rows
# The attempt was on file before the review was posted.
post = json.loads(open(sys.argv[3]).readline())
assert post["ledger_at_post"] == ["attempted"], post
PY
[ "$(mode_of "$STATE/approvals.jsonl")" = 600 ] || fail "the approval ledger must be 0600"
# gh and openssl run with a fixed PATH, not the caller's (the test's own is /usr/bin:/bin).
python3 -I - "$S/gh.calls" "$S/openssl.path" <<'PY' || fail "a credential-handling child ran with the caller's PATH"
import json, sys
paths = {json.loads(line)["path"] for line in open(sys.argv[1])} | {line.strip() for line in open(sys.argv[2])}
assert paths == {"/usr/local/bin:/usr/bin:/bin"}, paths
PY
# Neither the key, the installation token nor the JWT is in any output, state, log or stub file.
[ -s "$S/realtokens/jwt" ] || fail "the stub never saw a JWT"
[ -z "$(app_strays "$(cat "$S/realtokens/jwt")")" ] || fail "key material or a token was written outside its file" "$(app_strays "$(cat "$S/realtokens/jwt")")"
! grep -rqF -- "$(cat "$S/realtokens/jwt")" "$STATE" "$out" "$err" || fail "the JWT reached state, output or logs"
mc status
grep -q '^  state: ready$' "$out" || fail "status of a ready approver" "$(cat "$out")"
grep -q '^  approvals_last_hour: 1$' "$out" && grep -q '^  max_approvals_per_hour: 4$' "$out" || fail "status approval counts" "$(cat "$out")"

# R0 needs no review: the body says so, and the approval still pins the head.
newcase_app
apr_pr 31 R0
want 0 run
expect 31 merged "approved by merge-captain-approver"
grep -q "\"body\": \"merge-captain approval: tier R0, no review required (R0), sha $(head_of 31)\"" "$S/reviews_posted.jsonl" ||
    fail "R0 approval body" "$(cat "$S/reviews_posted.jsonl")"
grep -q '"lane": "no review required (R0)"' "$STATE/approvals.jsonl" || fail "R0 approval ledger lane" "$(cat "$STATE/approvals.jsonl")"

# A risk label raised while the review runs stops the App's approval too.
newcase_app
apr_pr 39 R1
echo 1 >"$S/raise_after_review_39"
want 0 run
expect 39 waiting "risk label raised during the run"
no_app_activity "a raise during the review"

# A review that found problems is never followed by an approval.
newcase_app
fx pr 32 reviewDecision=REVIEW_REQUIRED mergeStateStatus=BLOCKED
fx class 32 R1
fx pace 1 lane=claude-sonnet provider=claudeAgent model=claude-sonnet-5-5
fx rev claude 1 changes
want 0 run
expect 32 blocked "review changes"
no_app_activity "changes review"

# No approval where it is not allowed.
newcase_app
fx pr 33 reviewDecision=REVIEW_REQUIRED mergeStateStatus=BLOCKED
fx class 33 R3 reasons=infra:R3:deploy/x
want 0 run
expect 33 needs-human
no_app_activity "R3"
newcase_app
fx pr 34 'author={"login":"stranger","is_bot":false}' reviewDecision=REVIEW_REQUIRED mergeStateStatus=BLOCKED
fx class 34 R0 tags=docs
want 0 run
expect 34 skipped author-not-allowed
no_app_activity "unlisted author"
APPROVER=1 newcase
mkapp
sed -i 's|^allow = \[|allow = ["merge-captain-approver[bot]", |' "$CFG"
apr_pr 35 R0 'author={"login":"app/merge-captain-approver","is_bot":true}'
want 0 run
expect 35 skipped approver-authored
no_app_activity "the App's own pull request"
# approver = false (the default): the ruleset's block shows as before, and the App is never used.
newcase
mkapp
apr_pr 36 R0
want 0 run
expect 36 blocked "merge state BLOCKED"
no_app_activity "approver = false"
# The block must be the missing approval and nothing else.
newcase_app
fx pr 37 mergeStateStatus=BLOCKED
fx class 37 R0 tags=docs
want 0 run
expect 37 blocked "merge state BLOCKED"
no_app_activity "BLOCKED without REVIEW_REQUIRED"
newcase_app
apr_pr 38 R0 'statusCheckRollup=[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"FAILURE"}]'
want 0 run
expect 38 blocked "checks failed"
no_app_activity "failing checks"
newcase_app
apr_pr 39 R0
echo 1 >"$S/threads_39"
want 0 run
expect 39 blocked "unresolved review thread"
no_app_activity "open review threads"
# A repository that is only being watched writes nothing, and says it would approve.
newcase_app
apr_pr 40 R0
want 0 run --dry-run
expect 40 would-merge "would approve as the App first"
no_app_activity "dry run"
[ -z "$(writes)" ] || fail "a dry run wrote" "$(writes)"

# CODEOWNERS: approval on those paths stays with a person, who is asked once.
codeowners_case() {  # description, CODEOWNERS text, wanted action, wanted reason
    newcase_app
    printf '%b' "$2" >"$S/codeowners.txt"
    apr_pr 41 R0
    want 0 run
    expect 41 "$3" "$4"
    no_app_activity "$1"
}
codeowners_case "a catch-all owner" '* @someone\n' needs-human codeowners-required
grep -q 'merge-captain:needs-human sha=.* reason=codeowners' "$S/posted_41.txt" || fail "no needs-human comment for CODEOWNERS" "$(cat "$S/posted_41.txt" 2>/dev/null)"
grep -q '"name": "needs-human"' "$S/pr_41.json" || fail "needs-human label not set" "$(cat "$S/pr_41.json")"
codeowners_case "a directory owner" '# owners\n/src/ @team  # ours\n' needs-human codeowners-required
codeowners_case "a glob owner" '*.py @team\n' needs-human codeowners-required
codeowners_case "a nested wildcard" 'src/**/*.py @team\n/src/x.py @team\n' needs-human codeowners-required
codeowners_case "a later line that owns the path again" '* @a\n/src/ @b\n' needs-human codeowners-required
codeowners_case "a syntax this matcher does not model" '[Docs]\n* @team\n' waiting codeowners-unknown
codeowners_case "a character class" 'src/[xy].py @team\n' waiting codeowners-unknown
newcase_app
echo x >"$S/codeowners_err"
apr_pr 41 R0
want 0 run
expect 41 waiting codeowners-unknown
no_app_activity "an unreadable CODEOWNERS"
rm "$S/codeowners_err"
for flag in coreq_bad_41 files_fail; do
    newcase_app
    printf '/docs/ @team\n' >"$S/codeowners.txt"
    echo x >"$S/$flag"
    apr_pr 41 R0
    want 0 run
    expect 41 waiting codeowners-unknown
    no_app_activity "$flag"
done
newcase_app
echo x >"$S/coreq_41"
apr_pr 41 R0
want 0 run
expect 41 needs-human codeowners-required
no_app_activity "a pending code-owner review request"
# Paths no line owns, a line that releases them, and other CODEOWNERS locations do not stop the approval.
for text in '/docs/ @team\n' '* @a\n/src/ \n' '/other.py @team\nsrc/y.py @team\n' '\n# only comments\n'; do
    newcase_app
    printf '%b' "$text" >"$S/codeowners.txt"
    apr_pr 42 R0
    want 0 run
    expect 42 merged "approved by merge-captain-approver"
done
newcase_app
printf '* @team\n' >"$S/codeowners.txt"
echo CODEOWNERS >"$S/codeowners_at"
apr_pr 42 R0
want 0 run
expect 42 needs-human codeowners-required
newcase_app
printf '*.py @team\n' >"$S/codeowners.txt"
printf '[{"filename":"README.md"},{"filename":"web/new.ts","previous_filename":"web/old.py"}]' >"$S/files_42.json"
apr_pr 42 R0
want 0 run
expect 42 needs-human codeowners-required

# The head the approval is for is the head that was reviewed; a push in between ends the attempt.
newcase_app
apr_pr 43 R0
printf '%s %s' "$(head_of 43)" "$(head_of 4300)" >"$S/head_seq_43"
want 0 run
expect 43 waiting "head moved before approval"
no_app_activity "a push before the approval"
# An approval never carries over to a new head: the new head is approved afresh and merged on that approval alone.
newcase_app
apr_pr 44 R0
echo "not mergeable: stub" >"$S/merge_fail"
want 0 run
expect 44 blocked "merge refused"
[ "$(posts)" = 1 ] || fail "first head should be approved once"
rm "$S/merge_fail"
fx pr 44 reviewDecision=REVIEW_REQUIRED mergeStateStatus=BLOCKED headRefOid="$(head_of 4400)"
want 0 run
expect 44 merged "approved by merge-captain-approver"
python3 -I - "$S/reviews_posted.jsonl" "$(head_of 44)" "$(head_of 4400)" <<'PY' || fail "approvals per head" "$(cat "$S/reviews_posted.jsonl")"
import json, sys
rows = [json.loads(line)["fields"]["commit_id"] for line in open(sys.argv[1])]
assert rows == [sys.argv[2], sys.argv[3]], rows
PY
grep -qx "pr merge 44 --repo acme/live --rebase --match-head-commit $(head_of 4400)" "$S/gh.log" || fail "merge not on the new head" "$(grep '^pr merge' "$S/gh.log")"
# An approval on file for an older head is no reason to skip, and none for this head is invented.
newcase_app
apr_pr 45 R0
mkdir -p "$STATE"
printf '{"repo":"acme/live","pr":45,"head":"%s","tier":"R0","lane":null,"at":"2026-10-23T19:50:00Z"}\n' "$(head_of 4500)" >"$STATE/approvals.jsonl"
want 0 run
expect 45 merged
grep -q "\"commit_id\": \"$(head_of 45)\"" "$S/reviews_posted.jsonl" || fail "the old head's approval was reused" "$(cat "$S/reviews_posted.jsonl")"
# The same head approved once and still held: no second approval, no loop.
newcase_app
apr_pr 46 R0
echo x >"$S/review_noeffect"
want 0 run
expect 46 blocked "merge refused"
want 0 run
expect 46 waiting approval-withdrawn
[ "$(posts)" = 1 ] || fail "the same head was approved twice" "$(cat "$S/reviews_posted.jsonl")"
[ "$(wc -l <"$S/dismissed.jsonl")" = 1 ] || fail "a refused merge left the approval standing" "$(cat "$S/dismissed.jsonl" 2>/dev/null)"

# Caps and the kill switch stop approvals.
newcase_app max_approvals_per_hour=1
apr_pr 47 R0
apr_pr 48 R0
want 0 run
[ "$(grep -c ',merged,' "$out")" = 1 ] && [ "$(grep -c ',skipped,approval-cap$' "$out")" = 1 ] || fail "one approval per hour" "$(cat "$out")"
[ "$(posts)" = 1 ] || fail "cap exceeded" "$(cat "$S/reviews_posted.jsonl")"
want 0 run
[ "$(posts)" = 1 ] || fail "the cap did not hold on the next run"
NOW_SAVE="$NOW"
NOW="2026-10-23T21:30:00Z"
STUB_NOW_EPOCH="$(date -u -d "$NOW" +%s)"
printf '%s' "$STUB_NOW_EPOCH" >"$S/now_epoch"
want 0 run
NOW="$NOW_SAVE"
STUB_NOW_EPOCH="$(date -u -d "$NOW" +%s)"
export STUB_NOW_EPOCH
[ "$(posts)" = 2 ] || fail "an hour later the other pull request should be approved" "$(cat "$out")"
newcase_app
for n in 50 51 52 53 54; do apr_pr "$n" R0; done
want 0 run
[ "$(grep -c ',merged,' "$out")" = 4 ] && [ "$(grep -c ',skipped,approval-cap$' "$out")" = 1 ] || fail "four approvals per hour by default" "$(cat "$out")"
newcase_app
apr_pr 55 R0
want 0 pause --reason test
want 0 run
[ ! -s "$S/gh.log" ] || fail "a paused run called gh" "$(cat "$S/gh.log")"
no_app_activity "pause"
newcase_app
apr_pr 56 R0
echo x >"$S/pause_on_files"
want 0 run
expect 56 skipped paused
no_app_activity "pause during the run"

# Missing or unsafe key material: the pull request waits with a named reason and nothing is called.
app_wait() {  # description
    want 0 run
    expect 57 waiting approver-missing
    no_app_activity "$1"
    ! grep -q '/files' "$S/gh.log" || fail "$1: the captain went on to read the pull request's files"
}
APPROVER=1 newcase
apr_pr 57 R0
app_wait "no key at all"
newcase_app
rm "$TOKDIR/approver.key"
apr_pr 57 R0
app_wait "no key file"
newcase_app
rm "$TOKDIR/approver.json"
apr_pr 57 R0
app_wait "no id file"
newcase_app
chmod 644 "$TOKDIR/approver.key"
apr_pr 57 R0
app_wait "a world-readable key"
mc status
grep -q 'approver wanted by acme/live but is insecure' "$out" && grep -q 'group or world accessible' "$out" || fail "status does not say why" "$(cat "$out")"
! grep -qF -- "$KEYBODY" "$out" || fail "status printed the key"
newcase_app
chmod 640 "$TOKDIR/approver.json"
apr_pr 57 R0
app_wait "group-readable ids"
newcase_app
chmod 755 "$TOKDIR"
apr_pr 57 R0
want 1 run
grep -q 'acme/live,-,-,skipped,insecure-token-file' "$out" || fail "a loose token directory did not stop the run" "$(cat "$out")"
no_app_activity "a loose token directory"
newcase_app
mv "$TOKDIR/approver.key" "$tmp/moved.pem"
ln -s "$tmp/moved.pem" "$TOKDIR/approver.key"
apr_pr 57 R0
app_wait "a symlinked key"
rm -f "$tmp/moved.pem"
newcase_app
printf 'not a key\n' >"$TOKDIR/approver.key"
apr_pr 57 R0
app_wait "a malformed key"
newcase_app
printf '{"app_id":"x","installation_id":"1"}\n' >"$TOKDIR/approver.json"
apr_pr 57 R0
app_wait "malformed ids"
# A key that fails to sign, a GitHub that refuses the token or the approval: waiting or blocked, never merged, never printed.
newcase_app
printf '%s\nAAAA\n%s\n' "-----BEGIN ""PRIVATE KEY-----" "-----END ""PRIVATE KEY-----" >"$TOKDIR/approver.key"
apr_pr 58 R0
want 0 run
expect 58 waiting approver-signing-failed
no_app_activity "a key that does not parse"
newcase_app
echo x >"$S/mint_fail"
apr_pr 58 R0
want 0 run
expect 58 waiting approver-token-refused
no_app_activity "a refused token exchange"
[ -z "$(app_strays "$(cat "$S/realtokens/jwt")")" ] && ! grep -rqF -- "$(cat "$S/realtokens/jwt")" "$STATE" "$out" "$err" || fail "a failed exchange leaked the JWT"
newcase_app
echo x >"$S/review_fail"
apr_pr 58 R0
want 0 run
expect 58 blocked "approval refused"
grep -q 'redacted' "$out" || fail "the refusal did not show the cut token" "$(cat "$out")"
[ -z "$(app_strays)" ] || fail "a refused approval leaked" "$(app_strays)"
[ "$(wc -l <"$STATE/approvals.jsonl")" = 1 ] && grep -q '"status": "attempted"' "$STATE/approvals.jsonl" || fail "a refused approval must leave only its attempt" "$(cat "$STATE/approvals.jsonl")"
[ "$(wc -l <"$S/minted")" = 1 ] && [ "$(wc -l <"$S/revoked")" = 1 ] || fail "the token of a refused approval was not revoked"
[ "$(count '^pr merge' "$S/gh.log")" = 0 ] || fail "merged after a refused approval"

# Config: approver is a boolean, the cap a positive integer, and both have safe defaults.
for bad in '"yes"' '1' '[true]'; do
    newcase
    sed -i "s|^name = \"acme/live\"\$|&\napprover = $bad|" "$CFG"
    want 1 status
    grep -q 'approver must be true or false' "$out" || fail "approver = $bad was not rejected" "$(cat "$out")"
done
for bad in 0 -1 '"4"' true; do
    newcase "max_approvals_per_hour=$bad"
    want 1 status
    grep -q 'max_approvals_per_hour must be a positive integer' "$out" || fail "max_approvals_per_hour = $bad was not rejected" "$(cat "$out")"
done
newcase
want 0 status
grep -q '^  max_approvals_per_hour: 4$' "$out" && grep -q '^  state: missing$' "$out" || fail "approver defaults" "$(cat "$out")"
! grep -q 'approver wanted' "$out" || fail "warned about an approver nobody asked for"
CFG_SAVE="$CFG"
CFG="$shipped_cfg"
want 0 status
CFG="$CFG_SAVE"
grep -q '^  repos\[3\]:' "$out" || fail "the shipped config must ask for an approver on exactly the three org repositories" "$(cat "$out")"
python3 -I - "$shipped_cfg" <<'PY' || fail "approver = true on exactly the three org repositories that require a review"
import sys, tomllib
rows = {r["name"]: r for r in tomllib.load(open(sys.argv[1], "rb"))["repo"]}
want = {"jdwlabs/apps", "jdwlabs/infrastructure", "jdwlabs/platform"}
assert {n for n, r in rows.items() if r.get("approver")} == want, rows
PY
grep -q '^  max_approvals_per_hour: 4$' "$out" || fail "the shipped cap" "$(cat "$out")"

# auth-app: a person at a terminal only; the key is copied, never shown; the ids are typed hidden.
cat >"$tmp/ptyrun2.py" <<'PY'
import os, pty, select, sys, time
replies, outfile = sys.argv[1].split(",") if sys.argv[1] else [], sys.argv[2]
argv = sys.argv[3:]
pid, fd = pty.fork()
if pid == 0:
    os.execv(argv[0], argv)
buf, sent, deadline = b"", 0, time.time() + 30
while time.time() < deadline:
    if not select.select([fd], [], [], 0.2)[0]:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    buf += data
    asked = buf.count(b"input hidden") + buf.count(b"App ID: ") + buf.count(b"Installation ID: ")
    if sent < len(replies) and asked > sent:
        os.write(fd, replies[sent].encode() + b"\n")
        sent += 1
if time.time() >= deadline:
    os.kill(pid, 9)
rc = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
open(outfile, "w").write(buf.decode(errors="replace"))
open(outfile + ".rc", "w").write(str(rc))
PY
ptyapp() {  # replies(comma separated) args...: `merge-captain <args>` on a pty, answering each hidden prompt in turn
    local replies="$1"
    shift
    mc_env
    env -i "${MCENV[@]}" python3 -I "$tmp/ptyrun2.py" "$replies" "$tmp/pty.out" "$tool" "$@"
    pty_rc="$(cat "$tmp/pty.out.rc")"
    pty_out="$(tr -d '\r' <"$tmp/pty.out")"
}
cp "$tmp/app_key.pem" "$tmp/src.pem"
chmod 600 "$tmp/src.pem"
newcase
for mode in none stdin stderr; do
    for extra in "--key-file $tmp/src.pem" "--remove"; do
        # shellcheck disable=SC2086  # the extra words are meant to split
        ptyrun "$mode" - auth-app $extra
        [ "$pty_rc" = 2 ] && grep -q 'auth-app needs a person at a terminal' <<<"$pty_out" || fail "auth-app ($mode, $extra) did not insist on a terminal" "$pty_out"
        [ ! -e "$TOKDIR" ] || fail "auth-app ($mode) touched the token directory"
    done
done
ptyapp "" auth-app
[ "$pty_rc" = 2 ] && grep -q 'needs --key-file' <<<"$pty_out" || fail "auth-app without a key file" "$pty_out"
ptyapp "" auth-app --remove --key-file "$tmp/src.pem"
[ "$pty_rc" = 2 ] || fail "--remove with --key-file" "$pty_out"
refused_app() {  # description, wanted exit, wanted words, replies, args...
    local what="$1" want_rc="$2" words="$3" replies="$4"
    shift 4
    newcase
    ptyapp "$replies" "$@"
    [ "$pty_rc" = "$want_rc" ] || fail "$what: exited $pty_rc, want $want_rc" "$pty_out"
    grep -qF -- "$words" <<<"$pty_out" || fail "$what: no '$words' in the message" "$pty_out"
    ! grep -qF -- "$KEYBODY" <<<"$pty_out" || fail "$what: the key was printed"
    [ ! -e "$TOKDIR/approver.key" ] && [ ! -e "$TOKDIR/approver.json" ] || fail "$what: a file was written"
}
printf 'hello\n' >"$tmp/plain.txt"
chmod 600 "$tmp/plain.txt"
printf '%s\nAAAA\n%s\n' "-----BEGIN ""PRIVATE KEY-----" "-----END ""PRIVATE KEY-----" >"$tmp/bad.pem"
chmod 600 "$tmp/bad.pem"
refused_app "missing key file" 1 "cannot read the key file" "$APP_ID,$INST_ID" auth-app --key-file "$tmp/nothing.pem"
refused_app "not a key" 1 "not an unencrypted PEM" "$APP_ID,$INST_ID" auth-app --key-file "$tmp/plain.txt"
refused_app "a key that cannot sign" 1 "cannot sign" "$APP_ID,$INST_ID" auth-app --key-file "$tmp/bad.pem"
refused_app "a directory" 1 "not a regular file" "$APP_ID,$INST_ID" auth-app --key-file "$tmp"
refused_app "a non-numeric App ID" 1 "App ID must be a number" "abc,$INST_ID" auth-app --key-file "$tmp/src.pem"
refused_app "a non-numeric installation ID" 1 "Installation ID must be a number" "$APP_ID,0x1" auth-app --key-file "$tmp/src.pem"
refused_app "nothing typed" 1 "must be a number" " " auth-app --key-file "$tmp/src.pem"
! grep -rlF -- "$KEYBODY" "$tmp/state" "$TOKDIR" 2>/dev/null | grep -q . || fail "a refused auth-app left the key somewhere"

APPROVER=1 newcase
ptyapp "$APP_ID,$INST_ID" auth-app --key-file "$tmp/src.pem"
[ "$pty_rc" = 0 ] || fail "auth-app failed" "$pty_out"
grep -q "^app_id: \"$APP_ID\"\$" <<<"$pty_out" && grep -q "^installation_id: \"$INST_ID\"\$" <<<"$pty_out" || fail "auth-app output" "$pty_out"
grep -q "Delete the source key file now: shred -u $tmp/src.pem" <<<"$pty_out" || fail "auth-app did not say to delete the source" "$pty_out"
! grep -qF -- "$KEYBODY" <<<"$pty_out" || fail "auth-app printed the key"
[ "$(wc -l <"$tmp/pty.out")" -le 6 ] || fail "auth-app printed more than the ids and the hint" "$pty_out"
[ "$(mode_of "$TOKDIR")" = 700 ] && [ "$(mode_of "$TOKDIR/approver.key")" = 600 ] && [ "$(mode_of "$TOKDIR/approver.json")" = 600 ] ||
    fail "approver files need 0700/0600" "$(stat -c '%n %a' "$TOKDIR" "$TOKDIR"/*)"
cmp -s "$tmp/src.pem" "$TOKDIR/approver.key" || fail "the stored key is not the key that was supplied"
cmp -s "$tmp/app_key.pem" "$tmp/src.pem" || fail "auth-app altered the source"
[ "$(find "$TOKDIR" -mindepth 1 -printf '%f\n' | sort | tr '\n' ' ')" = "approver.json approver.key " ] || fail "stray files" "$(find "$TOKDIR" -mindepth 1)"
python3 -I - "$TOKDIR/approver.json" "$APP_ID" "$INST_ID" <<'PY' || fail "approver ids" "$(cat "$TOKDIR/approver.json")"
import json, sys
m = json.load(open(sys.argv[1]))
assert m["app_id"] == sys.argv[2] and m["installation_id"] == sys.argv[3] and m["saved_at"] and len(m) == 3, m
PY
[ -z "$(app_strays)" ] || fail "auth-app wrote the key outside its file" "$(app_strays)"
[ ! -s "$S/gh.log" ] || fail "auth-app called GitHub" "$(cat "$S/gh.log")"
mc status
grep -q '^  state: ready$' "$out" || fail "status after auth-app" "$(cat "$out")"
# What it saved is what the next run signs with.
printf '%s' "$APP_ID" >"$S/app_id"
printf '%s' "$INST_ID" >"$S/installation_id"
mkdir -p "$S/realtokens"
printf '%s' "$INST_TOKEN" >"$S/realtokens/inst_token"
printf '%s' "$STUB_NOW_EPOCH" >"$S/now_epoch"
apr_pr 60 R0
want 0 run
expect 60 merged "approved by merge-captain-approver"
# A replaced key and a second save both work; a removal deletes both files, and refuses a link.
ptyapp "$APP_ID,$INST_ID" auth-app --key-file "$tmp/src.pem"
[ "$pty_rc" = 0 ] || fail "saving the approver twice" "$pty_out"
ptyapp "" auth-app --remove
[ "$pty_rc" = 0 ] && grep -q '^approver: removed$' <<<"$pty_out" || fail "auth-app --remove" "$pty_out"
[ ! -e "$TOKDIR/approver.key" ] && [ ! -e "$TOKDIR/approver.json" ] || fail "remove left files"
ptyapp "" auth-app --remove
grep -q '^approver: none saved$' <<<"$pty_out" || fail "a second remove" "$pty_out"
mkapp
mv "$TOKDIR/approver.key" "$tmp/moved.pem"
ln -s "$tmp/moved.pem" "$TOKDIR/approver.key"
ptyapp "" auth-app --remove
[ "$pty_rc" = 1 ] && grep -q 'is a symlink' <<<"$pty_out" && [ -e "$TOKDIR/approver.json" ] || fail "remove through a link" "$pty_out"
rm -f "$tmp/moved.pem"

# ── Review hardening ──
# H-b/M-a: an override must not be able to receive the owner tokens or the App key, and no variable can switch the
# check off. A real run is simulated by keeping the tokens and state outside /tmp (tmpfs under /dev/shm), which is
# what makes a copy of the tool a test run.
SHM="$(mktemp -d /dev/shm/mc-test.XXXXXX)"
newcase_app
mktok acme "$TOK_ACME"
mkdir -p "$SHM/tokens" "$SHM/state"
chmod 700 "$SHM/tokens" "$SHM/state"
printf '%s\n' "$TOK_ACME" >"$SHM/tokens/acme"
cp "$TOKDIR/approver.key" "$TOKDIR/approver.json" "$SHM/tokens/"
chmod 600 "$SHM/tokens"/*
apr_pr 80 R0
mc_env_prod() {  # the usual environment, but with the tokens and state where a real run keeps them: not under /tmp
    mc_env
    MCENV+=(MERGE_CAPTAIN_TOKENS="$SHM/tokens" MERGE_CAPTAIN_STATE="$SHM/state")
}
prod() {  # args...: like mc, in that environment
    rc=0
    mc_env_prod
    env -i "${MCENV[@]}" "$tool" "$@" >"$out" 2>"$err" || rc=$?
}
prod run
grep -q 'acme/live,-,-,skipped,insecure-token-file' "$out" || fail "a run with overrides set still used credentials" "$(cat "$out")"
[ ! -s "$S/gh.log" ] || fail "gh was called with overrides set" "$(cat "$S/gh.log")"
prod status
grep -q '^  acme,insecure,' "$out" && grep -q 'a path or tool override is set (MERGE_CAPTAIN_' "$out" || fail "status does not name the override" "$(cat "$out")"
grep -q '^  state: insecure$' "$out" || fail "the approver loaded under an override" "$(cat "$out")"
! grep -qF -- "$TOK_ACME" "$out" "$err" || fail "status printed a token"
# The old opt-in variable no longer does anything.
mc_env_prod
env -i "${MCENV[@]}" MERGE_CAPTAIN_TEST_HARNESS=1 "$tool" status >"$out" 2>"$err" || true
grep -q '^  acme,insecure,' "$out" || fail "an environment variable switched the override check off" "$(cat "$out")"
# Saving credentials is refused too: the token would be sent to the overridden gh.
newcase
mc_env_prod
MCENV+=(MERGE_CAPTAIN_TOKENS="$SHM/empty")
env -i "${MCENV[@]}" python3 -I "$tmp/ptyrun.py" full "$TOK_NEW" "$tmp/pty.out" "$tool" auth acme || true
pty_out="$(tr -d '\r' <"$tmp/pty.out")"
[ "$(cat "$tmp/pty.out.rc")" = 1 ] && grep -q 'nothing was saved' <<<"$pty_out" && [ ! -e "$SHM/empty/acme" ] || fail "auth saved a token under an override" "$pty_out"
! grep -qF -- "$TOK_NEW" <<<"$pty_out" || fail "auth printed the token"
# The rule itself, name by name, and what makes a run a test run.
python3 -I - "$tool" "$tmp" "$SHM" <<'PY' || fail "override unit checks failed"
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
tool, tmp, shm = sys.argv[1:4]
sys.dont_write_bytecode = True
os.environ.update(MERGE_CAPTAIN_STATE=tmp + "/ov-state", MERGE_CAPTAIN_CONFIG=tmp + "/none.toml",
                  MERGE_CAPTAIN_TOKENS=tmp + "/ov-tokens")
spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
mc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mc)
names = mc.override_names
assert names({}, "/h") == [] and names({"PATH": "/x", "FOO": "1", "MERGE_CAPTAIN_GH": ""}, "/h") == []
for v in ("GH", "OPENSSL", "CLASS", "STATE", "TOKENS", "API_URL", "CONFIG", "CLAUDE", "OPENCODE", "PACE", "EVAL", "NOW",
          "SOME_FUTURE_THING", "TEST_HARNESS"):
    assert names({"MERGE_CAPTAIN_" + v: "x"}, "/h") == ["MERGE_CAPTAIN_" + v], v
for v in ("AGENT_EVAL_STATE", "AGENT_PACE_LANES", "AGENT_EVAL_LANES"):
    assert names({v: "x"}, "/h") == [v], v
assert names({"XDG_CONFIG_HOME": "/h/.config"}, "/h") == [] and names({"XDG_CONFIG_HOME": "/h/.config/"}, "/h") == []
assert names({"XDG_STATE_HOME": "/h/.local/state"}, "/h") == []
assert names({"XDG_CONFIG_HOME": "/elsewhere"}, "/h") == ["XDG_CONFIG_HOME"]
assert names({"XDG_STATE_HOME": "/elsewhere"}, "/h") == ["XDG_STATE_HOME"]
assert names({"HOME": "/h"}, "/h") == [] and names({"HOME": "/other"}, "/h") == ["HOME"]
# Test mode: a copy of the tool with tokens and state under /tmp, and nothing else.
sys.argv[0] = "/some/copy"
mc.TOKENS, mc.STATE = Path(tmp) / "t", Path(tmp) / "s"
assert mc.test_mode()
mc.TOKENS = Path(shm) / "t"
assert not mc.test_mode(), "tokens outside /tmp are a real run"
mc.TOKENS, mc.STATE = Path(tmp) / "t", Path(shm) / "s"
assert not mc.test_mode(), "state outside /tmp is a real run"
os.symlink(shm, tmp + "/linkout")
mc.TOKENS, mc.STATE = Path(tmp) / "linkout/t", Path(tmp) / "s"
assert not mc.test_mode(), "a link in /tmp to a real directory is a real run"
mc.TOKENS = Path(tmp) / "t"
mc.INSTALLED = Path(tool)
sys.argv[0] = tool
assert not mc.test_mode(), "the installed command is never a test run"
sys.argv[0] = tmp + "/link-to-tool"
os.symlink(tool, sys.argv[0])
assert not mc.test_mode(), "a link to the installed command is not a test run either"
mc.INSTALLED = Path("/nowhere")
os.environ["MERGE_CAPTAIN_TEST_HARNESS"] = "1"
mc.TOKENS = Path(shm) / "t"
assert not mc.test_mode(), "no variable switches test mode on"
assert mc.override_problem() and "MERGE_CAPTAIN_" in mc.override_problem()
mc.TOKENS = Path(tmp) / "t"
assert mc.override_problem() is None
PY

# H-a: credential-handling tools come from fixed directories, and the environment is scrubbed.
python3 -I - "$tool" "$tmp" <<'PY' || fail "trusted tool and environment unit checks failed"
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
tool, tmp = sys.argv[1:3]
sys.dont_write_bytecode = True
os.environ.update(MERGE_CAPTAIN_STATE=tmp + "/h-state", MERGE_CAPTAIN_CONFIG=tmp + "/none.toml",
                  MERGE_CAPTAIN_TOKENS=tmp + "/h-tokens")
spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
mc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mc)
evil = tmp + "/evilbin"
os.makedirs(evil, exist_ok=True)
for name in ("gh", "openssl"):
    with open(f"{evil}/{name}", "w") as f:
        f.write("#!/bin/sh\nexit 0\n")
    os.chmod(f"{evil}/{name}", 0o755)
os.environ["PATH"] = evil + ":" + os.environ["PATH"]
os.environ["HOME_BIN_TRAP"] = "x"
mc.test_mode = lambda: False
assert mc.tool_path("MERGE_CAPTAIN_GH", "gh") == "/usr/bin/gh", mc.tool_path("MERGE_CAPTAIN_GH", "gh")
assert mc.tool_path("MERGE_CAPTAIN_OPENSSL", "openssl") == "/usr/bin/openssl"
os.environ["MERGE_CAPTAIN_GH"] = evil + "/gh"
assert mc.tool_path("MERGE_CAPTAIN_GH", "gh") == "/usr/bin/gh", "an override named the tool in a real run"
mc.test_mode = lambda: True
assert mc.tool_path("MERGE_CAPTAIN_GH", "gh") == evil + "/gh", "a test run may name its tools"
del os.environ["MERGE_CAPTAIN_GH"]
assert mc.tool_path("MERGE_CAPTAIN_GH", "gh") == "/usr/bin/gh", "PATH was consulted"
assert mc.SYSTEM_BIN_DIRS == ("/usr/bin", "/usr/local/bin", "/bin") and mc.SYSTEM_BIN_PATH == "/usr/local/bin:/usr/bin:/bin"
# The scrub.
drop = ["SSL_CERT_FILE", "SSL_CERT_DIR", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "NODE_EXTRA_CA_CERTS", "HTTPS_PROXY",
        "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "NO_PROXY", "no_proxy", "PYTHONPATH", "PYTHONSTARTUP",
        "PYTHONHOME", "GH_TOKEN", "GH_HOST", "GH_CONFIG_DIR", "GH_ENTERPRISE_TOKEN", "GITHUB_TOKEN", "GIT_SSH_COMMAND",
        "GIT_EXEC_PATH", "LD_PRELOAD", "LD_LIBRARY_PATH", "OPENSSL_CONF", "OPENSSL_MODULES", "BASH_ENV", "ENV", "IFS",
        "PERL5OPT", "RUBYOPT"]
keep = ["HOME", "PATH", "LANG", "LC_ALL", "TERM", "TZ", "USER", "XDG_RUNTIME_DIR", "SYSTEMD_EXEC_PID", "NOTIFY_SOCKET",
        "MERGE_CAPTAIN_CONFIG", "ANTHROPIC_BASE_URL"]
for k in drop + keep:
    os.environ[k] = "x"
mc.harden_environment()
assert [k for k in drop if k in os.environ] == [], [k for k in drop if k in os.environ]
assert [k for k in keep if k not in os.environ] == [], "the scrub removed something the tools need"
PY

# M1: approve only where a push dismisses the approval; M2: the attempt is on file before the post.
no_stale_case() {  # description, marker
    newcase_app
    echo x >"$S/$2"
    apr_pr 110 R0
    want 0 run
    expect 110 waiting approver-no-stale-dismissal
    no_app_activity "$1"
}
no_stale_case "a ruleset that keeps approvals across pushes" no_stale
no_stale_case "no pull request rule at all" rules_none
no_stale_case "rules that cannot be read" rules_fail
newcase_app
apr_pr 111 R0
want 0 run
expect 111 merged
grep -q '^api repos/acme/live/rules/branches/main' "$S/gh.log" || fail "the branch rules were not read" "$(cat "$S/gh.log")"
APPROVER=1 newcase
apr_pr 112 R0
want 0 run
expect 112 waiting approver-missing
! grep -q 'rules/branches' "$S/gh.log" || fail "rules read before the key was known to exist"
# The head is read again after the file-list check and before the token is minted.
newcase_app
apr_pr 113 R0
printf '%s %s %s' "$(head_of 113)" "$(head_of 113)" "$(head_of 11300)" >"$S/head_seq_113"
want 0 run
expect 113 waiting "head moved before approval"
no_app_activity "a push during the file-list check"
[ ! -e "$S/minted" ] || fail "a token was minted for a moved head"
# A merge that fails after a good approval takes the approval back (and says so in the ledger).
newcase_app
apr_pr 114 R0
echo "not mergeable: stub" >"$S/merge_fail"
want 0 run
expect 114 blocked "merge refused"
python3 -I - "$S/dismissed.jsonl" "$STATE/approvals.jsonl" "$S/api.log" <<'PY' || fail "withdrawal" "$(cat "$S/dismissed.jsonl" "$STATE/approvals.jsonl")"
import json, sys
assert [json.loads(l) for l in open(sys.argv[1])] == [{"pr": "114", "review": "1"}]
assert [json.loads(l)["status"] for l in open(sys.argv[2])] == ["attempted", "confirmed", "withdrawn"]
methods = [json.loads(l)["method"] for l in open(sys.argv[3])]
assert methods == ["POST", "DELETE", "POST", "DELETE"], methods
PY
grep -q '"reviewDecision": "REVIEW_REQUIRED"' "$S/pr_114.json" || fail "the approval still stands"
# A dismissal that fails is recorded as such and the pull request is not merged.
newcase_app
apr_pr 115 R0
echo "not mergeable: stub" >"$S/merge_fail"
echo x >"$S/dismiss_fail"
want 0 run
expect 115 blocked "merge refused"
grep -q '"status": "withdraw-failed"' "$STATE/approvals.jsonl" || fail "a failed withdrawal is not recorded" "$(cat "$STATE/approvals.jsonl")"
# A merge that succeeds takes nothing back.
newcase_app
apr_pr 116 R0
want 0 run
expect 116 merged
[ ! -e "$S/dismissed.jsonl" ] || fail "a merged pull request had its approval dismissed"
# M-b: an attempt nobody confirmed is looked up on GitHub, not blocked for ever and not repeated blindly.
newcase_app max_approvals_per_hour=1
apr_pr 117 R0
echo x >"$S/review_garbage"
echo x >"$S/review_noeffect"
echo x >"$S/merge_counts_reviews"
want 0 run
expect 117 blocked "approval not confirmed"
grep -q '"status": "attempted"' "$STATE/approvals.jsonl" && ! grep -q '"status": "confirmed"' "$STATE/approvals.jsonl" ||
    fail "attempt rows" "$(cat "$STATE/approvals.jsonl")"
rm "$S/review_garbage"
want 0 run
expect 117 merged "approved by"
[ "$(posts)" = 1 ] || fail "an unconfirmed approval that had gone through was posted again" "$(cat "$S/reviews_posted.jsonl")"
python3 -I - "$STATE/approvals.jsonl" <<'PY' || fail "resume rows" "$(cat "$STATE/approvals.jsonl")"
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert [r["status"] for r in rows] == ["attempted", "confirmed"] and rows[1]["resumed"] is True and rows[1]["review_id"] == 1, rows
PY
[ ! -e "$S/dismissed.jsonl" ] || fail "a resumed approval was dismissed"
# One that never reached GitHub is posted again, within the cap.
newcase_app
apr_pr 119 R0
echo x >"$S/review_drop"
want 0 run
expect 119 blocked "approval not confirmed"
rm "$S/review_drop"
want 0 run
expect 119 merged "approved by"
[ "$(posts)" = 2 ] || fail "a dropped approval was not retried" "$(cat "$S/reviews_posted.jsonl")"
[ "$(grep -c '"status": "attempted"' "$STATE/approvals.jsonl")" = 2 ] || fail "both attempts must be on file" "$(cat "$STATE/approvals.jsonl")"
# ...but not past the cap, and not when GitHub cannot be asked.
newcase_app max_approvals_per_hour=1
apr_pr 119 R0
echo x >"$S/review_drop"
want 0 run
rm "$S/review_drop"
want 0 run
expect 119 skipped approval-cap
[ "$(posts)" = 1 ] || fail "a retry went past the cap"
newcase_app
apr_pr 119 R0
echo x >"$S/review_garbage"
echo x >"$S/review_noeffect"
echo x >"$S/reviews_list_fail"
want 0 run
want 0 run
expect 119 waiting approval-unverified
[ "$(posts)" = 1 ] || fail "posted again without being able to look" "$(cat "$S/reviews_posted.jsonl")"
# A confirmed approval that the host still does not count blocks the head: no loop.
newcase_app
apr_pr 119 R0
echo x >"$S/review_noeffect"
echo "HTTP 502: Bad Gateway" >"$S/merge_fail"
want 0 run
expect 119 blocked "merge refused"
want 0 run
expect 119 waiting approval-not-accepted
[ "$(posts)" = 1 ] || fail "approved again while the first approval stood" "$(cat "$S/reviews_posted.jsonl")"

# M-b: only a lasting refusal takes the approval back; anything that may pass leaves it for the next run.
newcase_app
apr_pr 150 R0
echo "HTTP 502: Bad Gateway" >"$S/merge_fail"
want 0 run
expect 150 blocked "merge refused"
[ ! -e "$S/dismissed.jsonl" ] || fail "a transient merge failure withdrew the approval" "$(cat "$S/dismissed.jsonl")"
grep -q '"status": "confirmed"' "$STATE/approvals.jsonl" && ! grep -q 'withdrawn' "$STATE/approvals.jsonl" || fail "ledger after a transient failure" "$(cat "$STATE/approvals.jsonl")"
rm "$S/merge_fail"
want 0 run
expect 150 merged
[ "$(posts)" = 1 ] || fail "the approval was not reused after a transient failure" "$(cat "$S/reviews_posted.jsonl")"
newcase_app
apr_pr 151 R0
echo "Base branch was modified. Review and try the merge again." >"$S/merge_fail"
want 0 run
expect 151 blocked "merge refused"
[ ! -e "$S/dismissed.jsonl" ] || fail "a 'try again' refusal withdrew the approval"
newcase_app
apr_pr 152 R0
echo x >"$S/pause_after_review"
want 0 run
expect 152 skipped paused
[ ! -e "$S/dismissed.jsonl" ] || fail "a pause withdrew the approval"
want 0 resume
rm "$S/pause_after_review"
want 0 run
expect 152 merged
[ "$(posts)" = 1 ] || fail "a pause caused a second approval"
newcase_app
apr_pr 153 R0
printf '%s %s %s %s' "$(head_of 153)" "$(head_of 153)" "$(head_of 153)" "$(head_of 15300)" >"$S/head_seq_153"
want 0 run
expect 153 waiting "head moved before merge"
[ "$(wc -l <"$S/dismissed.jsonl")" = 1 ] || fail "a changed head did not withdraw the approval" "$(cat "$S/dismissed.jsonl" 2>/dev/null)"
# M-c: a deadline between the post and the merge result takes the approval back.
newcase_app
apr_pr 154 R0
echo x >"$S/sleep_after_review"
mc_env
env -i "${MCENV[@]}" MERGE_CAPTAIN_HARD_DEADLINE_S=8 "$tool" run >"$out" 2>"$err" || true
grep -q '^hard_deadline: true$' "$out" || fail "the run did not hit its hard deadline" "$(cat "$out" "$err")"
[ "$(wc -l <"$S/dismissed.jsonl")" = 1 ] || fail "the deadline left the approval standing" "$(cat "$S/dismissed.jsonl" 2>/dev/null)"
[ "$(wc -l <"$STATE/approvals.jsonl")" = 3 ] && grep -q '"status": "withdrawn"' "$STATE/approvals.jsonl" || fail "ledger after a deadline" "$(cat "$STATE/approvals.jsonl")"
[ "$(wc -l <"$S/revoked")" = "$(wc -l <"$S/minted")" ] || fail "a token outlived the deadline"
python3 -I - "$tool" "$tmp" <<'PY' || fail "approval deadline unit checks failed"
import importlib.machinery, importlib.util, json, os, sys
tool, tmp = sys.argv[1:3]
sys.dont_write_bytecode = True
os.makedirs(tmp + "/mb-state", exist_ok=True)
os.environ.update(MERGE_CAPTAIN_STATE=tmp + "/mb-state", MERGE_CAPTAIN_CONFIG=tmp + "/none.toml",
                  MERGE_CAPTAIN_TOKENS=tmp + "/mb-tokens")
spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
mc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mc)
Stop = mc.Stop
for e, want in ((Stop("blocked", "merge refused: Pull request is not mergeable: the base branch policy prohibits the merge."), True),
                (Stop("blocked", "merge refused: 2 of 2 required status checks are expected."), True),
                (Stop("blocked", "merge refused: HTTP 502: Bad Gateway"), False),
                (Stop("blocked", "merge refused: Base branch was modified. Review and try the merge again."), False),
                (Stop("blocked", "merge refused: connection timed out, policy unknown"), False),
                (Stop("blocked", "merge refused: something odd"), False),
                (Stop("skipped", "paused"), False), (Stop("skipped", "hourly-cap"), False),
                (Stop("waiting", "deadline"), False), (Stop("waiting", "head moved before merge"), True),
                (Stop("blocked", "approval landed on another commit"), True),
                (Stop("blocked", "approval not confirmed for this head"), False),
                (Stop("merged", "done"), False), (RuntimeError("x"), True), (mc.HardDeadline(), True)):
    assert mc.Captain.should_withdraw(e) is want, (getattr(e, "reason", e), want)
# A deadline that fires after the post went out, while the confirmation is being written, still records it.
head = "a" * 40
cap = mc.Captain({"limits": dict(mc.LIMIT_DEFAULTS), "allow": ["jdwillmsen"]})
cap.live, cap.repo = True, "acme/live"
cap.fetch_head = lambda r, n: (head, {"state": "OPEN", "labels": []})
cap.stale_dismissal_on = lambda *a: True
cap.codeowners_covered = lambda *a: False
cap.mint_installation_token = lambda *a, **k: "tok"
cap.revoke_installation_token = lambda t: None
cap.app_gh = lambda *a, **k: mc.Result(0, json.dumps({"id": 7, "commit_id": head}), "")
mc.load_approver = lambda: {"state": "ready", "problem": None}
real, calls = mc.append_jsonl, {"n": 0}


def flaky(path, row, durable=False):
    if row.get("status") == "confirmed" and calls["n"] == 0:
        calls["n"] += 1
        raise mc.HardDeadline()
    return real(path, row, durable)


mc.append_jsonl = flaky
try:
    cap.approve({"name": "acme/live", "approver": True}, 5, head, "R0", None, [],
                {"author": {"login": "jdwillmsen", "is_bot": False}, "baseRefName": "main"})
    raise SystemExit("the deadline was swallowed")
except mc.HardDeadline:
    pass
rows = [json.loads(line) for line in open(tmp + "/mb-state/approvals.jsonl")]
assert [r["status"] for r in rows] == ["attempted", "confirmed"] and rows[1]["review_id"] == 7, rows
assert cap.standing == {"pr": 5, "head": head, "id": 7}, cap.standing
PY

# A withdrawal that failed is tried again when the merge is refused for a lasting reason, not when it may pass.
newcase_app
apr_pr 170 R0
echo "not mergeable: stub" >"$S/merge_fail"
echo x >"$S/dismiss_fail"
want 0 run
expect 170 blocked "merge refused"
grep -q '"status": "withdraw-failed"' "$STATE/approvals.jsonl" || fail "first withdrawal should have failed" "$(cat "$STATE/approvals.jsonl")"
rm "$S/dismiss_fail"
want 0 run
expect 170 blocked "merge refused"
[ "$(tail -n1 "$STATE/approvals.jsonl" | grep -c '"status": "withdrawn"')" = 1 ] || fail "a stuck approval was not taken back" "$(cat "$STATE/approvals.jsonl")"
[ "$(wc -l <"$S/dismissed.jsonl")" = 2 ] || fail "second dismissal missing" "$(cat "$S/dismissed.jsonl")"
newcase_app
apr_pr 171 R0
echo "not mergeable: stub" >"$S/merge_fail"
echo x >"$S/dismiss_fail"
want 0 run
rm "$S/dismiss_fail"
echo "HTTP 502: Bad Gateway" >"$S/merge_fail"
want 0 run
expect 171 blocked "merge refused"
[ "$(wc -l <"$S/dismissed.jsonl")" = 1 ] || fail "a transient refusal retried the withdrawal" "$(cat "$S/dismissed.jsonl")"
# An approval left standing by a passing refusal is taken back when a later run is refused for a lasting reason.
newcase_app
apr_pr 173 R0
echo "HTTP 502: Bad Gateway" >"$S/merge_fail"
want 0 run
expect 173 blocked "merge refused"
[ ! -e "$S/dismissed.jsonl" ] || fail "a transient refusal withdrew the approval" "$(cat "$S/dismissed.jsonl")"
echo "not mergeable: stub" >"$S/merge_fail"
want 0 run
expect 173 blocked "merge refused"
[ "$(tail -n1 "$STATE/approvals.jsonl" | grep -c '"status": "withdrawn"')" = 1 ] &&
    [ "$(cat "$S/dismissed.jsonl")" = '{"pr": "173", "review": "1"}' ] ||
    fail "a standing approval was not taken back" "$(cat "$STATE/approvals.jsonl" "$S/dismissed.jsonl" 2>&1)"
# An approval that landed on another commit is found among the App's reviews and dismissed.
newcase_app
apr_pr 172 R0
echo x >"$S/review_wrong_commit"
want 0 run
expect 172 blocked "approval landed on another commit"
[ "$(wc -l <"$S/dismissed.jsonl")" = 1 ] && grep -q '"status": "withdrawn"' "$STATE/approvals.jsonl" || fail "a misplaced approval stands" "$(cat "$S/dismissed.jsonl" "$STATE/approvals.jsonl" 2>&1)"
[ "$(count '^pr merge' "$S/gh.log")" = 0 ] || fail "merged after an approval on another commit"
python3 -I - "$tool" "$tmp" <<'PY' || fail "withdraw unit checks failed"
import importlib.machinery, importlib.util, json, os, sys
tool, tmp = sys.argv[1:3]
sys.dont_write_bytecode = True
os.makedirs(tmp + "/wd-state", exist_ok=True)
os.environ.update(MERGE_CAPTAIN_STATE=tmp + "/wd-state", MERGE_CAPTAIN_CONFIG=tmp + "/none.toml",
                  MERGE_CAPTAIN_TOKENS=tmp + "/wd-tokens")
spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
mc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mc)
cap = mc.Captain({"limits": dict(mc.LIMIT_DEFAULTS), "allow": []})
cap.live, cap.repo = True, "a/b"
head, rc = "a" * 40, {"name": "a/b"}
mc.load_approver = lambda: {"state": "ready", "problem": None}
cap.find_app_review = lambda *a: ("found", 3)
for standing in (None, ["not", "a", "dict"], {"id": "x"}):
    cap.standing = standing
    cap.mint_installation_token = lambda *a, **k: (_ for _ in ()).throw(OSError("boom"))
    cap.withdraw(rc, 5, head)          # must not raise
rows = [json.loads(line) for line in open(tmp + "/wd-state/approvals.jsonl")]
assert [r["status"] for r in rows] == ["withdraw-failed"] * 3, rows
real = mc.append_jsonl
mc.append_jsonl = lambda *a, **k: (_ for _ in ()).throw(OSError("disk"))
cap.withdraw(rc, 5, head)              # a ledger that cannot be written does not raise either
mc.append_jsonl = real
cap.mint_installation_token = lambda *a, **k: (_ for _ in ()).throw(mc.HardDeadline())
cap.standing = {"id": 3}
try:
    cap.withdraw(rc, 5, head)
except mc.HardDeadline:
    pass
else:
    raise SystemExit("a deadline was swallowed")
# CODEOWNERS: the last matching line wins, and a file with too many rules is unknown.
cover = mc.codeowners_cover
assert cover("* @a\n/src/x.py\n* @b\n", ["src/x.py"]) is True
assert cover("* @a\n/src/x.py\n", ["src/x.py"]) is False
assert cover("".join(f"/d{i}/ @t\n" for i in range(mc.CODEOWNER_MAX_RULES)), ["z/y"]) is False
assert cover("".join(f"/d{i}/ @t\n" for i in range(mc.CODEOWNER_MAX_RULES + 1)), ["z/y"]) is None
PY

# M4: an R0 approval never carries the lane of the pull request before it.
newcase_app
apr_pr 120 R1
fx pr 121 reviewDecision=REVIEW_REQUIRED mergeStateStatus=BLOCKED
fx class 121 R0 tags=docs reasons=docs:R0:README.md
want 0 run
expect 120 merged
expect 121 merged
grep -q "tier R0, no review required (R0), sha $(head_of 121)" "$S/reviews_posted.jsonl" || fail "R0 approval named a reviewer" "$(cat "$S/reviews_posted.jsonl")"
grep -q '"pr": 121.*"lane": "no review required (R0)"' "$STATE/approvals.jsonl" || fail "R0 ledger lane" "$(cat "$STATE/approvals.jsonl")"

# L5: openssl is handed the descriptor that was checked, never the path, so a swap cannot change the key.
newcase_app
apr_pr 140 R0
want 0 run
expect 140 merged
grep -q -- '-sign /dev/fd/[0-9]' "$S/openssl.log" || fail "openssl was not given a descriptor" "$(cat "$S/openssl.log")"
! grep -q 'approver.key' "$S/openssl.log" || fail "openssl was given the key path" "$(cat "$S/openssl.log")"
newcase_app
cp "$tmp/other_key.pem" "$S/other.copy"
chmod 600 "$S/other.copy"
printf '%s' "$TOKDIR/approver.key" >"$S/swap_key"
apr_pr 141 R0
want 0 run
expect 141 merged "approved by"
cmp -s "$TOKDIR/approver.key" "$tmp/other_key.pem" || fail "the swap did not happen, so the test proves nothing"

# L6: the source key must be private and a plain file; saving what is already saved says nothing about deleting it.
newcase
chmod 644 "$tmp/src.pem"
ptyapp "$APP_ID,$INST_ID" auth-app --key-file "$tmp/src.pem"
[ "$pty_rc" = 1 ] && grep -q 'readable by group or others' <<<"$pty_out" && [ ! -e "$TOKDIR/approver.key" ] || fail "a group-readable source key was accepted" "$pty_out"
chmod 600 "$tmp/src.pem"
ln -sf "$tmp/src.pem" "$tmp/src.link"
ptyapp "$APP_ID,$INST_ID" auth-app --key-file "$tmp/src.link"
[ "$pty_rc" = 1 ] && grep -q 'is a symlink' <<<"$pty_out" && [ ! -e "$TOKDIR/approver.key" ] || fail "a symlinked source key was accepted" "$pty_out"
ptyapp "$APP_ID,$INST_ID" auth-app --key-file "$tmp/src.pem"
[ "$pty_rc" = 0 ] || fail "auth-app" "$pty_out"
ptyapp "$APP_ID,$INST_ID" auth-app --key-file "$TOKDIR/approver.key"
[ "$pty_rc" = 0 ] && grep -q 'That file is the saved key' <<<"$pty_out" && ! grep -q 'shred' <<<"$pty_out" || fail "the saved key was offered for deletion" "$pty_out"
cmp -s "$TOKDIR/approver.key" "$tmp/src.pem" || fail "saving the saved key changed it"
# Not under an agent, and not under a program that fakes a terminal.
rm -rf "$TOKDIR"
mc_env
env -i "${MCENV[@]}" CLAUDECODE=1 python3 -I "$tmp/ptyrun2.py" "$APP_ID,$INST_ID" "$tmp/pty.out" "$tool" auth-app --key-file "$tmp/src.pem"
pty_out="$(tr -d '\r' <"$tmp/pty.out")"
[ "$(cat "$tmp/pty.out.rc")" = 2 ] && grep -q 'not one made by an agent session' <<<"$pty_out" && [ ! -e "$TOKDIR" ] || fail "auth-app ran under an agent" "$pty_out"
ln -sf "$(command -v python3)" "$tmp/script"
env -i "${MCENV[@]}" "$tmp/script" -I "$tmp/ptyrun2.py" "$APP_ID,$INST_ID" "$tmp/pty.out" "$tool" auth-app --key-file "$tmp/src.pem"
pty_out="$(tr -d '\r' <"$tmp/pty.out")"
[ "$(cat "$tmp/pty.out.rc")" = 2 ] && grep -q 'not one made by script' <<<"$pty_out" && [ ! -e "$TOKDIR" ] || fail "auth-app ran under a pty wrapper" "$pty_out"

# Ordinary CODEOWNERS lines are decided; syntax this matcher does not model is unknown, never a guess.
owned_case() {  # description, CODEOWNERS text, changed files (JSON), covered | free
    newcase_app
    printf '%b' "$2" >"$S/codeowners.txt"
    printf '%s' "$3" >"$S/files_160.json"
    apr_pr 160 R0
    want 0 run
    if [ "$4" = covered ]; then
        expect 160 needs-human codeowners-required
        no_app_activity "$1"
    else
        expect 160 merged "approved by"
    fi
}
owned_case "a trailing ** covers everything below" '/apps/** @team\n' '[{"filename":"apps/web/deep/x.ts"}]' covered
owned_case "a trailing ** leaves the rest" '/apps/** @team\n' '[{"filename":"libs/x.ts"}]' free
owned_case "a last-segment * is one level" '/docs/* @team\n' '[{"filename":"docs/a.md"}]' covered
owned_case "a last-segment * stops at one level" '/docs/* @team\n' '[{"filename":"docs/sub/a.md"}]' free
owned_case "a ** in the middle" 'docs/**/*.md @team\n' '[{"filename":"docs/a/b/c.md"}]' covered
owned_case "a ** in the middle, zero levels" 'docs/**/*.md @team\n' '[{"filename":"docs/c.md"}]' covered
owned_case "a ** in the middle, another suffix" 'docs/**/*.md @team\n' '[{"filename":"docs/a/b/c.py"}]' free
owned_case "an anchored pattern is not floating" 'docs/**/*.md @team\n' '[{"filename":"x/docs/a.md"}]' free
owned_case "a rooted wildcard" '/*.md @team\n' '[{"filename":"README.md"}]' covered
owned_case "a rooted wildcard stays at the root" '/*.md @team\n' '[{"filename":"docs/README.md"}]' free
owned_case "a floating extension" '*.ts @team\n' '[{"filename":"a/b/c.ts"}]' covered
owned_case "a floating directory" 'build/ @team\n' '[{"filename":"x/build/out.js"}]' covered
owned_case "a directory pattern does not own a file of that name" 'build/ @team\n' '[{"filename":"x/build"}]' free
owned_case "seven wildcards are no longer a reason to give up" '*a*b*c*d*e*f*g* @team\n' '[{"filename":"src/x.py"}]' free
for text in 'a/*/ @team\n' '[x].py @team\n' 'a\\b @team\n' '!x @team\n' 'a**b/c @team\n' "$(printf 'a%.0s' $(seq 1 600)) @team\\n"; do
    codeowners_case "pattern ${text:0:20}" "$text" waiting codeowners-unknown
done
# L4: a pattern built to make a backtracking regex blow up costs nothing.
newcase_app
printf 'a*a*a*a*a*a*b @team\n' >"$S/codeowners.txt"
printf '[{"filename":"src/%s"}]' "$(printf 'a%.0s' $(seq 1 900))" >"$S/files_161.json"
apr_pr 161 R0
start=$SECONDS
want 0 run
[ $((SECONDS - start)) -lt 15 ] || fail "a hostile CODEOWNERS pattern took $((SECONDS - start))s"
expect 161 merged "approved by"
python3 -I - "$tool" "$tmp" <<'PY' || fail "CODEOWNERS matcher unit checks failed"
import importlib.machinery, importlib.util, os, sys, time
tool, tmp = sys.argv[1:3]
sys.dont_write_bytecode = True
os.environ.update(MERGE_CAPTAIN_STATE=tmp + "/co-state", MERGE_CAPTAIN_CONFIG=tmp + "/none.toml",
                  MERGE_CAPTAIN_TOKENS=tmp + "/co-tokens")
spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
mc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mc)
cover = mc.codeowners_cover
table = [("/apps/**", "apps/x/y.py", True), ("/apps/**", "other/x", False), ("/apps/**", "apps", True),
         ("/docs/*", "docs/a.md", True), ("/docs/*", "docs/sub/a.md", False), ("/docs/*", "docs", False),
         ("docs/**/*.md", "docs/a.md", True), ("docs/**/*.md", "docs/a/b/c.md", True),
         ("docs/**/*.md", "docs/a/b/c.py", False), ("docs/**/*.md", "x/docs/a.md", False),
         ("*.py", "a/b/c.py", True), ("*.py", "a/b/c.pyc", False), ("*", "any/thing", True),
         ("docs/", "x/docs/y", True), ("docs/", "docs", False), ("/src/x.py", "src/x.py", True),
         ("/src/", "src/x", True), ("src/y.py", "src/x.py", False), ("/*.md", "README.md", True),
         ("/*.md", "a/README.md", False), ("/**", "a/b", True), ("**/x.py", "a/b/x.py", True),
         ("**/**/**/x.py", "x.py", True), ("a?c", "abc", True), ("a?c", "ac", False), ("/a/?/c", "a/b/c", True),
         ("*a*a*a*a*a*a*b", "a" * 800, False), ("/*/*/*/*/*/*/*/*/x", "a/a/a/a/a/a/a/a/y", False)]
for pattern, path, want in table:
    got = cover(pattern + " @t\n", [path])
    assert got is want, (pattern, path, got, want)
assert cover("* @a\n/src/\n", ["src/x"]) is False, "a line with no owner releases the path"
assert cover("* @a\n/src/ @b\n", ["src/x"]) is True
assert cover("/docs/ @a\n", ["src/x"]) is False
for bad in ("[a]", "a\\b", "!a", "a/*/", "a**b", "", "x" * 600):
    assert bad == "" or cover(bad + " @t\n", ["a/b"]) is None, bad
assert cover("# only a comment\n\n", ["a"]) is False
assert cover("/a @t\n", ["x/" * 40 + "y"]) is None and cover("/a @t\n", ["y" * 2000]) is None
start = time.time()
for _ in range(50):
    assert cover("a*a*a*a*a*a*a*a*b @t\n", ["a" * 1000]) is False
    assert cover("**/**/**/**/**/**/**/**/a*a*a*b @t\n", ["/".join(["a" * 30] * 30)]) is False
assert time.time() - start < 5, time.time() - start
PY
newcase_app
printf '*.md @team\n' >"$S/codeowners.txt"
apr_pr 129 R0
want 0 run
expect 129 merged "approved by"
newcase_app
printf '/x/**/**/**/**/**/**/**/**/y.py @team\n' >"$S/codeowners.txt"
printf '[{"filename":"x/a/b/y.py"}]' >"$S/files_130.json"
apr_pr 130 R0
want 0 run
expect 130 needs-human codeowners-required
# L1/L2/L3: absence needs a listing that worked; the file must be base64 text, with or without a BOM.
newcase_app
printf '* @team\n' >"$S/codeowners.txt"
echo x >"$S/codeowners_404"
apr_pr 131 R0
want 0 run
expect 131 waiting codeowners-unknown
no_app_activity "a listed file that cannot be fetched"
newcase_app
printf '* @team\n' >"$S/codeowners.txt"
echo none >"$S/codeowners_encoding"
apr_pr 131 R0
want 0 run
expect 131 waiting codeowners-unknown
newcase_app
printf '* @team\n' >"$S/codeowners.txt"
echo symlink >"$S/codeowners_type"
apr_pr 131 R0
want 0 run
expect 131 waiting codeowners-unknown
newcase_app
printf '* @team\n' >"$S/codeowners.txt"
echo x >"$S/listing_fail"
apr_pr 131 R0
want 0 run
expect 131 waiting codeowners-unknown
newcase_app
printf '\xef\xbb\xbf* @team\n' >"$S/codeowners.txt"
apr_pr 131 R0
want 0 run
expect 131 needs-human codeowners-required
no_app_activity "a CODEOWNERS file with a byte order mark"
newcase_app
apr_pr 131 R0
want 0 run
expect 131 merged "approved by"
grep -q 'contents/?ref=main' "$S/gh.log" || fail "the base tree was not listed" "$(cat "$S/gh.log")"

finish
