#!/usr/bin/env bash
# Covers executable_merge-captain and its shipped merge-captain.toml. Both are named here because agent-propose picks
# a changed file's tests by searching each test for the name, and does not follow the sourced harness.
# shellcheck disable=SC2015,SC2016  # `A && B || fail` exits; fixtures are deliberately unexpanded
# shellcheck disable=SC2034,SC2154  # variables cross the sourced harness, which lint does not follow
set -euo pipefail
# shellcheck disable=SC1091  # dynamic path resolved at runtime
. "$(cd "$(dirname "$0")/.." && pwd)/merge_captain_lib.sh"

# ── Rollout verification, stage 1: observe and alert, never revert ──
LANDED="$(printf '%040x' $((0xA001)))"
MID="$(printf '%040x' $((0xA100)))"
BASE="$(printf '%040x' $((0xB000)))"
OLDER="$(printf '%040x' $((0xB001)))"
at() { NOW="2026-10-23T$1:00Z"; }
roll_merge() {  # PR 1 (R0, two commits) merges at 20:00 and leaves the open list
    at 20:00
    fx pr 1 'commits=[{"oid":"c1"},{"oid":"c2"}]'
    fx class 1 R0 tags=docs reasons=docs:R0:README.md
    printf '["%s","%s","%s","%s"]' "$LANDED" "$MID" "$BASE" "$OLDER" >"$S/main.json"
    want 0 run
    expect 1 merged
    echo '[]' >"$S/list_acme_live.json"
}
roll_case() {  # kind [extra repo keys]: stage 1 with acme/live of that kind, PR 1 merged at 20:00
    ROLLOUT="$1" ROLLOUT_KEYS="${2:-}" STAGE=1 newcase
    roll_merge
}
rq() {  # field: the latest rollout row of PR 1, as JSON
    python3 -I -c 'import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
print(json.dumps([r for r in rows if r["pr"] == 1][-1][sys.argv[2]]))' "$STATE/rollouts.jsonl" "$1"
}
rstate() { rq state | tr -d '"'; }
verify() {  # HH:MM wanted-state: a run at that time leaves PR 1's row in that state
    at "$1"
    want 0 run
    [ "$(rstate)" = "$2" ] || fail "rollout at $1 should be $2, is $(rstate): $(rq reason)" "$(cat "$out" "$STATE/rollouts.jsonl")"
}
alerts() { count '^pr comment 1 ' "$S/gh.log"; }
labelled() { grep -q '^pr edit 1 --repo acme/live --add-label needs-human$' "$S/gh.log"; }
quiet_rollout() {  # description: no label, no comment for PR 1 after its merge
    [ "$(alerts)" = 0 ] || fail "$1 commented" "$(cat "$S/gh.log")"
    if labelled; then fail "$1 labelled needs-human"; fi
}
no_revert() {  # description: stage 1 only ever labels and comments, and keeps no freeze or revert ledger
    if writes | grep -vqE '^(pr edit [0-9]+ --repo acme/live --add-label [^ ]+( --add-label [^ ]+)*|pr comment 1 --repo acme/live --body-file -|label create [^ ]+ --repo acme/live .*|pr merge 1 --repo acme/live --rebase --match-head-commit [0-9a-f]{40})$'; then
        fail "$1 made a write stage 1 does not make" "$(writes)"
    fi
    if grep -qE 'rerun|dispatches|pr create|pr close|^api -X' "$S/gh.log"; then fail "$1 re-ran, dispatched or opened something" "$(cat "$S/gh.log")"; fi
    [ ! -e "$STATE/frozen.json" ] && [ ! -e "$STATE/reverts.jsonl" ] || fail "$1 wrote a freeze or revert ledger"
}
green_base() {  # workflow id: it passed on the base commit
    fx run id=$((900 + $1)) sha="$BASE" wid="$1" name="w$1" created=2026-10-23T19:30:00Z
}

# Stage 0 (the default) records nothing, checks nothing and merges exactly as before.
ROLLOUT=ci-only newcase
roll_merge
stage0_writes="$(writes)"
[ ! -e "$STATE/rollouts.jsonl" ] || fail "stage 0 wrote a rollout row" "$(cat "$STATE/rollouts.jsonl")"
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
at 20:20
want 0 run
[ ! -e "$STATE/rollouts.jsonl" ] || fail "stage 0 wrote a rollout row on a later run"
if grep -qE 'actions/|compare/|commits\?' "$S/gh.log"; then fail "stage 0 read rollout signals" "$(cat "$S/gh.log")"; fi
grep -q '^rollouts' "$out" && fail "stage 0 reported rollouts" "$(cat "$out")"
quiet_rollout "stage 0"
want 0 status
grep -qx '  stage: 0' "$out" && grep -qx '  stage_running: 0' "$out" || fail "status must show stage 0" "$(cat "$out")"

# A row left from stage 1 is not checked once the stage is back to 0.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
ROLLOUT=ci-only STAGE=0 cfg
at 20:20
want 0 run
[ "$(rstate)" = pending ] && [ "$(wc -l <"$STATE/rollouts.jsonl")" = 2 ] || fail "stage 0 touched a stage-1 row" "$(cat "$STATE/rollouts.jsonl")"
grep -q 'actions/' "$S/gh.log" && fail "stage 0 read rollout signals for an old row" "$(cat "$S/gh.log")"
quiet_rollout "stage 0 with an old row"

