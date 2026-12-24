#!/usr/bin/env bash
# Covers executable_merge-captain and its shipped merge-captain.toml. Both are named here because agent-propose picks
# a changed file's tests by searching each test for the name, and does not follow the sourced harness.
# shellcheck disable=SC2015,SC2016  # `A && B || fail` exits; fixtures are deliberately unexpanded
# shellcheck disable=SC2034,SC2154  # variables cross the sourced harness, which lint does not follow
set -euo pipefail
# shellcheck disable=SC1091  # dynamic path resolved at runtime
. "$(cd "$(dirname "$0")/.." && pwd)/merge_captain_lib.sh"

# ── Per-owner tokens ──
# Fake tokens are joined at runtime like the other credential fixtures. Stubs record only a hash of what they were
# given, so a grep for the real string over the whole temp dir proves it was written nowhere.
mkmeta() {  # owner login expires|null
    local exp="\"$3\""
    [ "$3" != null ] || exp=null
    printf '{"login":"%s","saved_at":"2026-10-01T00:00:00Z","expires":%s}\n' "$2" "$exp" >"$TOKDIR/$1.meta"
    chmod 600 "$TOKDIR/$1.meta"
}
two_owners() {  # beta/live beside the acme repositories, with an R0 pull request on each live repo
    printf '[[repo]]\nname = "beta/live"\nmode = "live"\nmax_tier = "R2"\n' >>"$CFG"
    fx pr 1
    fx class 1 R0 tags=docs reasons=docs:R0:README.md
    fx pr 2 repo=beta/live
    fx class 2 R0 tags=docs reasons=docs:R0:README.md
}
token_strays() {  # files holding a token's text, other than the fixtures that are meant to
    grep -rlF --exclude-dir=tokens --exclude-dir=realtokens --exclude-dir=unit-tokens --exclude=merge_fail -- "$1" "$tmp" || true
}
calls_use() {  # owner=sha ...: every gh call carried the credential of the owner it was about, and each owner was seen
    python3 -I - "$S/gh.calls" "$@" <<'PY'
import json, sys
want = dict(a.split("=", 1) for a in sys.argv[2:])
seen = set()
for line in open(sys.argv[1]):
    argv = json.loads(line)["argv"]
    if argv == ["api", "rate_limit"]:
        # Names no repository; the credential it carries must still be some owner's own.
        assert json.loads(line)["gh_token_sha"] in want.values(), argv
        continue
    owner = argv[2].split("/")[0] if argv[:2] == ["repo", "view"] else None
    if "--repo" in argv:
        owner = argv[argv.index("--repo") + 1].split("/")[0]
    for a in argv:
        if a.startswith("repos/"):
            owner = a.split("/")[1]
        if a.startswith("o="):
            owner = a[2:]
    assert owner in want, f"call for {owner}: {argv}"
    got = json.loads(line)["gh_token_sha"]
    assert got == want[owner], f"{owner} call {argv} used {got}"
    seen.add(owner)
assert seen == set(want), f"saw {seen}, wanted {set(want)}"
PY
}

# The stray-file search must be able to find something, or its silence proves nothing.
printf '%s' "$TOK_ACME" >"$tmp/planted"
[ "$(token_strays "$TOK_ACME")" = "$tmp/planted" ] || fail "the stray-token search is blind"
rm -f "$tmp/planted"

# Each owner's calls use that owner's token, and not the default login nor another owner's.
newcase
two_owners
mktok acme "$TOK_ACME"
mktok beta "$TOK_BETA"
want 0 run
expect 1 merged
expect 2 merged
calls_use "acme=$(sha "$TOK_ACME")" "beta=$(sha "$TOK_BETA")" || fail "a gh call used the wrong owner's credential" "$(cat "$S/gh.calls")"

# No file for an owner: today's behaviour, the default login, and status says so.
newcase
two_owners
mktok acme "$TOK_ACME"
want 0 run
expect 1 merged
expect 2 merged
calls_use "acme=$(sha "$TOK_ACME")" "beta=$(sha "$DEFAULT_TOKEN")" || fail "an owner without a file did not get the default login" "$(cat "$S/gh.calls")"
want 0 status
grep -qE '^  acme,token,-,-,-$' "$out" && grep -qE '^  beta,default,-,-,-$' "$out" || fail "status owners" "$(cat "$out")"
grep -q '^warnings\[0\]:$' "$out" || fail "status has no definitive empty warnings" "$(cat "$out")"
# A file that is owner-only but tighter than 0600 is fine.
newcase
two_owners
mktok acme "$TOK_ACME" 400
want 0 run
expect 1 merged
calls_use "acme=$(sha "$TOK_ACME")" "beta=$(sha "$DEFAULT_TOKEN")" || fail "a 0400 token file was refused" "$(cat "$S/gh.calls")"

# A token file or directory another account can reach is not used, and the owner does not fall back to the default.
insecure_case() {  # description; leaves the run's output in $out for the caller
    want 0 run
    cp "$out" "$tmp/run.out"
    grep -qE '^  acme/live,-,-,skipped,insecure-token-file$' "$out" || fail "$1: acme/live not skipped" "$(cat "$out")"
    grep -qE '^  acme/dry,-,-,skipped,insecure-token-file$' "$out" || fail "$1: acme/dry not skipped" "$(cat "$out")"
    ! grep -q -- 'acme/' "$S/gh.log" || fail "$1: a gh call was made for the insecure owner" "$(cat "$S/gh.log")"
    grep -q '"reason": "insecure-token-file"' "$STATE/log.jsonl" || fail "$1: not logged" "$(cat "$STATE/log.jsonl")"
    want 0 status
    grep -qE '^  acme,insecure,-,-,-$' "$out" || fail "$1: status identity" "$(cat "$out")"
    grep -q 'acme token unusable' "$out" || fail "$1: status warning" "$(cat "$out")"
    cp "$tmp/run.out" "$out"
}
for m in 640 604 644 660 666 620; do
    newcase
    two_owners
    mktok acme "$TOK_ACME" "$m"
    mktok beta "$TOK_BETA"
    insecure_case "file mode $m"
    expect 2 merged
    ! grep -qF -- "$TOK_ACME" "$out" "$err" || fail "mode $m: the token was printed"
done
newcase
two_owners
mktok acme "$TOK_ACME"
mktok beta "$TOK_BETA"
chmod 755 "$TOKDIR"
want 1 run
[ ! -s "$S/gh.log" ] || fail "a gh call was made with a group-readable token directory" "$(cat "$S/gh.log")"
grep -qE '^  beta/live,-,-,skipped,insecure-token-file$' "$out" || fail "a loose directory must stop every owner" "$(cat "$out")"
newcase
two_owners
mkdir "$tmp/realtokens"
chmod 700 "$tmp/realtokens"
printf '%s\n' "$TOK_ACME" >"$tmp/realtokens/acme"
chmod 600 "$tmp/realtokens/acme"
ln -s "$tmp/realtokens" "$TOKDIR"
want 1 run
[ ! -s "$S/gh.log" ] || fail "a gh call was made through a symlinked token directory" "$(cat "$S/gh.log")"
grep -q 'insecure-token-file' "$out" || fail "symlinked directory" "$(cat "$out")"
newcase
two_owners
mktok beta "$TOK_BETA"
printf '%s\n' "$TOK_ACME" >"$tmp/real-token"
chmod 600 "$tmp/real-token"
ln -s "$tmp/real-token" "$TOKDIR/acme"
insecure_case "symlinked token file"
expect 2 merged
rm -f "$tmp/real-token"
for bad in '' 'github_pat_has a space'; do
    newcase
    two_owners
    mktok beta "$TOK_BETA"
    printf '%s' "$bad" >"$TOKDIR/acme"
    chmod 600 "$TOKDIR/acme"
    insecure_case "token file holding '${bad:0:11}'"
