#!/usr/bin/env bash
# claude-standin decides when a stand-in starts and stops, so T3 and agent-pace
# are stubs and the clock is pinned.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
standin="$here/home/dot_local/bin/executable_claude-standin"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -x "$standin" ] || fail "claude-standin missing or not executable"

tmp="$(mktemp -d)"
# shellcheck disable=SC2064  # $tmp must expand now: the trap outlives its scope
trap "rm -rf '$tmp'" EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"
export CLAUDE_STANDIN_STATE="$tmp/state"
export CLAUDE_STANDIN_LANES="$tmp/lanes.toml"
export CLAUDE_STANDIN_T3="$tmp/t3"
export CLAUDE_STANDIN_PACE="$tmp/pace"
export CLAUDE_STANDIN_PROJECT="$tmp/project"
t0=1800000000

lanes() { printf '[[lane]]\nid = "grok-build-4-7"\nprovider = "cursor"\nmodel = "grok-x"\nstatus = "%s"\n' "$1" >"$tmp/lanes.toml"; }
lanes active
# The stub logs each call (message newlines flattened) and answers from files.
cat >"$tmp/t3" <<'SH'
#!/bin/sh
d="$(dirname "$0")"
printf '%s ' "$@" | tr '\n' ' ' >>"$d/calls"
echo >>"$d/calls"
run="$(printf '%s ' "$@" | grep -o 'check --run [0-9a-f]*' | tail -1 | awk '{print $3}')"
[ -z "$run" ] || echo "$run" >"$d/run"
case "$2" in
add) ;;
start)
    # The start must already be on disk, or a run cut short here would repeat it.
    grep -q '"pending"' "$CLAUDE_STANDIN_STATE/state.json" 2>/dev/null || echo nopending >>"$d/calls"
    [ -f "$d/lose" ] && { printf '%s' "$4" >"$d/title"; exit 1; }
    echo "thread-1"
    ;;
send) [ ! -f "$d/nosend" ] ;;
list) if [ -f "$d/badlist" ]; then cat "$d/badlist"; elif [ -f "$d/threads.json" ]; then cat "$d/threads.json"; elif [ -f "$d/title" ]; then printf '[{"threadId":"thread-9","title":"%s"}]\n' "$(cat "$d/title")"; else echo '[]'; fi ;;
show) printf '{"thread":{"status":"%s"}}\n' "$(cat "$d/status")" ;;
esac
SH
cat >"$tmp/pace" <<'SH'
#!/bin/sh
cat "$(dirname "$0")/claude.json"
SH
chmod +x "$tmp/t3" "$tmp/pace"
: >"$tmp/calls"

claude() { printf '{"claude":{"state":"%s","until":%s,"refusals":%s}}\n' "$1" "${2:-null}" "${3:-3}" >"$tmp/claude.json"; }
status() { echo "$1" >"$tmp/status"; }
status completed
stamp() { date -u -d "@$((t0 + $1 * 60))" +%Y-%m-%dT%H:%M:%SZ; }
out="$tmp/out"
# at MINUTES WANT ARGS...
at() {
    local minutes="$1" want="$2" got=0
    shift 2
    CLAUDE_STANDIN_NOW="$((t0 + minutes * 60))" "$standin" "$@" >"$out" 2>&1 || got=$?
    [ "$got" = "$want" ] || fail "claude-standin $* at +${minutes}m exited $got, want $want" "$(cat "$out")"
}
# The stand-in's own check, with the run id its latest message gave.
chk() { at "$1" "$2" check --run "$(cat "$tmp/run")"; }
has() { grep -qF -- "$1" "$out" || fail "${2:-missing: $1}" "$(cat "$out")"; }
count() {
    local n
    n="$(grep -c -- "$1" "$tmp/calls" || true)"
    [ "$n" = "$2" ] || fail "${3:-$n calls match $1, want $2}" "$(cat "$tmp/calls")"
}
reset() {
    rm -rf "$CLAUDE_STANDIN_STATE" "$tmp/lose" "$tmp/nosend" "$tmp/title" "$tmp/badlist"
    : >"$tmp/calls"
    status completed
    lanes active
}
# A stand-in that is running at +20m.
running() {
    reset
    claude out
    at 0 0 on --lead lead-thread
    at 0 0 tick
    at 10 0 tick
    has "result: started"
    : >"$tmp/calls"
}