# Stage 1 merges exactly as stage 0 does; the row is written after the merge, never instead of it.
roll_case ci-only
[ "$(writes)" = "$stage0_writes" ] || fail "stage 1 changed the merge's writes" "$(writes)"
[ "$(rq state)" = '"pending"' ] && [ "$(rq kind)" = '"ci-only"' ] && [ "$(rq tier)" = '"R0"' ] || fail "pending row" "$(cat "$STATE/rollouts.jsonl")"
[ "$(rq deadline)" = '"2026-10-23T20:30:00Z"' ] || fail "ci-only window is 30 minutes" "$(rq deadline)"
grep -q '"action": "merged"' "$STATE/log.jsonl" || fail "the merge was not logged"
no_revert "a stage-1 merge"

# Dry-run records nothing, at stage 1 too, and neither does a dry-run repository.
ROLLOUT=ci-only STAGE=1 newcase
fx pr 1
fx class 1 R0
fx pr 2 repo=acme/dry
fx class 2 R0
want 0 run --dry-run
expect 1 would-merge
expect 2 would-merge
echo '[]' >"$S/list_acme_live.json"
want 0 run
expect 2 would-merge
[ ! -e "$STATE/rollouts.jsonl" ] || fail "a dry run wrote a rollout row" "$(cat "$STATE/rollouts.jsonl")"

# The landed range is read from main after the rebase merge, and hunk positions do not change its fingerprint.
ROLLOUT=ci-only STAGE=1 newcase
printf 'diff --git a/x b/x\nindex 1..2 100644\n--- a/x\n+++ b/x\n@@ -1,2 +1,3 @@\n ctx\n+x\n' >"$S/diff_1.txt"
printf 'diff --git a/x b/x\nindex 7..8 100644\n--- a/x\n+++ b/x\n@@ -40,2 +41,3 @@\n ctx\n+x\n' >"$S/compare.txt"
roll_merge
[ "$(rq head)" = "\"$LANDED\"" ] && [ "$(rq base)" = "\"$BASE\"" ] && [ "$(rq commits)" = 2 ] ||
    fail "landed range" "$(cat "$STATE/rollouts.jsonl")"
[ "$(rq fingerprint)" = '"match"' ] || fail "a rebased range with moved hunks must match" "$(rq fingerprint)"
grep -qF "compare/$BASE...$LANDED" "$S/gh.log" || fail "the range diff was not read from main" "$(cat "$S/gh.log")"
grep -qE 'testsecretvalue|diff --git|ctx|\+x' "$STATE/rollouts.jsonl" && fail "a rollout row holds a token or diff text" "$(cat "$STATE/rollouts.jsonl")"
# A range whose diff differs is recorded as a mismatch, and a failure on it still only alerts.
ROLLOUT=ci-only STAGE=1 newcase
printf 'diff --git a/x b/x\n+y\n' >"$S/compare.txt"
roll_merge
[ "$(rq fingerprint)" = '"mismatch"' ] || fail "a different range must be a mismatch" "$(rq fingerprint)"
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
verify 20:10 suspect
no_revert "a fingerprint mismatch"
# A chain that is not first-parent linked gives no base and no fingerprint, never a guess.
ROLLOUT=ci-only STAGE=1 newcase
at 20:00
fx pr 1 'commits=[{"oid":"c1"},{"oid":"c2"}]'
fx class 1 R0
printf '["%s","%s"]' "$LANDED" "$BASE" >"$S/main.json"
want 0 run
expect 1 merged
[ "$(rq base)" = null ] && [ "$(rq fingerprint)" = '"unknown"' ] || fail "a short chain must leave the range unknown" "$(cat "$STATE/rollouts.jsonl")"

# ci-only: live on its push checks; logged, no label, no comment.
roll_case ci-only
fx run id=11 sha="$LANDED"
verify 20:20 live
[ "$(grep -c '"pr": 1,' "$STATE/rollouts.jsonl")" -ge 3 ] && [ "$(head -1 "$STATE/rollouts.jsonl" | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["head"])')" = None ] ||
    fail "the pending row must be written before the landed range is read" "$(cat "$STATE/rollouts.jsonl")"
grep -q '"action": "live"' "$STATE/log.jsonl" || fail "live not logged"
grep -qE '^rollouts\[1\]\{repo,pr,state,reason\}:$' "$out" && grep -qE '^  acme/live,1,live,' "$out" || fail "run output lacks the rollout" "$(cat "$out")"
quiet_rollout "a live rollout"
at 20:40
want 0 run
[ "$(grep -c '"action": "live"' "$STATE/log.jsonl")" = 1 ] || fail "a closed row was checked again"
# A green check is not live until things have been quiet for ten minutes: a late check can still fail the row.
roll_case ci-only
fx run id=11 sha="$LANDED"
verify 20:10 pending
fx run id=12 sha="$LANDED" wid=2 name=late conclusion=failure created=2026-10-23T20:11:00Z updated=2026-10-23T20:12:00Z
green_base 2
verify 20:20 suspect
# A row merged in the last two minutes is left for the next run.
roll_case ci-only
fx run id=11 sha="$LANDED"
verify 20:01 pending
grep -q 'actions/' "$S/gh.log" && fail "a row merged a minute ago was checked" "$(cat "$S/gh.log")"
# Still running at the deadline: unknown, logged only.
roll_case ci-only
fx run id=11 sha="$LANDED" status=in_progress
verify 20:20 pending
verify 20:31 unknown
grep -q '"action": "rollout-unknown"' "$STATE/log.jsonl" || fail "unknown not logged"
quiet_rollout "an unknown rollout"
want 0 status
grep -qE '^    unknown: 1$' "$out" || fail "status should count the unknown row" "$(cat "$out")"
# Runs that cannot be read leave the row pending, and unknown once its window has passed.
roll_case ci-only
echo x >"$S/runs_fail"
verify 20:20 pending
rq reason | grep -q 'workflow runs unavailable' || fail "unreadable runs not noted" "$(rq reason)"
verify 20:31 unknown
quiet_rollout "unreadable runs"
# No run at all (a path-filtered workflow the range did not trigger): no-signal once things are quiet.
roll_case ci-only
verify 20:05 pending
verify 20:11 no-signal
grep -q '"action": "no-signal"' "$STATE/log.jsonl" || fail "no-signal not logged"
quiet_rollout "a no-signal rollout"
# rollout = none closes as no-signal without a single signal read.
roll_case none
verify 20:10 no-signal
grep -q 'actions/' "$S/gh.log" && fail "rollout none read workflow runs" "$(cat "$S/gh.log")"