done
# A file that is not text: only that owner is skipped, nothing crashes, and none of its bytes reach a message or log.
newcase
two_owners
mktok beta "$TOK_BETA"
printf 'BINARYMARKER\377\376\200\201' >"$TOKDIR/acme"
chmod 600 "$TOKDIR/acme"
insecure_case "binary token file"
expect 2 merged
grep -q 'acme token unusable (unreadable token file)' "$out" || mc status
grep -q 'unreadable token file' "$out" || fail "a binary token file has no reason in status" "$(cat "$out")"
want 0 explain acme/live#1
grep -q '^would: skipped' "$out" || fail "explain with a binary token file" "$(cat "$out")"
! grep -rqF 'BINARYMARKER' "$out" "$err" "$STATE" "$S/gh.log" || fail "a binary token file's content reached a message or log"
! grep -q 'Traceback' "$err" || fail "a binary token file crashed the tool" "$(cat "$err")"

# GitHub owners are case-insensitive: a token is saved and found under the lower-case name.
newcase
printf '[[repo]]\nname = "Beta/live"\nmode = "live"\nmax_tier = "R2"\n' >>"$CFG"
mktok beta "$TOK_BETA"
want 0 status
grep -qE '^  Beta,token,-,-,-$' "$out" || fail "a mixed-case config owner did not find its lower-case token" "$(cat "$out")"
grep -q '^warnings\[0\]:$' "$out" || fail "a found token must not warn" "$(cat "$out")"
newcase
printf '[[repo]]\nname = "beta/live"\nmode = "live"\nmax_tier = "R2"\n' >>"$CFG"
mktok Beta "$TOK_BETA"
want 0 status
grep -qE '^  beta,default,-,-,-$' "$out" || fail "a differently-cased token file was used" "$(cat "$out")"
grep -q 'beta has a token file named Beta, which is never used' "$out" || fail "no warning for a token file that differs by case" "$(cat "$out")"
grep -q 'merge-captain auth beta' "$out" || fail "the warning does not say how to fix it" "$(cat "$out")"
! grep -qF -- "$TOK_BETA" "$out" "$err" || fail "status printed a token"

# Expiry: the day it names is the last good one; after that the owner's repositories wait, never the default login.
newcase
two_owners
mktok acme "$TOK_ACME"
mktok beta "$TOK_BETA"
mkmeta acme jdwillmsen 2026-10-22
want 0 run
grep -qE '^  acme/live,-,-,waiting,token-expired$' "$out" || fail "an expired token must make the owner wait" "$(cat "$out")"
expect 2 merged
! grep -q -- 'acme/' "$S/gh.log" || fail "an expired token fell back to another login" "$(cat "$S/gh.log")"
want 0 status
grep -qE '^  acme,token,jdwillmsen,2026-10-22,-1$' "$out" || fail "status of an expired token" "$(cat "$out")"
grep -q 'acme token expired 1 day ago' "$out" || fail "status must warn of an expired token" "$(cat "$out")"
calls_before="$(wc -l <"$S/gh.log")"
want 0 explain acme/live#1
grep -q '^would: waiting' "$out" && grep -q 'token-expired' "$out" || fail "explain with an expired token" "$(cat "$out")"
[ "$(wc -l <"$S/gh.log")" = "$calls_before" ] || fail "explain called gh with an expired token"
for spec in "2026-10-23:0:expires today" "2026-11-06:14:expires in 14 days" "2026-10-24:1:expires in 1 day"; do
    IFS=: read -r day left words <<<"$spec"
    newcase
    two_owners
    mktok acme "$TOK_ACME"
    mkmeta acme jdwillmsen "$day"
    want 0 run
    expect 1 merged
    want 0 status
    grep -qE "^  acme,token,jdwillmsen,$day,$left\$" "$out" || fail "status for $day" "$(cat "$out")"
    grep -qF -- "acme token $words" "$out" || fail "no warning for $day" "$(cat "$out")"
done
newcase
two_owners
mktok acme "$TOK_ACME"
mkmeta acme jdwillmsen 2026-11-07
want 0 status
grep -q '^warnings\[0\]:$' "$out" || fail "15 days out is not a warning" "$(cat "$out")"
mkmeta acme jdwillmsen null
want 0 status
grep -qE '^  acme,token,jdwillmsen,-,-$' "$out" && grep -q '^warnings\[0\]:$' "$out" || fail "a token with no known expiry" "$(cat "$out")"

# The token goes to gh and nowhere else: not the reviewer, not the other tools, not a log, state file or comment.
newcase
approve_setup 2 R1
mktok acme "$TOK_ACME"
printf 'denied for %s' "$TOK_ACME" >"$S/merge_fail"
want 0 run
expect 2 blocked "merge refused"
calls_use "acme=$(sha "$TOK_ACME")" || fail "gh did not get the owner's token" "$(cat "$S/gh.calls")"
[ -s "$S/claude.calls" ] || fail "no reviewer ran, so nothing was proved"
python3 -I - "$S" "$(sha "$TOK_ACME")" <<'PY' || fail "the token reached a process other than gh" "$(cat "$S/envs.log")"
import json, sys
S, tok = sys.argv[1:3]
who = set()
for line in open(f"{S}/envs.log"):
    name, *hashes = line.split()
    who.add(name)
    assert tok not in hashes, f"{name} had the token in its environment"
assert {"claude", "change-class", "agent-pace", "agent-eval"} <= who, who
for line in open(f"{S}/claude.calls"):
    assert not json.loads(line)["gh_token"], "the reviewer saw GH_TOKEN"
PY
if token_strays "$TOK_ACME" | grep -q .; then
    fail "the token was written somewhere outside its file" "$(token_strays "$TOK_ACME")"
fi
grep -q 'merge refused: denied for \[redacted\]' "$STATE/log.jsonl" || fail "a token in gh's error was not scrubbed" "$(cat "$STATE/log.jsonl")"
want 0 explain acme/live#2
if token_strays "$TOK_ACME" | grep -q .; then fail "explain leaked the token" "$(token_strays "$TOK_ACME")"; fi
python3 -I - "$tool" "$tmp" "$TOK_ACME" <<'PY' || fail "gh environment unit checks failed"
import importlib.machinery, importlib.util, os, re, sys
tool, tmp, tok = sys.argv[1:4]
sys.dont_write_bytecode = True
os.makedirs(tmp + "/unit-tokens", mode=0o700, exist_ok=True)
os.chmod(tmp + "/unit-tokens", 0o700)
with open(tmp + "/unit-tokens/acme", "w") as f:
    os.chmod(f.name, 0o600)
    f.write(tok + "\n")
os.environ.update(MERGE_CAPTAIN_STATE=tmp + "/unit-state", MERGE_CAPTAIN_CONFIG=tmp + "/none.toml",
                  MERGE_CAPTAIN_TOKENS=tmp + "/unit-tokens")
spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
mc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mc)
cap = mc.Captain({"limits": mc.LIMIT_DEFAULTS, "allow": []})
cap.repo = "acme/live"
env = cap.gh_env(["pr", "view", "1", "--repo", "acme/live"])
assert env["GH_TOKEN"] == tok
assert tok not in os.environ.values(), "the token was put in this process's environment"
for bad in (["pr", "view", "1", "--repo", "beta/live"], ["pr", "view", "1", "--repo"]):
    try:
        cap.gh_env(bad)
    except mc.Refused:
        continue
    raise SystemExit(f"a gh call for another owner was allowed: {bad}")
cap.repo = None
try:
    cap.gh_env(["api", "user"])
except mc.Refused:
    pass
else:
    raise SystemExit("a gh call with no repository in hand was allowed")
