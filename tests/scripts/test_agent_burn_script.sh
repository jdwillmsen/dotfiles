#!/usr/bin/env bash
# agent-burn gates (decide) and queue handling, against a fake usage log; no model is called.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
tool="$here/home/dot_local/bin/executable_agent-burn"
fail() { echo "FAIL: $1"; [ $# -gt 1 ] && echo "$2"; exit 1; }
tmp="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf '$tmp'" EXIT
export AGENT_BURN_STATE="$tmp/state" AGENT_BURN_USAGE="$tmp/usage.jsonl"

reading() { # five weekly hours_left age_minutes
    python3 - "$@" <<'PY' >"$AGENT_BURN_USAGE"
import datetime as dt, json, sys
five, weekly, left, age = map(float, sys.argv[1:])
n = dt.datetime.now(dt.timezone.utc)
print(json.dumps({"at": (n - dt.timedelta(minutes=age)).isoformat(), "windows": [
    {"name": "session_5h", "used_pct": five, "resets_at": None},
    {"name": "weekly", "used_pct": weekly, "resets_at": (n + dt.timedelta(hours=left)).isoformat()}]}))
PY
}
field() { python3 -c "import json,sys; print(json.load(sys.stdin)['$1'])"; }
status() { python3 "$tool" status; }

mkdir -p "$AGENT_BURN_STATE/queue"
reading 5 24 60 5
[ "$(status | field reason)" = "queue is empty" ] || fail "empty queue must stop the run"
echo "repo: /x" >"$AGENT_BURN_STATE/queue/t.md"
[ "$(status | field go)" = "True" ] || fail "behind pace with a queued task must go" "$(status)"
reading 5 24 60 500
[ "$(status | field go)" = "False" ] || fail "a stale reading must stop the run"
reading 5 55 100 5
status | field reason | grep -q "not behind pace" || fail "on-pace usage must stop the run"
reading 80 24 60 5
status | field reason | grep -q "five-hour" || fail "a busy five-hour window must stop the run"
reading 5 91 1 5
status | field reason | grep -q "near the cap" || fail "near-cap weekly usage must stop the run"
echo '{"day": "'"$(date -u +%F)"'"}' >"$AGENT_BURN_STATE/runs.jsonl"
for _ in 1 2 3; do echo '{"day": "'"$(date -u +%F)"'"}' >>"$AGENT_BURN_STATE/runs.jsonl"; done
reading 5 24 60 5
status | field reason | grep -q "daily run cap" || fail "the daily cap must stop the run"
[ "$(python3 "$tool" run --dry-run | field go)" = "False" ] || fail "dry run must not start"

units="$here/home/dot_config/systemd/user"
grep -qx 'Type=oneshot' "$units/agent-burn.service" || fail "service must be oneshot"
grep -qx 'ExecStart=%h/.local/bin/agent-burn run' "$units/agent-burn.service" || fail "ExecStart"
grep -qx 'Persistent=false' "$units/agent-burn.timer" || fail "missed slots must not be caught up"
grep -qx 'Unit=agent-burn.service' "$units/agent-burn.timer" || fail "timer target"
echo "agent-burn: ok"