# Never blame: schedule, dispatch, the named workflows and runner trouble, each with a green baseline.
roll_case ci-only
fx run id=11 sha="$LANDED" wid=1 name=ci
k=2
for spec in "event=schedule" "event=workflow_dispatch" "name=CodeQL" "name=prd-drift" "name=x file=promote-prd.yml" \
    "name=update-pages" "name=model-audit" "name=audit-admin-bypass" "conclusion=cancelled" "conclusion=timed_out" \
    "conclusion=startup_failure" "conclusion=stale" "event=pull_request" "event=workflow_run" "event=repository_dispatch"; do
    # shellcheck disable=SC2086  # each spec is several fixture words
    fx run id=$((20 + k)) sha="$LANDED" wid="$k" conclusion=failure $spec
    green_base "$k"
    k=$((k + 1))
done
verify 20:20 live
quiet_rollout "never-blame runs"

# The baseline decides whether a failure is blame.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure name=ci
green_base 1
verify 20:10 suspect
labelled || fail "a suspect rollout must label needs-human" "$(cat "$S/gh.log")"
[ "$(alerts)" = 1 ] || fail "a suspect rollout must comment once" "$(cat "$S/gh.log")"
grep -q 'merge-captain:rollout sha='"$LANDED"' state=suspect' "$S/posted_1.txt" && grep -q 'actions/runs/11' "$S/posted_1.txt" ||
    fail "suspect comment" "$(cat "$S/posted_1.txt")"
grep -q 'rollout signal for the landed commit failed once' "$S/posted_1.txt" || fail "suspect wording" "$(cat "$S/posted_1.txt")"
! grep -q 'had passed' "$S/posted_1.txt" || fail "suspect must not claim a prior pass" "$(cat "$S/posted_1.txt")"
grep -q '"action": "rollout-suspect"' "$STATE/log.jsonl" || fail "suspect not logged"
verify 20:20 suspect
[ "$(alerts)" = 1 ] || fail "a suspect rollout was commented on twice"
verify 20:31 suspect
[ "$(rq closed)" = true ] || fail "a suspect row closes at its deadline"
want 0 status
grep -qE '^    acme/live,1,suspect,' "$out" || fail "status must list the suspect rollout" "$(cat "$out")"
no_revert "a suspect rollout"
# Red on the base too: preexisting-red, never blamed.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
fx run id=901 sha="$BASE" wid=1 conclusion=failure created=2026-10-23T19:30:00Z
verify 20:20 pending
rq reason | grep -q 'preexisting-red' || fail "preexisting red not noted" "$(rq reason)"
verify 20:31 unknown
quiet_rollout "a preexisting red"
# The base never ran it: the latest earlier run on main is the baseline.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
fx run id=901 sha="$OLDER" wid=1 created=2026-10-23T19:00:00Z
fx run id=902 sha="$OLDER" wid=1 conclusion=failure created=2026-10-23T18:00:00Z
verify 20:10 suspect
grep -q 'workflows/1/runs?branch=main&event=push' "$S/gh.log" || fail "the earlier run was not looked up" "$(cat "$S/gh.log")"
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
fx run id=901 sha="$OLDER" wid=1 conclusion=failure created=2026-10-23T19:00:00Z
fx run id=902 sha="$OLDER" wid=1 created=2026-10-23T18:00:00Z
verify 20:10 pending
# Older than seven days is no baseline.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
fx run id=901 sha="$OLDER" wid=1 created=2026-10-15T19:00:00Z
verify 20:10 pending
rq reason | grep -q 'no-baseline' || fail "no baseline not noted" "$(rq reason)"
quiet_rollout "a failure with no baseline"