assert tok not in mc.scrub(f"failed with {tok} in the message") and "[redacted]" in mc.scrub(f"x {tok}")
# A new-shape token the captain never loaded (so not in KNOWN_SECRETS) must still go whole, "." and "-" included.
stray = "gh" + "s_" + "".join(f"Seg{i}ment-part.Piece_" for i in range(18))
for out in (mc.scrub(f"stderr: {stray} end"), mc.scrub_prompt(f"+ token = {stray}\n")):
    leaked = [seg for seg in re.split(r"[.-]", stray) if len(seg) >= 4 and seg in out]
    assert not leaked, f"a new-shape token leaked in part: {leaked[:3]}"
cap.close()
PY

# ── Fairness: caps count only real work, repositories take turns, the API budget is respected ──
fair_cfg() {  # limits as arguments; REPOS="name:mode[:cap] ..."
    {
        echo "[limits]"
        local kv r name mode rest
        for kv in "$@"; do echo "$kv"; done
        printf '[checks]\nignore = []\n[reviewers]\nproviders = ["claudeAgent"]\n'
        echo '[authors]'
        echo 'allow = ["jdwillmsen", "renovate[bot]"]'
        for r in $REPOS; do
            name="${r%%:*}"
            rest="${r#*:}"
            mode="${rest%%:*}"
            printf '[[repo]]\nname = "%s"\nmode = "%s"\nmax_tier = "R2"\n' "$name" "$mode"
            if [ "$rest" != "$mode" ]; then printf 'max_prs_per_repo = %s\n' "${rest#*:}"; fi
        done
    } >"$CFG"
}
flood() {  # repo first last [fx args]: open pull requests that stay open (they conflict), each needing a decision
    local repo="$1" n
    for n in $(seq "$2" "$3"); do
        fx pr "$n" repo="$repo" mergeable=CONFLICTING "${@:4}"
        fx class "$n" R0
    done
}
examined_count() {  # repo: pull requests of that repo the run read in full
    { grep -E "^pr view [0-9]+ --repo $1 --json number,title" "$S/gh.log" || true; } | wc -l
}
decision_repos() { sed -n '/^decisions/,$p' "$out" | tail -n +2 | cut -d, -f1 | tr -d ' ' | uniq; }
first_repo() { decision_repos | sed -n 1p; }
at_minute() { NOW="2026-10-23T20:$(printf '%02d' "$1"):00Z"; }
cursor() {  # group: the repository the next walk of that group starts at
    python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], "-"))' "$STATE/rotation.json" "$1"
}

# A repository that eats the shared cap after being served moves the cursor on, so it cannot hold the walk.
newcase
REPOS="acme/a:live acme/b:live acme/c:live" fair_cfg max_prs_per_run=4 max_prs_per_repo=100 max_merges_per_hour=1000
flood acme/a 1 6
flood acme/b 21 22
flood acme/c 31 32
at_minute 1
want 0 run
[ "$(examined_count acme/a)" = 4 ] || fail "the shared cap did not stop the first repository at 4" "$(cat "$out")"
[ "$(cursor live)" = acme/b ] || fail "a repository the shared cap cut short kept the cursor" "$(cat "$STATE/rotation.json")"
at_minute 2
want 0 run
[ "$(first_repo)" = acme/b ] || fail "the next run did not start at the next repository" "$(cat "$out")"

# Twelve, three and two open pull requests, caps too small for one run to reach them all.
newcase
REPOS="acme/a:live acme/b:live acme/c:live" fair_cfg max_prs_per_run=5 max_prs_per_repo=3 max_merges_per_hour=1000
flood acme/a 1 12
flood acme/b 21 23
flood acme/c 31 32
at_minute 1
want 0 run
[ "$(examined_count acme/a)" = 3 ] || fail "the per-repository cap of 3 was not held on the first repository" "$(cat "$out")"
[ "$(examined_count acme/b)" = 2 ] || fail "the run cap of 5 was not held" "$(cat "$out")"
[ "$(first_repo)" = acme/a ] || fail "the first run did not start at the top of the list" "$(cat "$out")"
grep -qE '^deferred: [1-9]' "$out" || fail "a run with work left over should say how much" "$(cat "$out")"
expect 4 skipped repo-cap
expect 23 skipped run-cap
[ "$(cursor live)" = acme/c ] || fail "the cursor should pass the repository the shared cap cut short" "$(cat "$STATE/rotation.json")"
[ "$(stat -c %a "$STATE/rotation.json" "$STATE/examined.json" | sort -u)" = 600 ] || fail "fairness state is not 0600"
[ -z "$(find "$STATE" -name '*.tmp')" ] || fail "an atomic write left a temporary file behind"
if grep -qE 'repo-cap|run-cap' "$STATE/log.jsonl"; then fail "a deferred pull request was written to the log"; fi
# A new process reads the cursor: the second run opens with the repository after the one the first ran out in.
at_minute 2
want 0 run
[ "$(first_repo)" = acme/c ] || fail "the cursor did not survive a restart" "$(cat "$out")"
for i in 3 4 5 6 7 8 9 10 11 12; do
    at_minute "$i"
    want 0 run
done
python3 -I - "$S/gh.log" "$STATE/examined.json" <<'PY' || fail "a pull request went unexamined, or one was examined twice before its neighbours"
import json, re, sys
views = [(int(m.group(1)), m.group(2)) for line in open(sys.argv[1])
         if (m := re.match(r"pr view (\d+) --repo (\S+) --json number,title", line))]
seen = {n for n, _ in views}
want = set(range(1, 13)) | {21, 22, 23, 31, 32}
assert seen == want, sorted(want - seen)
a_views = [n for n, r in views if r == "acme/a"]
assert len(set(a_views[:12])) == 12, f"acme/a repeated before all twelve were seen: {a_views[:12]}"
assert set(json.load(open(sys.argv[2]))) == {f"{r}#{n}" for n, r in views}
PY
want 0 status
for needle in "^rotation:" "^  live_next: " "^  deferred_last_run: " "^  examined_tracked: 17" "^  max_prs_per_repo: 3" \
    "^repo_caps\[3\]{name,max_prs_per_repo}:" "^  acme/a,3"; do
    grep -qE -- "$needle" "$out" || fail "status lacks $needle" "$(cat "$out")"
done
# A damaged cursor starts the walk at the top again instead of failing the run.
printf 'not json' >"$STATE/rotation.json"
at_minute 13
want 0 run
[ "$(first_repo)" = acme/a ] || fail "a damaged rotation file should start at the top" "$(cat "$out")"
# Narrowed and pretend runs leave the rotation and the examination times alone.
cp "$STATE/rotation.json" "$tmp/rot.before"
cp "$STATE/examined.json" "$tmp/exam.before"
at_minute 14
want 0 run --dry-run
want 0 run --repo acme/c
if ! cmp -s "$STATE/rotation.json" "$tmp/rot.before" || ! cmp -s "$STATE/examined.json" "$tmp/exam.before"; then
    fail "a --dry-run or --repo run moved the fairness state"
fi

# A flood of Renovate pull requests in one repository cannot use the whole run.
newcase
REPOS="acme/a:live acme/b:live acme/c:live" fair_cfg max_merges_per_hour=1000
flood acme/a 1 30 'author={"login":"app/renovate","is_bot":true}'
flood acme/b 41 42
flood acme/c 51 52
at_minute 1
want 0 run
[ "$(examined_count acme/a)" = 4 ] || fail "the flooded repository went past its cap of 4" "$(cat "$out")"
{ [ "$(examined_count acme/b)" = 2 ] && [ "$(examined_count acme/c)" = 2 ]; } || fail "the flood starved its neighbours" "$(cat "$out")"
[ "$(count ',repo-cap$' "$out")" = 26 ] || fail "26 of the flood should wait for another run" "$(cat "$out")"
grep -q '^deferred: 26' "$out" || fail "deferred count" "$(cat "$out")"
# A repository stopped by its own cap when the run budget ends has had its turn: the next run starts elsewhere.
newcase
REPOS="acme/a:live acme/b:live acme/c:live" fair_cfg max_prs_per_run=6 max_prs_per_repo=3 max_merges_per_hour=1000
flood acme/a 1 6
flood acme/b 21 26
flood acme/c 41 46
firsts=""
for i in 1 2 3; do
    at_minute "$i"
    want 0 run
    firsts="$firsts $(first_repo)"