# ── Off by default: being out starts nothing ──
claude out
at 0 0 tick
at 20 0 tick
has "switch: off"
count "thread start" 0 "a switched-off stand-in started"

# ── One refusal is not enough, nor is one sighting ──
at 20 0 on --lead lead-thread
claude out null 1
at 30 0 tick
at 50 0 tick
has "one refusal so far"
count "thread start" 0 "a single refusal started a stand-in"
reset
claude out
at 0 0 on --lead lead-thread
at 30 0 tick
has "confirming"
count "thread start" 0 "one sighting started a stand-in"
at 40 0 tick
has "result: started"
count "thread start --title Stand-in: Claude is out (.*) --provider cursor --model grok-x $tmp/project" 1
at 50 0 tick
at 60 0 tick
count "thread start" 1 "a second stand-in started"
count "thread send" 0 "a round was sent early"
at 71 0 tick
has "result: next round"
count "thread send thread-1 Next round." 1
status running
at 120 0 tick
count "thread send thread-1 Next round." 1 "a busy stand-in was sent another round"
chk 120 0
has "verdict: continue"

# ── Claude back: ask it to stop, tell the lead only once its turn has ended ──
claude ok
chk 130 3
has "verdict: stop"
at 130 0 tick
has "result: stopping"
count "thread send thread-1 Stop: Claude is answering again" 1
at 140 0 tick
count "thread send lead-thread" 0 "the lead was told while a round was still running"
status completed
at 150 0 tick
has "result: stopped"
count "thread send lead-thread" 1 "the lead was not told"
at 160 0 tick
count "thread send lead-thread" 1 "the lead was told twice"

# ── Out again soon: the same thread, not a new one ──
claude out
at 170 0 tick
at 180 0 tick
count "thread start" 1 "an outage that resumed opened a second thread"
count "thread send thread-1 Claude is out again." 1

# ── A stop message T3 did not take is sent again, and the thread is not dropped ──
running
touch "$tmp/nosend"
claude ok
at 20 0 tick
at 30 0 tick
count "thread send thread-1 Stop:" 2
count "thread send lead-thread" 0
rm "$tmp/nosend"
at 40 0 tick
at 50 0 tick
count "thread send lead-thread" 1

running
touch "$tmp/nosend"
status running
claude ok
at 20 0 tick
at 50 0 tick
at 90 0 tick
has "result: stopped" "a thread that takes no message was held forever"
count "may still be running" 1

# ── Unknown just after the stated end keeps it; an hour later stands down ──
running
claude out "\"$(stamp 30)\""
at 25 0 tick
claude unknown
at 40 0 tick
count "thread send thread-1 Stop:" 0 "stood down before a scheduled run could show anything"
at 106 0 tick
count "thread send thread-1 Stop:" 1

# ── A lost reply from T3 does not start a second thread ──
reset
claude out
at 0 0 on
touch "$tmp/lose"
at 0 0 tick
at 10 0 tick
has "thread: thread-9" "a listed thread was not adopted"
at 20 0 tick
count "thread start" 1 "a lost reply started another thread"
reset
claude out
at 0 0 on
touch "$tmp/lose"
echo 'not json' >"$tmp/badlist"
at 0 0 tick
at 10 0 tick
has "result: unsure"
rm "$tmp/lose"
at 20 0 tick
has "result: unsure" "an unreadable list was taken as no thread"
at 30 0 tick
count "thread start" 1 "started again without knowing whether the first start worked"
rm "$tmp/badlist" "$tmp/title"
at 40 0 tick
at 50 0 tick
count "thread start" 2 "a start T3 never made was not tried again"