# failed takes two failures from different runs: a later attempt of the suspect check, seen as it happens ...
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
verify 20:10 suspect
fx run id=11 sha="$LANDED" conclusion=failure attempt=2 updated=2026-10-23T20:12:00Z
verify 20:15 failed
[ "$(alerts)" = 2 ] || fail "failed must add one comment of its own" "$(cat "$S/gh.log")"
grep -q 'state=failed' "$S/posted_1.txt" || fail "failed comment" "$(cat "$S/posted_1.txt")"
grep -q 'rollout signal for the landed commit failed twice' "$S/posted_1.txt" || fail "failed wording" "$(cat "$S/posted_1.txt")"
! grep -q 'different runs' "$S/posted_1.txt" || fail "a same-run retry is not a different run" "$(cat "$S/posted_1.txt")"
grep -q '"action": "rollout-failed"' "$STATE/log.jsonl" || fail "failed not logged"
no_revert "a failed rollout"
# ... or both attempts already over when first looked at.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure attempt=2
echo '{"id": 11, "status": "completed", "conclusion": "failure", "run_attempt": 1}' >"$S/attempt_11_1.json"
green_base 1
verify 20:10 failed
# A re-run that passed is one failure.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure attempt=2
echo '{"id": 11, "status": "completed", "conclusion": "success", "run_attempt": 1}' >"$S/attempt_11_1.json"
green_base 1
verify 20:10 suspect
# Two different checks failing on one push are one failure of one change: suspect, never failed.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure wid=1 name=lint
fx run id=12 sha="$LANDED" conclusion=failure wid=2 name=test
green_base 1
green_base 2
verify 20:10 suspect
verify 20:31 suspect
[ "$(alerts)" = 1 ] || fail "two checks of one push alerted twice"

# release-workflow: the release run for the landed head is the signal; a 60-minute window.
REL='rollout_workflow = "semantic-release.yml"'
roll_case release-workflow "$REL"
[ "$(rq deadline)" = '"2026-10-23T21:00:00Z"' ] || fail "release window is 60 minutes" "$(rq deadline)"
fx run id=11 sha="$LANDED"
fx run id=12 sha="$LANDED" event=workflow_run name=release file=semantic-release.yml wid=2
verify 20:10 live
roll_case release-workflow "$REL"
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
fx run id=12 sha="$LANDED" event=workflow_run name=release file=semantic-release.yml wid=2 conclusion=failure
verify 20:10 failed
no_revert "a failed release"
# The release still running at the deadline: unknown.
roll_case release-workflow "$REL"
fx run id=11 sha="$LANDED"
fx run id=12 sha="$LANDED" event=workflow_run name=release file=semantic-release.yml wid=2 status=in_progress
verify 20:30 pending
verify 21:00 unknown
quiet_rollout "an unfinished release"
# A release started by hand is never the signal; with the release absent, the push checks speak once things are quiet.
roll_case release-workflow "$REL"
fx run id=11 sha="$LANDED"
fx run id=12 sha="$LANDED" event=workflow_dispatch name=release file=semantic-release.yml wid=2 conclusion=failure
verify 20:10 pending
verify 20:20 live
quiet_rollout "a hand-started release"
# A push-triggered release that fails is the suspect check and the rollout signal at once: one signal, suspect.
roll_case release-workflow 'rollout_workflow = "release.yaml"'
fx run id=12 sha="$LANDED" name=release file=release.yaml wid=2 conclusion=failure
green_base 2
verify 20:10 suspect
verify 21:00 suspect
[ "$(alerts)" = 1 ] || fail "one release run counted twice"
# A failing rollout signal needs no baseline: the release never ran on the base.
roll_case release-workflow 'rollout_workflow = "release.yaml"'
fx run id=12 sha="$LANDED" name=release file=release.yaml wid=2 conclusion=failure
verify 20:10 suspect
roll_case release-workflow "$REL"
fx run id=11 sha="$LANDED"
fx run id=12 sha="$LANDED" event=workflow_run name=release file=semantic-release.yml wid=2 conclusion=failure
verify 20:10 suspect

# gitops: the landed head's CI run, then the E2E run its dispatch started in the target.
GIT=$'rollout_target = "acme/deploy"\nhealth_check = "E2E"'
dispatch() {  # run id, conclusion, completed (HH:MM:SS)
    printf '[{"name":"build","conclusion":"success","completed_at":"2026-10-23T20:03:00Z"},{"name":"dispatch-e2e","conclusion":"%s","completed_at":"2026-10-23T%sZ"}]' "$2" "$3" >"$S/jobs_$1.json"
}
roll_case gitops "$GIT"
[ "$(rq deadline)" = '"2026-10-23T21:30:00Z"' ] || fail "gitops window is 90 minutes" "$(rq deadline)"
fx run id=11 sha="$LANDED" name=CI
dispatch 11 skipped 20:05:00
verify 20:10 live
rq reason | grep -q 'released nothing' || fail "live on CI alone should say so" "$(rq reason)"
grep -q 'acme/deploy' "$S/gh.log" && fail "a release that dispatched nothing looked at the target" "$(cat "$S/gh.log")"
# The repository_dispatch E2E run counts; a workflow_dispatch canary never does.
roll_case gitops "$GIT"
fx run id=11 sha="$LANDED" name=CI
dispatch 11 success 20:05:00
verify 20:10 pending
echo x >"$S/loose_filters"
fx run id=50 repo=acme/deploy sha="$OLDER" event=workflow_dispatch name=E2E conclusion=failure created=2026-10-23T20:05:30Z
fx run id=51 repo=acme/deploy sha="$OLDER" event=repository_dispatch name=E2E created=2026-10-23T20:06:00Z
verify 20:20 live
quiet_rollout "a canary failure"
# The E2E run failing is the rollout signal failing: suspect.
roll_case gitops "$GIT"
fx run id=11 sha="$LANDED" name=CI
dispatch 11 success 20:05:00
fx run id=49 repo=acme/deploy sha="$OLDER" event=repository_dispatch name=E2E created=2026-10-23T19:00:00Z
fx run id=51 repo=acme/deploy sha="$OLDER" event=repository_dispatch name=E2E conclusion=failure created=2026-10-23T20:06:00Z
verify 20:20 suspect
grep -q 'acme/deploy/actions/runs/51' "$S/posted_1.txt" || fail "the E2E run is not linked" "$(cat "$S/posted_1.txt")"
# ... and with another push check failing in its own run, failed.
roll_case gitops "$GIT"
fx run id=11 sha="$LANDED" name=CI
fx run id=12 sha="$LANDED" name=lint wid=2 conclusion=failure
green_base 2
dispatch 11 success 20:05:00
fx run id=51 repo=acme/deploy sha="$OLDER" event=repository_dispatch name=E2E conclusion=failure created=2026-10-23T20:06:00Z
verify 20:20 failed
no_revert "a failed gitops rollout"
# Another release's dispatch finished before the E2E run was created: no E2E signal rather than another merge's.
roll_case gitops "$GIT"
fx run id=11 sha="$LANDED" name=CI
dispatch 11 success 20:05:00
fx run id=13 sha="$MID" name=CI created=2026-10-23T20:02:00Z updated=2026-10-23T20:05:40Z
dispatch 13 success 20:05:30
fx run id=51 repo=acme/deploy sha="$OLDER" event=repository_dispatch name=E2E conclusion=failure created=2026-10-23T20:06:00Z
verify 20:20 pending
rq reason | grep -q 'overlapping release' || fail "the overlap was not noted" "$(rq reason)"
verify 21:30 unknown
quiet_rollout "an overlapping release"
# The CI run failing is the suspect check and the rollout signal at once: suspect, not failed.
roll_case gitops "$GIT"
fx run id=11 sha="$LANDED" name=CI conclusion=failure
dispatch 11 skipped 20:05:00
green_base 1
verify 20:10 suspect
verify 21:30 suspect
roll_case gitops "$GIT"
fx run id=11 sha="$LANDED" name=CI conclusion=failure
dispatch 11 skipped 20:05:00
verify 20:10 suspect