done
[ "$firsts" = " acme/a acme/c acme/b" ] || fail "each repository should be first in line once, the one left out first" "$firsts"
[ "$(examined_count acme/a)" = 6 ] || fail "acme/a should have been served in two of the three runs" "$(cat "$S/gh.log")"

# A per-repository override beats the default.
newcase
REPOS="acme/a:live:7 acme/b:live" fair_cfg max_merges_per_hour=1000
flood acme/a 1 20
flood acme/b 41 50
want 0 run
{ [ "$(examined_count acme/a)" = 7 ] && [ "$(examined_count acme/b)" = 4 ]; } || fail "the per-repository override or default" "$(cat "$out")"
newcase
REPOS="acme/a:live:0" fair_cfg
want 1 run
grep -q 'max_prs_per_repo must be a positive integer' "$out" || fail "a zero repository cap was accepted" "$(cat "$out")"

# Dry-run repositories have a budget of their own and are walked after the live ones.
newcase
REPOS="acme/dry:dry-run acme/live:live" fair_cfg max_prs_per_run=3 max_dry_prs_per_run=2 max_prs_per_repo=50 max_merges_per_hour=1000
flood acme/dry 1 20
flood acme/live 61 63
at_minute 1
want 0 run
[ "$(examined_count acme/live)" = 3 ] || fail "dry-run work took the live budget" "$(cat "$out")"
[ "$(examined_count acme/dry)" = 2 ] || fail "the dry budget was not its own" "$(cat "$out")"
[ "$(first_repo)" = acme/live ] || fail "a dry-run repository was walked before the live one" "$(cat "$out")"
[ "$(count 'acme/dry,[0-9]+,-,skipped,dry-cap' "$out")" = 18 ] || fail "dry overflow should be dry-cap" "$(cat "$out")"
if grep -q 'acme/live.*run-cap' "$out"; then fail "live work hit the run cap" "$(cat "$out")"; fi
# --dry-run is one pretend run over everything, on the run budget.
at_minute 2
want 0 run --dry-run --max-prs 4
[ "$(count 'blocked' "$out")" = 4 ] || fail "--dry-run should honour --max-prs" "$(cat "$out")"

# Pull requests that need no work consume no cap and cost no call.
newcase
REPOS="acme/live:live" fair_cfg max_prs_per_run=2 max_prs_per_repo=2 max_merges_per_hour=1000
fx pr 1 isDraft=true
fx pr 2 isDraft=true
fx pr 3 'labels=[{"name":"hold"}]'
fx pr 4 'labels=[{"name":"no-agent-merge"}]'
fx pr 5 'author={"login":"stranger","is_bot":false}'
fx pr 6 baseRefName=dev
for n in 1 2 3 4 5 6; do fx class "$n" R0; done
flood acme/live 7 8
want 0 run
expect 1 skipped draft
expect 3 skipped "label hold"
expect 4 skipped "label no-agent-merge"
expect 5 skipped author-not-allowed
expect 6 skipped base-not-default
expect 7 blocked
expect 8 blocked
grep -q '^deferred: 0' "$out" || fail "pre-filtered pull requests were counted as deferred" "$(cat "$out")"
{ [ "$(count '^pr view [1-6] ' "$S/gh.log")" = 0 ] && [ "$(count '--pr [1-6] ' "$S/class.log")" = 0 ]; } ||
    fail "a pre-filtered pull request cost a per-PR call" "$(cat "$S/gh.log")"
[ "$(count '^pr list' "$S/gh.log")" = 1 ] || fail "more than one list call per repository"
grep '^pr list' "$S/gh.log" | grep -q updatedAt || fail "the list call does not ask for updatedAt"
python3 -I -c 'import json,sys; k=json.load(open(sys.argv[1])); assert set(k)=={"acme/live#7","acme/live#8"}, k' "$STATE/examined.json" ||
    fail "a pre-filtered pull request was marked examined"

# examined.json forgets pull requests that closed, repositories that are gone, and is bounded.
newcase
REPOS="acme/a:live acme/b:live" fair_cfg max_merges_per_hour=1000
flood acme/a 1 4
flood acme/b 21 22
touch "$S/list_fail_acme_b"
mkdir -p "$STATE"
python3 -I - "$STATE/examined.json" <<'PY'
import json, sys
rows = {"gone/repo#9": "2026-10-01T00:00:00Z", "junk": "2026-10-01T00:00:00Z", "acme/a#4": "2026-10-01T00:00:00Z",
        "acme/a#99": "2026-10-01T00:00:00Z"}
rows.update({f"acme/b#{1000 + i}": f"2026-10-0{1 + i % 9}T00:{i // 60 % 60:02d}:{i % 60:02d}Z" for i in range(2500)})
json.dump(rows, open(sys.argv[1], "w"))
PY
at_minute 1
want 0 run
python3 -I - "$STATE/examined.json" <<'PY' || fail "examined.json was not pruned or bounded" "$(head -c 600 "$STATE/examined.json")"
import json, sys
k = json.load(open(sys.argv[1]))
assert "gone/repo#9" not in k and "junk" not in k, "unknown repository or malformed key kept"
assert "acme/a#99" not in k, "a closed pull request was kept"
assert all(f"acme/a#{n}" in k for n in (1, 2, 3, 4)), "a fresh examination is missing"
assert len(k) == 2000, len(k)
assert any(x.startswith("acme/b#") for x in k), "entries of a repo that failed to list must survive"
PY
rm -f "$S/list_fail_acme_b"
python3 -I - "$S/list_acme_a.json" <<'PY'
import json, sys
json.dump([1, 2], open(sys.argv[1], "w"))
PY
at_minute 2
want 0 run
python3 -I - "$STATE/examined.json" <<'PY' || fail "closed pull requests stayed in examined.json" "$(head -c 400 "$STATE/examined.json")"
import json, sys
k = json.load(open(sys.argv[1]))
assert {x for x in k if x.startswith("acme/a#")} == {"acme/a#1", "acme/a#2"}, sorted(k)[:6]
assert not [x for x in k if x.startswith("acme/b#1")], "the repo that listed this time keeps only open pull requests"
PY

# examined.json written by hand or by a bug: a time that is not a finite moment is dropped, one in the future is
# clamped to now, and the file comes back clean without the run losing its summary.
newcase
REPOS="acme/a:live" fair_cfg max_prs_per_run=2 max_prs_per_repo=100 max_merges_per_hour=1000
flood acme/a 1 11
mkdir -p "$STATE"
python3 -I - "$STATE/examined.json" <<'PY'
import json, sys
rows = {"acme/a#1": "2030-01-01T00:00:00Z", "acme/a#2": "1e20", "acme/a#3": "inf", "acme/a#4": "nan",
        "acme/a#5": "9" * 400, "acme/a#6": 5, "acme/a#7": [1], "acme/a#8": None, "acme/a#9": "garbage",
        "acme/a#10": "-5", "acme/a#11": "2026-10-01T00:00:00Z"}
json.dump(rows, open(sys.argv[1], "w"))
PY
at_minute 0
want 0 run
grep -q '^run: ' "$out" || fail "a run over a damaged examined.json lost its summary" "$(cat "$out" "$err")"
if grep -q Traceback "$err"; then fail "a damaged examined.json crashed the run" "$(cat "$err")"; fi
python3 -I - "$STATE/examined.json" <<'PY' || fail "examined.json was not rewritten clean" "$(cat "$STATE/examined.json")"
import json, re, sys
k = json.load(open(sys.argv[1]))
assert all(isinstance(v, str) and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", v) and v <= "2026-10-23T20:00:00Z"
           for v in k.values()), k