# ── An unreadable thread is given up, and said so ──
running
status 'x"'
at 20 0 tick
at 90 0 tick
has "result: gave up"
count "Nothing is standing in" 2

# ── Two failed rounds: nothing stands in, no restart, and it clears afterwards ──
running
status failed
at 41 0 tick
at 72 0 tick
has "result: gave up"
count "thread send lead-thread The stand-in gave up" 1
before="$(grep -c 'thread start' "$tmp/calls" || true)"
at 90 0 tick
at 100 0 tick
has "the stand-in model failed"
[ "$(grep -c 'thread start' "$tmp/calls" || true)" = "$before" ] || fail "a failed stand-in was restarted"
claude unknown
at 400 0 tick
claude out
status completed
at 30000 0 tick
at 30010 0 tick
has "result: started" "one failed outage blocked the next"

# ── Closed lane: one notice, no stand-in ──
reset
lanes paused
claude out
at 0 0 on
at 0 0 tick
at 10 0 tick
has "result: no stand-in"
at 20 0 tick
count "thread start --title Claude is out: no stand-in" 1

# ── Off stops a running stand-in ──
running
status running
at 20 0 off
count "Stop: the stand-in was switched off" 1
chk 21 3
status completed
at 30 0 tick
at 40 0 tick
count "thread start" 0

# ── A drill is read only, runs once, and needs no switch ──
reset
claude ok
status running
at 0 0 drill
has "practice: true"
count "thread start --title Stand-in: practice run" 1
count "READ ONLY" 1
chk 1 0
has "read only"
at 2 1 drill
at 10 0 tick
has "result: practice running"
status completed
at 20 0 tick
has "the practice round finished"
count "thread send" 0 "a drill sent another round or told the lead"
reset
status running
at 0 0 drill
at 70 0 tick
count "thread send thread-1 Stop: the practice run took over an hour" 1

# ── Every start was written down before T3 was asked ──
running
count nopending 0
reset
at 0 0 drill
count nopending 0 "a thread was started before it was on disk"

# ── A practice thread is never the one an outage goes back to ──
reset
claude ok
at 0 0 drill
at 10 0 tick
has "the practice round finished"
: >"$tmp/calls"
claude out
at 20 0 on
at 20 0 tick
at 30 0 tick
count "thread start" 1 "a real outage reused the practice thread"

# ── While stopping, check says stop even if Claude is out again ──
running
status running
claude ok
at 20 0 tick
claude out
chk 21 3

# ── Off during an unconfirmed start stops what turns out to exist ──
reset
claude ok
status running
touch "$tmp/lose"
echo 'not json' >"$tmp/badlist"
at 0 1 drill
at 1 0 off
chk 2 3
rm "$tmp/badlist" "$tmp/lose"
at 10 0 tick
count "thread send thread-9 Stop: the stand-in was switched off" 1

# ── Reusing a thread: only a readable, idle one is given up on ──
earlier() {
    running
    claude ok
    at 20 0 tick
    at 30 0 tick
    has "result: stopped"
    : >"$tmp/calls"
    claude out
    at 40 0 tick
    touch "$tmp/nosend"
}
earlier
status 'x"'
at 50 0 tick
at 60 0 tick
count "thread start" 0 "an unreadable earlier thread was replaced"
earlier
status running
at 50 0 tick
has "result: started" "a busy earlier thread was not taken back"
count "thread start" 0

# ── Waiting for an hour is stuck; the next outage gets a fresh thread ──
running
status waiting
at 20 0 tick
at 90 0 tick
has "result: gave up"
claude ok
status completed
at 100 0 tick
: >"$tmp/calls"
claude out
at 110 0 tick
at 120 0 tick
count "thread start" 1 "the stuck thread was reused"