# An alert GitHub keeps refusing is tried three times, then given up and logged; the row stops asking.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
echo x >"$S/comment_fail"
for t in 20:10 20:12 20:14 20:16 20:18; do verify "$t" suspect; done
[ "$(alerts)" = 3 ] || fail "a refused alert must be tried three times, no more" "$(cat "$S/gh.log")"
grep -q 'alert not delivered after 3 tries' "$STATE/log.jsonl" || fail "the given-up alert was not logged" "$(cat "$STATE/log.jsonl")"
rq alerted | grep -q suspect || fail "a given-up alert must stop being owed" "$(rq alerted)"
# A refusal followed by a delivered alert starts the count again.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
echo x >"$S/comment_fail"
verify 20:10 suspect
rm "$S/comment_fail"
verify 20:12 suspect
[ "$(rq alert_errors)" = 0 ] && [ "$(alerts)" = 2 ] || fail "a delivered alert resets the tries" "$(rq alert_errors)"

# Pause stops verification; a window that passes during a pause closes unknown.
roll_case ci-only
fx run id=11 sha="$LANDED" conclusion=failure
green_base 1
want 0 pause --reason test
at 20:20
want 0 run
at 20:35
want 0 run
grep -q 'actions/' "$S/gh.log" && fail "a paused run read rollout signals" "$(cat "$S/gh.log")"
want 0 resume
verify 20:45 unknown
rq reason | grep -q 'during a pause' || fail "pause reason" "$(rq reason)"
quiet_rollout "a window that passed during a pause"

# max_verifies_per_run: least recently checked first, the rest wait.
ROLLOUT=ci-only STAGE=1 newcase max_verifies_per_run=1
at 20:00
for n in 1 2; do
    fx pr "$n"
    fx class "$n" R0
    fx run id=$((10 + n)) sha="$(printf '%040x' $((0xA000 + n)))"
done
want 0 run
echo '[]' >"$S/list_acme_live.json"
at 20:10
want 0 run
grep -qE '^rollouts\[1\]' "$out" || fail "max_verifies_per_run=1 checked more than one row" "$(cat "$out")"
at 20:20
want 0 run
grep -qE '^rollouts\[1\]' "$out" && grep -qE '^  acme/live,2,live,' "$out" || fail "the second row did not get its turn" "$(cat "$out")"

# Config: a kind's required keys, and keys that do not belong to it.
for bad in 'rollout = "canary"' 'rollout = "release-workflow"' 'rollout = "gitops"' \
    $'rollout = "gitops"\nrollout_target = "other/deploy"\nhealth_check = "E2E"' \
    $'rollout = "gitops"\nrollout_target = "acme/deploy"' 'rollout_workflow = "x.yml"' \
    $'rollout = "ci-only"\nhealth_check = "E2E"' 'rollout_window_m = 0'; do
    ROLLOUT_KEYS="$bad" newcase
    want 1 status
    grep -q '^error:' "$out" || fail "bad rollout config ($bad) is not an error" "$(cat "$out")"
done
for bad in 4 true '"1"'; do
    STAGE="$bad" newcase
    want 1 status
    grep -q 'stage must be one of' "$out" || fail "bad stage ($bad) is not an error" "$(cat "$out")"
done
STAGE=3 newcase
want 0 status
grep -qx '  stage: 3' "$out" && grep -qx '  stage_running: 1' "$out" && grep -q 'stage 3 is not built yet' "$out" ||
    fail "an unbuilt stage must run as stage 1 and say so" "$(cat "$out")"
NOW="2026-10-23T20:00:00Z"