assert k["acme/a#1"] == "2026-10-23T20:00:00Z", "a future date should be clamped to now"
assert k["acme/a#2"] == "2026-10-23T20:00:00Z", "an absurdly large time should be clamped to now"
assert k["acme/a#11"] == "2026-10-01T00:00:00Z", "a good entry was altered"
assert not {"acme/a#5", "acme/a#6", "acme/a#7", "acme/a#8", "acme/a#9", "acme/a#10"} & set(k), sorted(k)
PY
# A clamped entry is "just examined", so it no longer outranks a repository's other pull requests for ever.
at_minute 1
want 0 run
[ "$(examined_count acme/a)" = 4 ] || fail "the second run served the wrong pull requests" "$(cat "$S/gh.log")"
want 0 status
grep -q '^  examined_tracked: ' "$out" || fail "status over a damaged examined.json" "$(cat "$out" "$err")"

# Deeply nested state reads as empty instead of crashing.
newcase
REPOS="acme/a:live" fair_cfg max_prs_per_repo=100 max_merges_per_hour=1000
flood acme/a 1 2
mkdir -p "$STATE"
python3 -I -c 'import sys; open(sys.argv[1], "w").write("[" * 100000 + "]" * 100000)' "$STATE/examined.json"
python3 -I -c 'import sys; open(sys.argv[1], "w").write("[" * 100000 + "]" * 100000)' "$STATE/rotation.json"
at_minute 0
want 0 run
grep -q '^run: ' "$out" || fail "deeply nested state lost the summary" "$(cat "$out" "$err")"
if grep -q Traceback "$err"; then fail "deeply nested state crashed the run" "$(cat "$err")"; fi
python3 -I -c 'import json,sys; assert set(json.load(open(sys.argv[1]))) == {"acme/a#1", "acme/a#2"}' "$STATE/examined.json" ||
    fail "deeply nested examined.json was not rewritten" "$(head -c 300 "$STATE/examined.json")"
python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$STATE/rotation.json" ||
    fail "deeply nested rotation.json was not rewritten" "$(head -c 300 "$STATE/rotation.json")"
want 0 status
# Saving the fairness state can fail for any reason; the run still ends with its summary.
newcase
REPOS="acme/a:live" fair_cfg max_prs_per_repo=100 max_merges_per_hour=1000
flood acme/a 1 2
mkdir -p "$STATE/examined.json"
at_minute 0
want 0 run
grep -q '^run: ' "$out" || fail "a failed save lost the summary" "$(cat "$out" "$err")"
[ "$(count 'fairness state not saved' "$err")" = 1 ] || fail "a failed save should say so once" "$(cat "$err")"
if grep -q Traceback "$err"; then fail "a failed save crashed the run" "$(cat "$err")"; fi
rmdir "$STATE/examined.json"

# The API budget: low in either pool stops the run once; exactly the floor is enough; an unreadable answer is not low.
newcase
REPOS="acme/live:live acme/dry:dry-run" fair_cfg max_merges_per_hour=1000
fx pr 1
fx class 1 R0 tags=docs reasons=docs:R0:README.md
fx pr 2 repo=acme/dry
fx class 2 R0
echo '{"core": 499, "graphql": 4000}' >"$S/rate_limit.json"
want 0 run
grep -qE '^  null,-,-,skipped,api-budget$' "$out" || fail "a low REST budget should stop the run" "$(cat "$out")"
grep -q '^decisions\[1\]' "$out" || fail "the stop should be one row" "$(cat "$out")"
[ "$(count '^pr (list|view|merge)' "$S/gh.log")" = 0 ] || fail "a run called off for budget still touched pull requests" "$(cat "$S/gh.log")"
[ "$(count 'api-budget' "$STATE/log.jsonl")" = 1 ] || fail "the stop should be logged once" "$(cat "$STATE/log.jsonl")"
grep -q 'api budget low' "$err" || fail "the reason is not on stderr" "$(cat "$err")"
[ ! -e "$STATE/rotation.json" ] || fail "a stopped run touched the rotation"
echo '{"core": 4000, "graphql": 120}' >"$S/rate_limit.json"
want 0 run
grep -qE '^  null,-,-,skipped,api-budget$' "$out" || fail "a low GraphQL budget should stop the run" "$(cat "$out")"
echo '{"core": 500, "graphql": 500}' >"$S/rate_limit.json"
want 0 run
expect 1 merged
newcase
REPOS="acme/live:live" fair_cfg max_merges_per_hour=1000
fx pr 1
fx class 1 R0 tags=docs reasons=docs:R0:README.md
touch "$S/rate_limit_bad"
want 0 run
expect 1 merged
# An answer of any other shape is unknown, not low: the run goes ahead, says so once, and prints no traceback.
python3 -I -c 'import sys; open(sys.argv[1], "w").write("[" * 100000 + "]" * 100000)' "$tmp/deep.json"
for shape in '{"resources":{"core":"x"}}' '{"resources":"x"}' '{"resources":null}' '{"resources":[1]}' '[]' '"text"' 'null' \
    '7' '{}' '{"resources":{"core":[],"graphql":{"remaining":10}}}' '{"resources":{"core":{"remaining":9},"graphql":5}}' \
    "$(cat "$tmp/deep.json")"; do
    newcase
    REPOS="acme/live:live" fair_cfg max_merges_per_hour=1000
    fx pr 1
    fx class 1 R0 tags=docs reasons=docs:R0:README.md
    printf '%s\n' "$shape" >"$S/rate_limit_raw"
    want 0 run
    if grep -q Traceback "$err"; then fail "an odd rate_limit answer crashed the run: ${shape:0:60}" "$(cat "$err")"; fi
    expect 1 merged
    [ "$(count 'api budget unknown' "$err")" = 1 ] || fail "an odd answer should be logged once: ${shape:0:60}" "$(cat "$err")"
done
# One owner low does not stop the others: each owner's token has a budget of its own.
newcase
two_owners
mktok acme "$TOK_ACME"
mktok beta "$TOK_BETA"
echo '{"core": 10, "graphql": 4000}' >"$S/rate_limit_$(sha "$TOK_BETA").json"
want 0 run
expect 1 merged
grep -qE '^  beta/live,-,-,skipped,api-budget$' "$out" || fail "the low owner should be skipped alone" "$(cat "$out")"
if grep -q -- '--repo beta/live' "$S/gh.log"; then fail "a call was made for the owner with no budget" "$(cat "$S/gh.log")"; fi
[ "$(count '^api rate_limit' "$S/gh.log")" = 2 ] || fail "one budget read per owner" "$(cat "$S/gh.log")"

# The kill switch and the deadline behave as they did.
newcase
REPOS="acme/a:live acme/dry:dry-run" fair_cfg max_merges_per_hour=1000
flood acme/a 1 3
flood acme/dry 41 42
at_minute 1
want 0 run
cp "$STATE/rotation.json" "$tmp/rot.before"
want 0 pause
at_minute 2
want 0 run
grep -q '^paused: true' "$out" || fail "a paused run should say so" "$(cat "$out")"
[ "$(count '^api rate_limit|^pr list' "$S/gh.log")" = 3 ] || fail "a paused run called the API" "$(cat "$S/gh.log")"
cmp -s "$STATE/rotation.json" "$tmp/rot.before" || fail "a paused run moved the cursor"
want 0 resume
newcase
REPOS="acme/a:live acme/b:live" fair_cfg max_merges_per_hour=1000
flood acme/a 1 3
flood acme/b 21 22
mkdir -p "$STATE"
echo '{"live": "acme/b"}' >"$STATE/rotation.json"
MERGE_CAPTAIN_DEADLINE_S=0.001 want 0 run
expect 21 skipped deadline
grep -q '^deferred: [1-9]' "$out" || fail "work held back by the deadline should count as deferred" "$(cat "$out")"
[ "$(count 'merge-captain: deadline' "$err")" = 1 ] || fail "the deadline was not logged once" "$(cat "$err")"
[ "$(cursor live)" = acme/b ] || fail "a deadline must leave the cursor on the repository it could not finish" "$(cat "$STATE/rotation.json")"
[ "$(first_repo)" = acme/b ] || fail "the walk should have started at the cursor" "$(cat "$out")"
NOW="2026-10-23T20:00:00Z"

