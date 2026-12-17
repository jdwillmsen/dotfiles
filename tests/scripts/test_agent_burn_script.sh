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
! grep -q "^PrivateTmp" "$units/agent-burn.service" || fail "PrivateTmp breaks bwrap user namespaces"
grep -qx 'Persistent=false' "$units/agent-burn.timer" || fail "missed slots must not be caught up"
grep -qx 'Unit=agent-burn.service' "$units/agent-burn.timer" || fail "timer target"
if command -v bwrap >/dev/null 2>&1; then
    export WT_BASE="$tmp/wt" HOME_REAL="$HOME"
    repo="$tmp/owner/r"; mkdir -p "$repo"
    git -C "$repo" init -q -b main && git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
    git -C "$repo" remote add origin "$repo" && git -C "$repo" fetch -q origin
    git -C "$repo" remote set-head origin main >/dev/null
    cfg_before="$(sha256sum "$repo/.git/config")"
    reading 5 24 60 5
    rm -f "$AGENT_BURN_STATE"/queue/* "$AGENT_BURN_STATE/runs.jsonl"
    printf 'repo: %s\nbrief\n' "$repo" >"$AGENT_BURN_STATE/queue/ok.md"
    export REPO="$repo"
    # shellcheck disable=SC2016  # the command string must reach bash unexpanded
    export AGENT_BURN_CMD='["bash","-c","git -c user.name=t -c user.email=t@t commit -q --allow-empty -m work; echo x > REPO_PATH/.git/commondir; env | grep -c -E \"SSH_AUTH|DBUS\" || true; ls $HOME/.ssh 2>&1 | head -1; test -e /run/docker.sock && ! head -c1 /run/docker.sock 2>/dev/null; true"]'
    AGENT_BURN_CMD="${AGENT_BURN_CMD//REPO_PATH/$repo}"
    out="$(python3 "$tool" run)"
    [ "$(echo "$out" | field commits)" = "1" ] || fail "the task's commit must come back as a branch" "$out"
    git -C "$repo" rev-parse --verify -q "$(echo "$out" | field branch)" >/dev/null || fail "branch missing in the source repo"
    [ "$cfg_before" = "$(sha256sum "$repo/.git/config")" ] || fail "source git config changed"
    [ ! -e "$repo/.git/commondir" ] || fail "the sandbox planted a commondir in the source repo"
    [ -e "$AGENT_BURN_STATE/done/ok.md" ] || fail "a finished task must move to done/"
        grep -q 'No such file' "$(echo "$out" | field log)" || fail "the ssh dir must not exist inside"
    # A malformed task is moved aside and counted, not retried forever.
    printf 'repo: /nonexistent\nbrief\n' >"$AGENT_BURN_STATE/queue/bad.md"
    printf 'repo: %s\nbase: --evil\nbrief\n' "$repo" >"$AGENT_BURN_STATE/queue/bad2.md"
    python3 "$tool" run >/dev/null; python3 "$tool" run >/dev/null
    [ -e "$AGENT_BURN_STATE/failed/bad.md" ] || fail "a task with a missing repo must move to failed/"
    [ -e "$AGENT_BURN_STATE/failed/bad2.md" ] || fail "a task with an option-like base must move to failed/"
    [ "$(wc -l <"$AGENT_BURN_STATE/runs.jsonl")" -ge 3 ] || fail "every attempt must leave a run record"
    [ ! -d "$(echo "$out" | field worktree)" ] || fail "the clone must be deleted after the fetch-back"
    # shellcheck disable=SC2016
    export AGENT_BURN_CMD='["bash","-c","curl -s -m6 -o /dev/null -w \"%{http_code}\" https://example.com; echo; ip -brief addr 2>/dev/null | grep -vc \"^lo\"; true"]'
    printf 'repo: %s\nbrief\n' "$repo" >"$AGENT_BURN_STATE/queue/net.md"
    out="$(python3 "$tool" run)"
    grep -q '^000$' "$(echo "$out" | field log)" || fail "an off-list host must be unreachable" "$(cat "$(echo "$out" | field log)")"
    # shellcheck disable=SC2016
    export AGENT_BURN_CMD='["bash","-c","ls /run | wc -l; test -e /run/tailscale/tailscaled.sock && echo TS || echo no-ts; mkdir ../x && chmod 000 ../x; true"]'
    rm -f "$AGENT_BURN_STATE/runs.jsonl"
    printf 'repo: %s\nbrief\n' "$repo" >"$AGENT_BURN_STATE/queue/run.md"
    out="$(python3 "$tool" run)"
    grep -q '^0$' "$(echo "$out" | field log)" || fail "/run must be empty inside" "$out"
    grep -q 'no-ts' "$(echo "$out" | field log)" || fail "the tailscaled socket must be hidden"
    [ ! -d "$(echo "$out" | field worktree)" ] || fail "a clone with an unreadable dir must still be deleted"
    unset AGENT_BURN_CMD
else
    echo "agent-burn: bwrap missing, skipping sandbox run test"
fi
# ── The enable script (home/run_onchange_59-enable-agent-burn.sh.tmpl) against a stubbed systemctl ──
trigger="$here/home/run_onchange_59-enable-agent-burn.sh.tmpl"
for u in agent-burn.service agent-burn.timer; do
    grep -qF "include \"dot_config/systemd/user/$u\" | sha256sum" "$trigger" || fail "the trigger does not re-run when $u changes"
done
if command -v chezmoi >/dev/null 2>&1; then
    : >"$tmp/empty.toml"
    chezmoi execute-template --source "$here" --config "$tmp/empty.toml" <"$trigger" >"$tmp/run.sh" ||
        fail "the enable script does not render"
    bash -n "$tmp/run.sh" || fail "the rendered enable script is not valid bash"
    trig="$tmp/trig"
    mkdir -p "$trig/bin" "$trig/home/.config/systemd/user"
    cp "$units/agent-burn.service" "$trig/home/.config/systemd/user/"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nif [ "$2" = "show-environment" ]; then echo "HOME=$STUB_MANAGER_HOME"; exit 0; fi\necho "$*" >>"$CALL_LOG"\n' >"$trig/bin/systemctl"
    chmod +x "$trig/bin/systemctl"
    run_trigger() { # $1 manager home
        : >"$trig/calls"
        trig_out="$(PATH="$trig/bin:/usr/bin:/bin" HOME="$trig/home" BASH_ENV=/dev/null \
            XDG_CONFIG_HOME="$trig/home/.config" CALL_LOG="$trig/calls" STUB_MANAGER_HOME="$1" bash "$tmp/run.sh" 2>&1)"
    }
    run_trigger /elsewhere
    { grep -q "skipping enable" <<<"$trig_out" && [ ! -s "$trig/calls" ]; } || fail "trigger must skip a scratch-dest apply" "$trig_out"
    run_trigger "$trig/home"
    grep -qx -- "--user daemon-reload" "$trig/calls" || fail "trigger never reloads systemd"
    grep -qx -- "--user enable --now agent-burn.timer" "$trig/calls" || fail "trigger must enable only the timer" "$(cat "$trig/calls")"
    rm "$trig/home/.config/systemd/user/agent-burn.service"
    run_trigger "$trig/home"
    { grep -q "not a home apply" <<<"$trig_out" && [ ! -s "$trig/calls" ]; } || fail "trigger must skip when the unit is absent" "$trig_out"
fi
echo "agent-burn: ok"