# ── Fleet: two hosts, their own state, one fake GitHub; only the lease holder writes ──
NOW="2026-10-23T20:00:00Z"
ONE_STATE="$STATE"
on() {  # which host the next calls run on
    MCHOST="$1"
    STATE="$tmp/fleet-$1"
}
fleet_table() { printf '[fleet]\nlease_repo = "acme/lease"\nprimary = "devbox"\n' >>"$CFG"; }
fleetcase() {
    rm -rf "$tmp"/fleet-*
    on devbox
    newcase
    fleet_table
}
cat >"$tmp/lease.py" <<'PY'
import json, os, sys
S = os.environ["STUB_DIR"]
cmd = sys.argv[1]


def load():
    p = f"{S}/lease_commits.json"
    return json.load(open(p)) if os.path.exists(p) else {}


if cmd in ("set", "raw"):
    commits = load()
    sha = f"{0xbeef000 + len(commits):040x}"
    parent = [open(f"{S}/lease_ref").read()] if os.path.exists(f"{S}/lease_ref") else []
    message = sys.argv[2] if cmd == "raw" else json.dumps(
        {"holder": sys.argv[2], "expires": sys.argv[3], "pinned": sys.argv[4] == "pinned"})
    commits[sha] = {"message": message, "tree": "7" * 40, "parents": parent}
    json.dump(commits, open(f"{S}/lease_commits.json", "w"))
    open(f"{S}/lease_ref", "w").write(sha)
elif cmd == "show":
    if not os.path.exists(f"{S}/lease_ref"):
        print("none")
    else:
        j = json.loads(load()[open(f"{S}/lease_ref").read()]["message"].split("\n")[0])
        print(j["holder"], j["expires"], "pinned" if j["pinned"] else "unpinned")
PY
lease() { python3 -I "$tmp/lease.py" "$@"; }
is_lease() { [ "$(lease show)" = "$1" ] || fail "lease should be '$1'" "$(lease show)"$'\n'"$(cat "$out" "$err")"; }
lease_writes() { grep -E '^api -X (POST|PATCH) repos/acme/lease/' "$S/gh.log" || true; }
standby_rows() { count '"action": ?"standby"' "$STATE/log.jsonl"; }
silent() {  # why: nothing was written to any pull request and no reviewer or lane was spent
    [ -z "$(writes)" ] || fail "$1 wrote to a pull request" "$(writes)"
    [ ! -e "$S/claude.calls" ] && [ ! -e "$S/pace.log" ] || fail "$1 ran a reviewer"
}

# Absent lease: the primary takes it; its next run renews it.
fleetcase
approve_setup 1 R1
want 0 run
expect 1 merged
grep -qx 'fleet_role: leader' "$out" || fail "the leader's run header" "$(cat "$out")"
is_lease "devbox 2026-10-23T20:45:00Z unpinned"
grep -qF '\n\n[skip ci]"' "$S/lease_commits.json" || fail "a lease commit must skip CI" "$(cat "$S/lease_commits.json")"
NOW="2026-10-23T20:15:00Z"
want 0 run
is_lease "devbox 2026-10-23T21:00:00Z unpinned"
NOW="2026-10-23T20:00:00Z"

# A standby writes nothing and logs one line naming the holder, whatever is open.
fleetcase
approve_setup 2 R1
fx pr 3
fx class 3 R0
lease set devbox 2026-10-23T20:30:00Z unpinned
on devbox2
want 0 run
silent "a standby"
[ -z "$(lease_writes)" ] || fail "a standby wrote the lease" "$(lease_writes)"
grep -qx 'fleet_role: standby' "$out" && grep -qE 'standby,"?devbox holds the lease until 2026-10-23T20:30:00Z' "$out" ||
    fail "the standby row must name the holder" "$(cat "$out")"
[ "$(standby_rows)" = 1 ] || fail "exactly one standby line" "$(cat "$STATE/log.jsonl")"
[ ! -e "$STATE/rotation.json" ] || fail "a standby moved the rotation"

# Takeover after expiry, and the standby then keeps renewing what it holds; the primary takes an unpinned one back.
fleetcase
fx pr 4
fx class 4 R0
lease set devbox 2026-10-23T19:59:59Z unpinned
on devbox2
want 0 run
expect 4 merged
is_lease "devbox2 2026-10-23T20:45:00Z unpinned"
NOW="2026-10-23T20:15:00Z"
want 0 run
is_lease "devbox2 2026-10-23T21:00:00Z unpinned"
on devbox
want 0 run
grep -qx 'fleet_role: leader' "$out" || fail "the primary must reclaim an unpinned lease" "$(cat "$out")"
is_lease "devbox 2026-10-23T21:00:00Z unpinned"
on devbox2
fx pr 5
fx class 5 R0
: >"$S/gh.log"
want 0 run
silent "the former leader"
NOW="2026-10-23T20:00:00Z"

# A pinned takeover holds against the primary, until it expires or is released.
fleetcase
fx pr 6
fx class 6 R0
lease set devbox 2026-10-23T20:30:00Z unpinned
on devbox2
want 0 fleet takeover
is_lease "devbox2 2026-10-23T20:45:00Z pinned"
grep -qx 'role: leader' "$out" && grep -qx 'changed: true' "$out" || fail "takeover output" "$(cat "$out")"
[ -z "$(writes)" ] || fail "takeover wrote to a pull request"
on devbox
want 0 run
silent "the primary under a pin"
grep -q '(pinned)' "$out" || fail "the standby line should say the lease is pinned" "$(cat "$out")"
is_lease "devbox2 2026-10-23T20:45:00Z pinned"
want 0 fleet
for line in 'holder: devbox2' 'expires: 2026-10-23T20:45:00Z' 'pinned: true' 'host: devbox' 'primary: devbox' 'role: standby'; do
    grep -qF "$line" "$out" || fail "fleet lacks $line" "$(cat "$out")"