# ── auth: a person at a terminal only ──

newcase
for mode in none stdin stderr; do
    ptyrun "$mode" "$TOK_ACME" auth acme
    [ "$pty_rc" = 2 ] || fail "auth with $mode as the only terminal exited $pty_rc, want 2" "$pty_out"
    grep -q 'needs a person at a terminal' <<<"$pty_out" || fail "auth refusal ($mode) is unclear" "$pty_out"
    [ ! -e "$TOKDIR" ] || fail "auth ($mode) touched the token directory"
    [ ! -s "$S/gh.log" ] || fail "auth ($mode) called gh"
    ! grep -qF -- "$TOK_ACME" <<<"$pty_out" || fail "auth ($mode) printed the token"
done
ptyrun none - auth acme --remove
[ "$pty_rc" = 2 ] || fail "auth --remove must also need a terminal" "$pty_out"

# Success on a pty: the token is typed, never shown, and ends up as an owner-only file next to its metadata.
newcase
printf '2026-12-01 08:00:00 UTC' >"$S/whoami_expiry"
ptyrun full "$TOK_ACME" auth acme
[ "$pty_rc" = 0 ] || fail "auth failed" "$pty_out"
grep -q '^owner: acme$' <<<"$pty_out" && grep -q '^login: jdwillmsen$' <<<"$pty_out" && grep -q '^expires: 2026-12-01$' <<<"$pty_out" ||
    fail "auth output" "$pty_out"
! grep -qF -- "$TOK_ACME" <<<"$pty_out" || fail "auth echoed the token" "$pty_out"
! grep -qF -- "${FP}" <<<"$pty_out" || fail "auth echoed part of the token" "$pty_out"
[ "$(mode_of "$TOKDIR")" = 700 ] && [ "$(mode_of "$TOKDIR/acme")" = 600 ] && [ "$(mode_of "$TOKDIR/acme.meta")" = 600 ] ||
    fail "token files need 0700/0600" "$(stat -c '%n %a' "$TOKDIR" "$TOKDIR"/*)"
[ "$(cat "$TOKDIR/acme")" = "$TOK_ACME" ] || fail "the file must hold exactly the token"
[ "$(find "$TOKDIR" -mindepth 1 -printf '%f\n' | sort | tr '\n' ' ')" = "acme acme.meta " ] ||
    fail "stray files in the token directory" "$(find "$TOKDIR" -mindepth 1)"
python3 -I - "$TOKDIR/acme.meta" <<'PY' || fail "meta content" "$(cat "$TOKDIR/acme.meta")"
import json, sys
m = json.load(open(sys.argv[1]))
assert m["login"] == "jdwillmsen" and m["expires"] == "2026-12-01" and m["saved_at"], m
assert set(m) == {"login", "saved_at", "expires"}, m
PY
grep -q '"argv": \["api", "-i", "user"\]' "$S/gh.calls" || fail "auth did not ask gh who the token is" "$(cat "$S/gh.calls")"
python3 -I - "$S/gh.calls" "$(sha "$TOK_ACME")" <<'PY' || fail "gh ran with the wrong credential during auth"
import json, sys
calls = [json.loads(line) for line in open(sys.argv[1])]
assert len(calls) == 1 and calls[0]["gh_token_sha"] == sys.argv[2], calls
PY
if token_strays "$TOK_ACME" | grep -q .; then fail "auth wrote the token outside its file" "$(token_strays "$TOK_ACME")"; fi
mc status
grep -qE '^  acme,token,jdwillmsen,2026-12-01,39$' "$out" || fail "status after auth" "$(cat "$out")"
! grep -qF -- "$TOK_ACME" "$out" "$err" || fail "status printed the token"
# The saved token is what the next run uses.
two_owners
want 0 run
expect 1 merged
grep -qF "$(sha "$TOK_ACME")" "$S/gh.calls" || fail "run did not use the saved token"

# A second auth replaces the file; --expires wins over the header; a loose directory is tightened.
chmod 755 "$TOKDIR"
printf 'otherlogin' >"$S/whoami_login"
ptyrun full "$TOK_NEW" auth acme --expires 2027-01-01
[ "$pty_rc" = 0 ] || fail "second auth failed" "$pty_out"
grep -q '^login: otherlogin$' <<<"$pty_out" && grep -q '^expires: 2027-01-01$' <<<"$pty_out" || fail "second auth output" "$pty_out"
[ "$(cat "$TOKDIR/acme")" = "$TOK_NEW" ] || fail "the second auth did not replace the token"
[ "$(mode_of "$TOKDIR")" = 700 ] || fail "a loose token directory was not tightened"
! grep -qF -- "$TOK_NEW" <<<"$pty_out" || fail "second auth echoed the token"

# No expiry from the header or the flag is recorded as none, and says so.
newcase
printf '[[repo]]\nname = "beta/live"\nmode = "live"\nmax_tier = "R2"\n' >>"$CFG"
ptyrun full "$TOK_BETA" auth beta
[ "$pty_rc" = 0 ] || fail "auth without an expiry failed" "$pty_out"
grep -q '^expires: none$' <<<"$pty_out" || fail "auth without an expiry" "$pty_out"
mc status
grep -qE '^  beta,token,jdwillmsen,-,-$' "$out" || fail "status of a token with no expiry" "$(cat "$out")"

# What auth refuses to save, and what it says: never the token, never a file.
refused() {  # description, wanted exit, wanted words, token, auth args...
    local what="$1" want_rc="$2" words="$3" token="$4"
    shift 4
    newcase
    printf '[[repo]]\nname = "beta/live"\nmode = "live"\nmax_tier = "R2"\n' >>"$CFG"
    [ "$token" != fail ] || echo x >"$S/whoami_fail"
    ptyrun full "${token/fail/$TOK_ACME}" "$@"
    [ "$pty_rc" = "$want_rc" ] || fail "$what: exited $pty_rc, want $want_rc" "$pty_out"
    grep -qF -- "$words" <<<"$pty_out" || fail "$what: no '$words' in the message" "$pty_out"
    ! grep -qF -- "${token/fail/$TOK_ACME}" <<<"$pty_out" || fail "$what: the token was printed" "$pty_out"
    [ ! -e "$TOKDIR/acme" ] && [ ! -e "$TOKDIR/acme.meta" ] || fail "$what: a file was written"
}
refused "classic token" 1 "classic token" "$TOK_CLASSIC" auth acme
! grep -q 'ClassicClassic' <<<"$pty_out" || fail "classic token: part of it was printed"
[ ! -s "$S/gh.log" ] || fail "a refused token was still sent to gh"
refused "not a token" 1 "fine-grained" "hunter2hunter2hunter2hunter2hunter2" auth acme
refused "gho_ login token" 1 "not a personal access token" "${GP/p_/o_}OAuthOAuthOAuthOAuthOAuthOAuth" auth acme
refused "gh rejects the token" 1 "did not accept" fail auth acme
grep -q 'redacted' <<<"$pty_out" || fail "the token in gh's error was not cut" "$pty_out"
refused "unknown owner" 2 "owns no repository" "$TOK_ACME" auth nobody
refused "bad owner name" 2 "not a GitHub owner name" "$TOK_ACME" auth '../x'
refused "bad expiry" 2 "YYYY-MM-DD" "$TOK_ACME" auth acme --expires tomorrow
refused "impossible expiry" 2 "YYYY-MM-DD" "$TOK_ACME" auth acme --expires 2026-13-45
refused "past expiry" 2 "already in the past" "$TOK_ACME" auth acme --expires 2026-10-22
[ ! -s "$S/gh.log" ] || fail "an invalid request still reached gh"
# Nothing typed at all.
newcase
ptyrun full "" auth acme
[ "$pty_rc" = 1 ] && grep -q 'no token entered' <<<"$pty_out" || fail "an empty token" "$pty_out"