# ── Only the current run may carry on ──
running
old="$(cat "$tmp/run")"
status waiting
at 20 0 tick
at 90 0 tick
claude ok
status completed
at 100 0 tick
claude out
at 110 0 tick
at 120 0 tick
chk 121 0
at 121 3 check --run "$old"
has "not the current"
at 121 3 check

# ── A deleted earlier thread is not waited on for ever ──
earlier
status 'x"'
at 50 0 tick
at 120 0 tick
rm "$tmp/nosend"
at 130 0 tick
count "thread start" 1 "a thread that cannot be read blocked a new one"

# ── A notice T3 keeps refusing is dropped in the end ──
running
status failed
at 41 0 tick
touch "$tmp/nosend"
at 72 0 tick
for m in $(seq 82 10 230); do at "$m" 0 tick; done
grep -q '"unsent"' "$CLAUDE_STANDIN_STATE/state.json" && fail "a refused notice was kept for ever"

# ── A notice T3 did not take is sent later ──
running
status failed
at 41 0 tick
touch "$tmp/nosend"
at 72 0 tick
rm "$tmp/nosend"
: >"$tmp/calls"
at 80 0 tick
count "thread send lead-thread The stand-in gave up" 1 "a lost notice was not sent again"

# ── One failed round is not counted twice when T3 refuses the next ──
running
status failed
touch "$tmp/nosend"
at 41 0 tick
at 51 0 tick
at 61 0 tick
grep -q '"gave_up": true' "$CLAUDE_STANDIN_STATE/state.json" && fail "one failed round was counted twice"

# ── A switch that is off stops a thread by itself, whatever else was recorded ──
running
sed -i 's/"enabled": true/"enabled": false/' "$CLAUDE_STANDIN_STATE/state.json"
chk 20 3
has "switched off"

# ── Its own folder, registered only when T3 does not know it ──
reset
at 0 0 on
count "project add" 0
reset
echo 'not json' >"$tmp/badlist"
at 0 0 on
count "project add $tmp/project --title Stand-in" 1

# ── A supervisor's conditions reach the practice thread ──
reset
at 0 0 drill --note "skip the blue thread"
count "Your supervisor adds: skip the blue thread" 1

# ── The stand-in's thread list: public only, no titles ──
reset
export CLAUDE_STANDIN_GH="$tmp/gh" CLAUDE_STANDIN_PROJECTS="$tmp/project" CLAUDE_STANDIN_ROUNDS="$tmp/rounds"
# shellcheck disable=SC2016  # the stub expands these itself
printf '#!/bin/sh\ncase "$3" in o/public) v=PUBLIC ;; o/secret) v=PRIVATE ;; *) echo "no repository $3" >&2; exit 1 ;; esac\nprintf '\''{"visibility":"%%s"}\\n'\'' "$v"\n' >"$tmp/gh"
chmod +x "$tmp/gh"
mkdir -p "$tmp/rounds"
echo '{"started":[{"thread":"mine"}]}' >"$tmp/rounds/2027-01-01T00:00Z.json"
python3 -I - "$tmp/threads.json" "$(stamp 0)" "$(stamp -2000)" <<'PY'
import json, sys
path, fresh, old = sys.argv[1:]
def t(i, repos, count=None, at=fresh):
    return {"threadId": i, "title": "Secret title " + i, "status": "idle", "updatedAt": at,
            "pullRequestCount": len(repos) if count is None else count,
            "pullRequests": [{"repository": r, "url": f"https://github.com/{r}/pull/1"} for r in repos]}
json.dump([t("open", ["o/public"]), t("shut", ["o/secret"]), t("mixed", ["o/public", "o/secret"]),
           t("long", ["o/public"], count=9), t("bare", []), t("mine", []), t("stale", ["o/public"], at=old),
           t("unknown", ["o/gone"])], open(path, "w"))