done
want 0 status
grep -qx 'fleet:' "$out" && grep -qx '  role: standby' "$out" || fail "status must show the fleet role" "$(cat "$out")"
on devbox2
want 0 run
expect 6 merged
is_lease "devbox2 2026-10-23T20:45:00Z pinned"
NOW="2026-10-23T20:46:00Z"
on devbox
want 0 run
is_lease "devbox 2026-10-23T21:31:00Z unpinned"
NOW="2026-10-23T20:00:00Z"

# release: a standby gives its lease up; the primary only unpins; another host's lease is only unpinned.
fleetcase
on devbox2
want 0 fleet takeover
want 0 fleet release
is_lease "devbox2 2026-10-23T20:00:00Z unpinned"
on devbox
want 0 run
is_lease "devbox 2026-10-23T20:45:00Z unpinned"
want 0 fleet takeover
want 0 fleet release
is_lease "devbox 2026-10-23T20:45:00Z unpinned"
want 0 fleet release
grep -qx 'changed: false' "$out" || fail "a second release changes nothing" "$(cat "$out")"
lease set devbox2 2026-10-23T20:30:00Z pinned
want 0 fleet release
is_lease "devbox2 2026-10-23T20:30:00Z unpinned"

# A lost race is standby, whether the ref was being moved or created.
for how in move create; do
    fleetcase
    fx pr 7
    fx class 7 R0
    if [ "$how" = move ]; then lease set devbox 2026-10-23T19:00:00Z unpinned; fi
    : >"$S/lease_steal"
    want 0 run
    grep -qE 'standby,"?lost the lease race' "$out" || fail "$how race" "$(cat "$out" "$err")"
    silent "the loser of the $how race"
    is_lease "devbox2 2026-10-23T20:45:00Z unpinned"
done

# An unreadable or malformed lease means nothing is done, and takeover can replace a malformed one.
for bad in down garbage '{"holder":"devbox","expires":"soon","pinned":false}' '{"holder":"devbox","expires":"1e300","pinned":false}' '{"holder":"devbox","expires":"2026-10-23T21:00:00Z","pinned":"no"}'; do
    fleetcase
    fx pr 8
    fx class 8 R0
    if [ "$bad" = down ]; then : >"$S/lease_down"; else lease raw "$bad"; fi
    want 1 run
    grep -qE 'standby,"?lease (unreadable|malformed)' "$out" || fail "bad lease ($bad)" "$(cat "$out" "$err")"
    silent "a bad lease ($bad)"
    [ -z "$(lease_writes)" ] || fail "a bad lease ($bad) was overwritten by a run" "$(lease_writes)"
done
want 0 fleet takeover
is_lease "devbox 2026-10-23T20:45:00Z pinned"
: >"$S/lease_down"
want 1 fleet takeover
grep -q 'lease not changed' "$out" || fail "takeover of an unreadable lease" "$(cat "$out")"
want 1 fleet
grep -qx 'role: unknown' "$out" || fail "fleet on an unreadable lease" "$(cat "$out")"

# An expiry past now + ttl + skew is malformed: no run acts on it or replaces it, and takeover recovers.
fleetcase
fx pr 12
fx class 12 R0
lease set devbox2 2099-01-01T00:00:00Z pinned
want 1 run
grep -q 'lease malformed: commit .* expires too far ahead' "$out" || fail "a far-future lease" "$(cat "$out" "$err")"
silent "a far-future lease"
[ -z "$(lease_writes)" ] || fail "a run replaced a far-future lease" "$(lease_writes)"
want 0 fleet takeover
is_lease "devbox 2026-10-23T20:45:00Z pinned"
lease set devbox2 2026-10-23T20:50:00Z unpinned
want 0 fleet
grep -qx 'role: standby' "$out" && grep -qx 'holder: devbox2' "$out" ||
    fail "an expiry within the skew allowance is a lease" "$(cat "$out")"
lease set devbox2 2026-10-23T20:50:01Z unpinned
want 1 fleet
grep -q 'expires too far ahead' "$out" || fail "just past the skew allowance" "$(cat "$out")"

# The clock override counts only in a test run, one whose tokens and state are under a temp directory.
python3 -I - "$tool" "$tmp" <<'PY' || fail "MERGE_CAPTAIN_NOW must be ignored outside test mode"
import importlib.machinery, importlib.util, os, sys, time
tool, tmp = sys.argv[1:3]
sys.dont_write_bytecode = True
os.environ["MERGE_CAPTAIN_NOW"] = "2099-01-01T00:00:00Z"
for where, faked in ((tmp, True), ("/nonexistent", False)):
    os.environ.update(MERGE_CAPTAIN_STATE=where + "/clock-state", MERGE_CAPTAIN_TOKENS=where + "/clock-tokens")
    spec = importlib.util.spec_from_loader("mc", importlib.machinery.SourceFileLoader("mc", tool))
    mc = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mc)
    now = mc.now_epoch()
    assert (now == mc.parse_time("2099-01-01T00:00:00Z")) is faked, (where, now)
    assert faked or abs(now - time.time()) < 60, now
PY