# --remove deletes the file and its metadata, and says whether there was one.
newcase
mktok acme "$TOK_ACME"
mkmeta acme jdwillmsen 2026-12-01
ptyrun full - auth acme --remove
[ "$pty_rc" = 0 ] && grep -q '^removed: true$' <<<"$pty_out" || fail "remove" "$pty_out"
[ ! -e "$TOKDIR/acme" ] && [ ! -e "$TOKDIR/acme.meta" ] || fail "remove left files"
ptyrun full - auth acme --remove
[ "$pty_rc" = 0 ] && grep -q '^removed: false$' <<<"$pty_out" || fail "a second remove" "$pty_out"
ptyrun full - auth acme --remove --expires 2027-01-01
[ "$pty_rc" = 2 ] || fail "--remove with --expires" "$pty_out"
two_owners
want 0 run
calls_use "acme=$(sha "$DEFAULT_TOKEN")" "beta=$(sha "$DEFAULT_TOKEN")" || fail "after a remove the owner is back on the default login"

# auth stores the lower-cased owner, whatever case was typed or configured.
newcase
printf '[[repo]]\nname = "Beta/live"\nmode = "live"\nmax_tier = "R2"\n' >>"$CFG"
ptyrun full "$TOK_BETA" auth BETA
[ "$pty_rc" = 0 ] && grep -q '^owner: beta$' <<<"$pty_out" || fail "auth with another case" "$pty_out"
[ "$(find "$TOKDIR" -mindepth 1 -printf '%f\n' | sort | tr '\n' ' ')" = "beta beta.meta " ] ||
    fail "auth did not store the lower-case name" "$(find "$TOKDIR" -mindepth 1)"
ptyrun full - auth Beta --remove
[ "$pty_rc" = 0 ] && grep -q '^removed: true$' <<<"$pty_out" || fail "remove with another case" "$pty_out"
[ ! -e "$TOKDIR/beta" ] || fail "remove with another case left the file"

# --remove never follows a link: not a symlinked directory, not a symlinked file.
newcase
rm -rf "$tmp/realtokens"
mkdir "$tmp/realtokens"
chmod 700 "$tmp/realtokens"
printf '%s\n' "$TOK_ACME" >"$tmp/realtokens/acme"
chmod 600 "$tmp/realtokens/acme"
ln -s "$tmp/realtokens" "$TOKDIR"
ptyrun full - auth acme --remove
[ "$pty_rc" = 1 ] && grep -q 'is a symlink' <<<"$pty_out" || fail "remove through a symlinked directory" "$pty_out"
[ "$(cat "$tmp/realtokens/acme")" = "$TOK_ACME" ] || fail "remove deleted a token through a symlinked directory"
rm -rf "$tmp/realtokens" "$TOKDIR"
newcase
mktok beta "$TOK_BETA"
printf '%s\n' "$TOK_ACME" >"$tmp/real-token"
ln -s "$tmp/real-token" "$TOKDIR/acme"
ptyrun full - auth acme --remove
[ "$pty_rc" = 1 ] && grep -q 'is a symlink' <<<"$pty_out" || fail "remove of a symlinked file" "$pty_out"
[ -L "$TOKDIR/acme" ] && [ "$(cat "$tmp/real-token")" = "$TOK_ACME" ] || fail "remove touched a symlinked token file"
rm -f "$tmp/real-token"

# ── Safety guards, at the source ──
python3 -I - "$tool" "$tmp" <<'PY' || fail "guard unit checks failed"
import importlib.machinery, importlib.util, os, sys
tool, tmp = sys.argv[1:3]
sys.dont_write_bytecode = True  # keep the source tree free of a pycache
os.environ.update(MERGE_CAPTAIN_STATE=tmp + "/guard-state", MERGE_CAPTAIN_CONFIG=tmp + "/none.toml")
spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
mc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mc)
cap = mc.Captain({"limits": mc.LIMIT_DEFAULTS, "allow": []})
cap.repo, cap.live = "a/b", True
sha = "a" * 40
good = ["pr", "merge", "5", "--repo", "a/b", "--rebase", "--match-head-commit", sha]
cap.guard_write(good)
for bad in (good + ["--admin"], [*good[:6], "--squash", *good[6:]], good[:6], [*good[:7], "x" * 40],
            [*good, "--delete-branch"], [*good, "--auto"], ["pr", "merge", "5", "--repo", "other/repo", "--rebase",
             "--match-head-commit", sha], ["pr", "close", "5", "--repo", "a/b"], ["issue", "create"],
            ["api", "-X", "POST", "repos/a/b/pulls"], ["pr", "edit", "5", "--repo", "a/b", "--title", "x"]):
    try:
        cap.guard_write(bad)
    except mc.Refused:
        continue
    raise SystemExit(f"write guard allowed {bad}")
cap.live = False
try:
    cap.guard_write(good)
except mc.Refused:
    pass
else:
    raise SystemExit("write guard allowed a write on a non-live repo")
cap.live = True
cap.explain = True
try:
    cap.guard_write(good)
except mc.Refused:
    pass
else:
    raise SystemExit("write guard allowed a write in explain")
for bad in (["pr", "merge", "5"], ["api", "-X", "DELETE", "x"], ["api", "x", "-f", "a=b"], ["api", "graphql", "-f", "query=mutation{x}"],
            ["api", "x", "--method", "POST"], ["pr", "comment", "5"], ["issue", "list"]):
    try:
        cap.guard_read(bad)
    except mc.Refused:
        continue
    raise SystemExit(f"read guard allowed {bad}")
for ok in (["pr", "view", "5"], ["api", "user"], ["api", "graphql", "-f", "query=query{x}"], ["pr", "diff", "5"]):
    cap.guard_read(ok)
pv = mc.parse_verdict
for bad in ('{"verdict":"approve"}', '{"verdict":"approve","issues":[{"severity":"high"}]}',
            '{"verdict":"approve","findings":[],"issues":[{"severity":"high"}]}',
            '{"verdict":"approve","Verdict":"changes","findings":[]}'):
    assert pv(bad) is None, bad
assert pv('{"verdict":"approve","findings":[]}') == ("approve", [])
assert pv("nothing") is None and pv('{"verdict":"nope"}') is None and pv('{"verdict":"approve","findings":3}') is None
assert pv('{"verdict":"approve","findings":[{"severity":"medium"}]}')[0] == "changes"
assert pv('{"verdict":"approve","findings":[{"severity":"???"}]}')[0] == "changes", "unknown severity is not low"
ok = '{"verdict":"approve","findings":[]}'
assert pv(f" \n{ok}\n ") == pv(f"```json\n{ok}\n```") == pv(f"```\n{ok}\n```") == ("approve", [])
for bad in (f"x {ok}", f"{ok} I request changes.", ok + ok, f"[{ok}]", f"```json\n{ok}\n```\nno",
            f"```json\n{ok}\n```\n```json\n{ok}\n```", '{"a": {"verdict": "approve"}}',
            '{"verdict":"approve","findings":[{"severity":"high","severity":"low"}]}', ok + " " * 1_000_001,
            "[" * 100_000):
    assert pv(bad) is None, bad[:80]