PY
at 0 0 threads
has "threads[2]{id,status,pull_requests}:"
has "open,idle,https://github.com/o/public/pull/1"
has "mine,idle"
grep -qiE "secret|shut|mixed|long|bare|stale|unknown" "$out" && fail "a thread or title it may not see was listed" "$(cat "$out")"
echo 'not json' >"$tmp/badlist"
at 0 1 threads
has "threads[0]"
rm "$tmp/badlist" "$tmp/threads.json"

# ── An unreadable agent-pace starts nothing ──
reset
printf '#!/bin/sh\nexit 1\n' >"$tmp/pace"
at 0 0 on
at 10 0 tick
at 20 0 tick
has "claude: unknown"
count "thread start" 0

# ── A broken state file is not read as "nothing running" ──
echo '{' >"$CLAUDE_STANDIN_STATE/state.json"
at 30 1 tick
has "cannot read"

# ── The units and the script that enables the timer ──
units="$here/home/dot_config/systemd/user"
trigger="$here/home/run_onchange_61-enable-claude-standin.sh.tmpl"
grep -qx 'ExecStart=%h/.local/bin/claude-standin tick' "$units/claude-standin.service" || fail "service ExecStart"
grep -q '^Environment=PATH=%h/.local/bin:' "$units/claude-standin.service" || fail "service needs a PATH"
grep -q '^TimeoutStartSec=' "$units/claude-standin.service" || fail "service needs a hard timeout"
grep -qx 'Persistent=false' "$units/claude-standin.timer" || fail "a missed tick must not be caught up"
grep -qx 'Unit=claude-standin.service' "$units/claude-standin.timer" || fail "timer target"
for u in claude-standin.service claude-standin.timer; do
    grep -qF "include \"dot_config/systemd/user/$u\" | sha256sum" "$trigger" ||
        fail "the trigger does not re-run when $u changes"
done
if command -v chezmoi >/dev/null 2>&1; then
    : >"$tmp/empty.toml"
    chezmoi execute-template --source "$here" --config "$tmp/empty.toml" <"$trigger" >"$tmp/run.sh" ||
        fail "the enable script does not render"
    shellcheck -s bash "$tmp/run.sh" || fail "the enable script does not lint"
else
    cp "$trigger" "$tmp/run.sh"
fi
trig="$tmp/trig"
mkdir -p "$trig/bin" "$trig/home/.config/systemd/user" "$trig/home/.local/bin"
cat >"$trig/bin/systemctl" <<'STUB'
#!/bin/sh
if [ "$2" = "show-environment" ]; then echo "HOME=$STUB_MANAGER_HOME"; exit 0; fi
echo "$*" >>"$CALL_LOG"
STUB
chmod +x "$trig/bin/systemctl"
enable() {  # $1 the user manager's home
    : >"$trig/calls"
    PATH="$trig/bin:/usr/bin:/bin" HOME="$trig/home" BASH_ENV=/dev/null XDG_CONFIG_HOME="$trig/home/.config" \
        CALL_LOG="$trig/calls" STUB_MANAGER_HOME="$1" bash "$tmp/run.sh" >"$out" 2>&1 ||
        fail "the enable script failed" "$(cat "$out")"
}
enable "$trig/home"
[ ! -s "$trig/calls" ] || fail "enabled with no unit or no T3" "$(cat "$trig/calls")"
cp "$units/claude-standin.timer" "$trig/home/.config/systemd/user/"
printf '#!/bin/sh\n' >"$trig/home/.local/bin/t3"
chmod +x "$trig/home/.local/bin/t3"
enable /elsewhere
[ ! -s "$trig/calls" ] || fail "a scratch destination enabled a live timer" "$(cat "$trig/calls")"
enable "$trig/home"
grep -qx -- '--user enable --now claude-standin.timer' "$trig/calls" || fail "the timer is not enabled" "$(cat "$trig/calls")"
grep -q 'claude-standin on' "$trig/calls" && fail "the enable script switched the stand-in on"

echo "ok: claude-standin"