# Leadership lost while the reviewer runs: no comment, no record, no merge, and nothing further is started.
fleetcase
approve_setup 9 R1
fx pr 10
fx class 10 R0
sed -i 's/.*/[10, 9]/' "$S/list_acme_live.json"
fx pr 9 updatedAt=2026-10-23T17:00:00Z
printf 'python3 -I %q set devbox2 2026-10-23T20:45:00Z pinned\n' "$tmp/lease.py" >"$S/rev_hook"
want 0 run
expect 9 standby "devbox2 holds the lease"
expect 10 skipped standby
! grep -qE '^pr (merge|comment) ' "$S/gh.log" || fail "wrote after losing the lease" "$(writes)"
[ ! -e "$STATE/reviews.jsonl" ] || fail "an unposted review was recorded"
grep -q 'record --id a-1 --status interrupted' "$S/eval.log" || fail "the lane slot was not released" "$(cat "$S/eval.log")"

# --dry-run and explain never write the lease.
fleetcase
fx pr 11
fx class 11 R0
want 0 run --dry-run
want 0 explain acme/live#11
is_lease none
[ -z "$(lease_writes)" ] || fail "a pretend run wrote the lease" "$(lease_writes)"
# A paused run makes no GitHub call at all, lease included.
want 0 pause
: >"$S/gh.log"
want 0 run
[ ! -s "$S/gh.log" ] || fail "a paused run called GitHub" "$(cat "$S/gh.log")"

# An approval recorded on another host: its label stays, it counts for nothing here, and approving here is refused
# until this host holds the lease.
fleetcase
chat_pr 41
t3 m-41 thr-1 web user 2026-10-23T19:00:00Z "approve live#41 $(hs 41)"
lease set devbox 2026-10-23T20:30:00Z unpinned
on devbox2
chat 1 41 "approve live#41 $(hs 41)"
grep -q 'does not hold the merge-captain lease (holder: devbox)' "$out" && grep -q 'merge-captain fleet takeover' "$out" ||
    fail "the refusal on a standby" "$(cat "$out")"
[ -z "$(writes)" ] && [ -z "$(lease_writes)" ] && [ ! -e "$STATE/chat-approvals.jsonl" ] ||
    fail "a refused approval wrote something" "$(writes)"
on devbox
chat 0 41 "approve live#41 $(hs 41)"
grep -q '"approved/owner-chat"' "$S/pr_41.json" || fail "the leader did not label" "$(cat "$S/pr_41.json")"
on devbox2
want 0 fleet takeover
: >"$S/gh.log"
want 0 run
expect 41 needs-human "chat approval is from another host"
grep -q '"approved/owner-chat"' "$S/pr_41.json" || fail "another host's label was removed" "$(cat "$S/pr_41.json")"
! grep -qE -- '--remove-label approved/owner-chat|^pr merge' "$S/gh.log" || fail "foreign approval" "$(writes)"
grep -q 'does not count here' "$S/posted_41.txt" || fail "the comment must say why" "$(cat "$S/posted_41.txt")"
want 0 explain acme/live#41
grep -q 'another host' "$out" || fail "explain's step should name the other host" "$(cat "$out")"

# A label with no recording comment for this head is still removed.
for note in "" "<!-- merge-captain:chat-approval sha=$(hsha 99) -->"; do
    fleetcase
    chat_pr 42
    fx pr 42 "headRefOid=$(hsha 42)" 'labels=[{"name":"approved/owner-chat"}]' \
        "comments=[{\"author\":{\"login\":\"x\"},\"body\":\"$note\"}]"
    want 0 run
    expect 42 needs-human
    grep -q -- '--remove-label approved/owner-chat' "$S/gh.log" || fail "an unbacked label stayed ($note)" "$(writes)"
done

# With no [fleet] table nothing changes: no lease call, and an unrecorded label is removed as before.
rm -rf "$tmp"/fleet-*
on devbox2
newcase
chat_pr 43
fx pr 43 "headRefOid=$(hsha 43)" 'labels=[{"name":"approved/owner-chat"}]' \
    "comments=[{\"author\":{\"login\":\"x\"},\"body\":\"<!-- merge-captain:chat-approval sha=$(hsha 43) -->\"}]"
fx pr 44
fx class 44 R0
want 0 run
expect 44 merged
expect 43 needs-human
grep -q -- '--remove-label approved/owner-chat' "$S/gh.log" || fail "behaviour changed without [fleet]" "$(writes)"
grep -qE 'merge-captain/lease|git/(commits|refs?)|--json comments' "$S/gh.log" && fail "lease calls without [fleet]"
grep -q fleet_role "$out" && fail "fleet_role without [fleet]"
want 0 status
grep -q '^fleet' "$out" && fail "status shows a fleet without [fleet]"
want 0 fleet
grep -qx 'fleet: not configured' "$out" || fail "fleet without a table" "$(cat "$out")"
want 1 fleet takeover
want 2 fleet seize

for bad in 'primary = "DevBox"' 'ttl_minutes = 5' 'primry = "devbox"' 'lease_repo = "nope"'; do
    newcase
    printf '[fleet]\n%s\n' "$bad" >>"$CFG"
    grep -q '^primary' <<<"$bad" || echo 'primary = "devbox"' >>"$CFG"
    want 1 status
    grep -q '^error:.*fleet' "$out" || fail "bad [fleet] ($bad)" "$(cat "$out")"
done
MCHOST=""
STATE="$ONE_STATE"
newcase

finish