aa = mc.Captain.author_allowed
allow = ["jdwillmsen", "renovate[bot]"]
assert aa({"login": "JDWillmsen"}, allow) and aa({"login": "app/renovate", "is_bot": True}, allow)
assert aa({"login": "renovate[bot]"}, allow) and not aa({"login": "renovate", "is_bot": False}, allow)
assert not aa({"login": "app/jdwillmsen", "is_bot": True}, allow) and not aa(None, allow)
bots = ["jdwlabs-agent-bot[bot]"]
assert aa({"login": "app/jdwlabs-agent-bot", "is_bot": True}, bots) and aa({"login": "jdwlabs-agent-bot[bot]"}, bots)
assert not aa({"login": "jdwlabs-agent-bot", "is_bot": False}, bots), "a person must not match a bot entry"
assert not aa({"login": "app/jdwlabs-agent-bot", "is_bot": True}, ["jdwlabs-agent-bot"]), "a bare entry is for people"
assert not aa({"login": ""}, [""]) and mc.Captain.author_login({"login": "App/Renovate", "is_bot": True}) == "renovate[bot]"
import json
sha2 = "b" * 40
for state, want in (("MERGED", "merged"), ("OPEN", "blocked")):
    cap2 = mc.Captain({"limits": mc.LIMIT_DEFAULTS, "allow": [], "ignore": [], "providers": ["claudeAgent"]})
    cap2.repo, cap2.live = "a/b", True
    called = []
    def fake_gh(args, write=False, stdin=None, state=state, called=called):
        if args[:2] == ["pr", "merge"]:
            called.append(1)
            return mc.Result(124, "", "timed out", timed_out=True)
        return mc.Result(0, json.dumps({"headRefOid": sha2, "state": state if called else "OPEN", "isDraft": False,
                                        "labels": []}))
    cap2.gh = fake_gh
    try:
        cap2.merge("a/b", 5, sha2, {"tier": "R0"}, "why", None)
    except mc.Stop as stop:
        assert stop.action == want, (state, stop.action, stop.reason)
    else:
        raise SystemExit("merge did not stop")
    cap2.close()
assert "[redacted]" in mc.clean("token gh" + "p_" + "a" * 30) and mc.clean("a\nb\tc") == "a b c"
assert mc.clean("x" * 400).endswith("…") and len(mc.clean("x" * 400)) == 300
PY

# ── require_token: a repository that needs its owner's token waits until one exists ──
need_token() {  # repository name: mark it require_token = true in the case's config
    sed -i "s|^name = \"$1\"\$|&\nrequire_token = true|" "$CFG"
    grep -q '^require_token = true$' "$CFG" || fail "need_token did not edit the config for $1" "$(cat "$CFG")"
}
token_case() {  # a live R0 pull request and a dry-run one, both repositories needing a token
    newcase
    fx pr 1
    fx class 1 R0 tags=docs reasons=docs:R0:README.md
    fx pr 2 repo=acme/dry
    fx class 2 R0 tags=docs reasons=docs:R0:README.md
    need_token acme/live
    need_token acme/dry
}
token_case
want 0 run
grep -qE '^  acme/live,-,-,waiting,token-required$' "$out" || fail "live repo not waiting for a token" "$(cat "$out")"
grep -qE '^  acme/dry,-,-,waiting,token-required$' "$out" || fail "dry-run repo not waiting for a token" "$(cat "$out")"
[ "$(grep -c 'token-required' "$out")" = 2 ] || fail "want one row per waiting repository" "$(cat "$out")"
[ ! -s "$S/gh.log" ] || fail "a gh call was made for a repository that requires a token" "$(cat "$S/gh.log")"
grep -q '"reason": "token-required"' "$STATE/log.jsonl" || fail "token-required not logged" "$(cat "$STATE/log.jsonl")"
want 0 run --dry-run
[ "$(grep -c 'waiting,token-required' "$out")" = 2 ] || fail "dry-run: want both repositories waiting" "$(cat "$out")"
[ ! -s "$S/gh.log" ] || fail "dry-run made a gh call for a repository that requires a token" "$(cat "$S/gh.log")"
want 0 explain acme/live#1
grep -q 'would: waiting' "$out" && grep -q 'token-required' "$out" || fail "explain did not say it would wait" "$(cat "$out")"
[ ! -s "$S/gh.log" ] || fail "explain made a gh call for a repository that requires a token" "$(cat "$S/gh.log")"
want 0 status
grep -qE '^  acme/live,yes,default$' "$out" && grep -qE '^  acme/dry,yes,default$' "$out" || fail "status token_required" "$(cat "$out")"
grep -qE '^  acme,default,-,-,-$' "$out" || fail "status owner identity" "$(cat "$out")"
[ "$(grep -c 'acme: token required but missing' "$out")" = 1 ] || fail "want one warning for the owner" "$(cat "$out")"

# As soon as the owner has a valid token file the repository is processed, with no config edit.
mktok acme "$TOK_ACME"
want 0 run
expect 1 merged
! grep -q 'token-required' "$out" || fail "a token file did not release the repository" "$(cat "$out")"
calls_use "acme=$(sha "$TOK_ACME")" || fail "a released repository did not use the owner's token" "$(cat "$S/gh.calls")"
want 0 status
grep -qE '^  acme/live,yes,token$' "$out" || fail "status after the token appeared" "$(cat "$out")"
! grep -q 'token required but missing' "$out" || fail "warning stayed after the token appeared" "$(cat "$out")"

# A token that is present but unusable keeps its own reason; the option never turns it into something looser.
token_case
mktok acme "$TOK_ACME" 644
want 1 run
grep -qE '^  acme/live,-,-,skipped,insecure-token-file$' "$out" || fail "insecure token lost its reason" "$(cat "$out")"
! grep -q 'token-required' "$out" || fail "an insecure token reported token-required" "$(cat "$out")"
token_case
mktok acme "$TOK_ACME"
mkmeta acme someone 2026-10-01
want 1 run
grep -qE '^  acme/live,-,-,waiting,token-expired$' "$out" || fail "expired token lost its reason" "$(cat "$out")"

# A run that only has repositories waiting for a token is not a failed run.
newcase
printf '[authors]\nallow = ["jdwillmsen"]\n[[repo]]\nname = "acme/live"\nmode = "live"\nmax_tier = "R2"\nrequire_token = true\n' >"$CFG"
want 0 run

# Without the option nothing changes: the default login is used, and status lists nothing under token_required.
newcase
fx pr 1
fx class 1 R0 tags=docs reasons=docs:R0:README.md
want 0 run
expect 1 merged
calls_use "acme=$(sha "$DEFAULT_TOKEN")" || fail "default behaviour changed" "$(cat "$S/gh.calls")"
want 0 status
grep -q '^token_required\[0\]:$' "$out" || fail "status has no definitive empty token_required" "$(cat "$out")"
! grep -q 'token required but missing' "$out" || fail "warned without the option" "$(cat "$out")"

# require_token = false behaves as the default, and only a boolean is accepted.
newcase
sed -i 's|^name = "acme/live"$|&\nrequire_token = false|' "$CFG"
want 0 status
grep -q '^token_required\[0\]:$' "$out" || fail "require_token = false listed" "$(cat "$out")"
for bad in '"yes"' '1' '"true"' '[true]'; do
    newcase
    sed -i "s|^name = \"acme/live\"\$|&\nrequire_token = $bad|" "$CFG"
    want 1 status
    grep -q '^error:' "$out" && grep -q 'require_token must be true or false' "$out" ||
        fail "require_token = $bad was not rejected" "$(cat "$out")"
done

finish
