#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
cli="$here/home/dot_local/bin/executable_agent-browser"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -x "$cli" ] || fail "agent-browser missing or not executable"
shellcheck -s bash "$cli"

tmp="$(mktemp -d)"
# Stubs exec sleep under their own name and arguments, so agent-browser finds
# them by command line as it does the real daemons.
cleanup() {
    local f
    for f in "$tmp"/run/*.pid "$tmp"/run/slot*/*.pid; do
        [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null
    done
    rm -rf "$tmp"
}
trap cleanup EXIT
bin="$tmp/bin"; mkdir -p "$bin"

# Each stub records its argv and then stays alive like the real daemon, so
# start/stop/status see real pids without launching a browser.
for b in Xvfb google-chrome x11vnc websockify; do
    cat >"$bin/$b" <<EOF
#!/usr/bin/env bash
echo "\$*" >"$tmp/$b.args"
exec -a "\$0 \$*" sleep 300
EOF
    chmod +x "$bin/$b"
done
cat >"$bin/tailscale" <<'EOF'
#!/usr/bin/env bash
echo 100.64.0.7
EOF
chmod +x "$bin/tailscale"
# CDP stub: /json/new hands out numbered targets; every call is logged.
cat >"$bin/curl" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$tmp/curl.log"
case "\$*" in
    */json/new*)
        n=\$(( \$(cat "$tmp/tabs" 2>/dev/null || echo 0) + 1 )); echo "\$n" >"$tmp/tabs"
        printf '{\n   "id": "T%s",\n   "type": "page"\n}\n' "\$n" ;;
    *) echo '{}' ;;
esac
EOF
chmod +x "$bin/curl"

# PATH is built from scratch: inherited, the real binaries on this machine
# would answer for the stubs.
run() {
    env -i HOME="$tmp/home" PATH="$bin:/usr/bin:/bin" \
        AGENT_BROWSER_RUN="$tmp/run" AGENT_BROWSER_PROFILE="$tmp/profile" \
        AGENT_BROWSER_DISPLAY=470 AGENT_BROWSER_CDP_PORT=19222 AGENT_BROWSER_VNC_PORT=15900 \
        AGENT_BROWSER_WEB_PORT=16080 \
        bash "$cli" "$@"
}
lease() { sed -n 's/^lease: //p' <<<"$1"; }

out="$(run)"
grep -q 'state: stopped' <<<"$out" || fail "no-args should report stopped" "$out"

out="$(run start https://example.com)"
a="$(lease "$out")"
[ -n "$a" ] || fail "start must print a lease" "$out"
grep -q 'slot: 0' <<<"$out" || fail "plain start must use the shared slot 0" "$out"
grep -q 'target: T1' <<<"$out" || fail "start must open its own tab" "$out"
grep -q 'viewer: http://100.64.0.7:16080/vnc.html' <<<"$out" || fail "viewer must use the tailnet address" "$out"
grep -q '/json/new.*=https://example.com' "$tmp/curl.log" || fail "start URL must open in the lease's tab" "$(cat "$tmp/curl.log")"

chrome_args="$(cat "$tmp/google-chrome.args")"
grep -q -- '--remote-debugging-address=127.0.0.1' <<<"$chrome_args" || fail "CDP must bind to loopback" "$chrome_args"
grep -q -- "--user-data-dir=$tmp/profile" <<<"$chrome_args" || fail "chrome must use the persistent profile" "$chrome_args"
grep -q -- '--password-store=basic' <<<"$chrome_args" || fail "chrome must not wait on the desktop keyring" "$chrome_args"
no_saving() {  # no_saving PROFILE_DIR
    python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(p["credentials_enable_service"] is not False or p["profile"]["password_manager_enabled"] is not False)' "$1/Preferences"
}
no_saving "$tmp/profile/Default" || fail "chrome must never offer to save a password"
grep -q -- '--disable-background-timer-throttling' <<<"$chrome_args" || fail "background tabs must not be throttled" "$chrome_args"
grep -q -- '-localhost' "$tmp/x11vnc.args" || fail "VNC must bind to localhost"
grep -q '100.64.0.7:16080' "$tmp/websockify.args" || fail "viewer must bind to the tailnet address only"
[ "$(stat -c %a "$tmp/profile")" = 700 ] || fail "profile must be private"
while read -r p; do
    [ ! -e "/proc/$p/fd/9" ] || fail "daemons must not inherit the lock fd; it would never be released"
done < <(cat "$tmp"/run/*.pid)

out="$(run start)"
b="$(lease "$out")"
{ [ -n "$b" ] && [ "$b" != "$a" ]; } || fail "a second start must get its own lease" "$out"
grep -q 'target: T2' <<<"$out" || fail "a second lease must get its own tab" "$out"

out="$(run stop)"
grep -q 'state: kept' <<<"$out" || fail "a lease-less stop must not kill other agents' browser" "$out"
out="$(run stop "$a")"
grep -q "released: $a" <<<"$out" || fail "stop <lease> should release it" "$out"
grep -q 'kept (in use by 1' <<<"$out" || fail "the browser must stay up while another lease lives" "$out"
grep -q '/json/close/T1' "$tmp/curl.log" || fail "releasing a lease must close its tab"
if grep -q '/json/close/T2' "$tmp/curl.log"; then fail "releasing a lease must not close another lease's tab"; fi

out="$(run wipe)" && fail "wipe without --yes must fail" "$out"
grep -q 'confirmation_required' <<<"$out" || fail "wipe should explain the confirmation" "$out"
out="$(run wipe --yes)" && fail "wipe while running must fail" "$out"
[ -d "$tmp/profile" ] || fail "profile must survive a refused wipe"

# A lease nobody has used within the TTL no longer holds the browser up.
touch -d '3 hours ago' "$tmp/run/leases/$b"
out="$(run stop)"
grep -q 'stopped: 4' <<<"$out" || fail "stale leases must not keep the browser up" "$out"
grep -q '/json/close/T2' "$tmp/curl.log" || fail "pruning a stale lease must close its tab"
grep -q 'kept; sessions persist' <<<"$out" || fail "stop must keep the profile" "$out"
out="$(run)"
grep -q 'state: stopped' <<<"$out" || fail "status after stop should be stopped" "$out"

out="$(run py "$b" x.py)" && fail "py on an expired lease must fail" "$out"
grep -q 'unknown_lease' <<<"$out" || fail "expired lease should be a structured error" "$out"

# Isolated slots: own ports, viewer and profile; never the shared slot 0.
run start >/dev/null
out="$(run start --slot auto)"
c="$(lease "$out")"
grep -q 'slot: 1' <<<"$out" || fail "auto must pick isolated slot 1, never shared slot 0" "$out"
grep -q 'cdp: http://127.0.0.1:19223' <<<"$out" || fail "slot 1 must shift the CDP port" "$out"
grep -q 'viewer: http://100.64.0.7:16081' <<<"$out" || fail "slot 1 must get its own viewer" "$out"
grep -q -- "--user-data-dir=$tmp/profile-slot1" "$tmp/google-chrome.args" || fail "slot 1 must use its own profile"
no_saving "$tmp/profile-slot1/Default" || fail "an isolated slot must never offer to save a password either"
out="$(run start --slot auto)"
grep -q 'slot: 2' <<<"$out" || fail "auto must skip a slot another lease holds" "$out"
out="$(run status)"
grep -q '  1,running,1,' <<<"$out" || fail "status should list every slot" "$out"
out="$(run stop "$c")"
{ grep -q 'slot: 1' <<<"$out" && grep -q 'stopped: 4' <<<"$out"; } || fail "the last lease on a slot stops that slot" "$out"
out="$(run stop --force)"
grep -q 'stopped: 4' <<<"$out" || fail "stop --force must stop a slot regardless of leases" "$out"
run stop --force --slot 2 >/dev/null

out="$(run wipe --yes)"
[ ! -e "$tmp/profile" ] || fail "wipe --yes should delete the profile" "$out"

# A clean wipe removes the profile and everything under it.
mkdir -p "$tmp/profile/Default/Cache"
echo login >"$tmp/profile/Default/Cookies"
echo cache >"$tmp/profile/Default/Cache/data"
out="$(run wipe --yes)"
grep -q "wiped: $tmp/profile" <<<"$out" || fail "a clean wipe must report the removed profile" "$out"
[ ! -e "$tmp/profile" ] || fail "a clean wipe must remove the whole profile tree" "$out"

# Entries that survive the removal are a failure, never a reported success:
# a chrome outliving its pid file, or a permission error, would keep logins.
# Root ignores the mode, so the case cannot be produced when running as root.
if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$tmp/profile"
    echo login >"$tmp/profile/Cookies"
    chmod 555 "$tmp/profile"
    out="$(run wipe --yes 2>/dev/null)" && fail "wipe must fail when entries survive it" "$out"
    [ -z "$out" ] || fail "an incomplete wipe must not print success on stdout" "$out"
    errout="$(run wipe --yes 2>&1 >/dev/null)" && fail "wipe must fail when entries survive it" "$errout"
    grep -q 'error: wipe_incomplete' <<<"$errout" || fail "an incomplete wipe should be a structured error" "$errout"
    grep -q "^path: $tmp/profile\$" <<<"$errout" || fail "an incomplete wipe must name the profile path" "$errout"
    grep -q '^leftover: 1$' <<<"$errout" || fail "an incomplete wipe must count the leftover entries" "$errout"
    [ -e "$tmp/profile/Cookies" ] || fail "the leftover test needs a file that survived"
    chmod 755 "$tmp/profile"
    rm -rf "$tmp/profile"
fi

out="$(run bogus)" && fail "unknown command must fail" "$out"
grep -q 'unknown_command' <<<"$out" || fail "unknown command should be a structured error" "$out"

for args in "start --slot" "stop --slot" "check site --slot" "wipe --slot" "status --slot"; do
    out="$(run $args)" && fail "trailing --slot must not loop: $args" "$out"
    grep -q 'error: usage' <<<"$out" || fail "trailing --slot should be a usage error: $args" "$out"
done

# stop <bogus-id>: a not-live id never clobbers --slot and never shuts a slot down
out="$(run start)"
d="$(lease "$out")"
[ -n "$d" ] || fail "setup start for bogus-stop test" "$out"
out="$(run stop bogus-id)" && fail "stop <bogus-id> must not succeed" "$out"
grep -q 'unknown_lease' <<<"$out" || fail "stop <bogus-id> should be a structured unknown_lease error" "$out"
grep -q 'released: none' <<<"$out" || fail "stop <bogus-id> should report released: none" "$out"
if grep -q 'stopped:' <<<"$out"; then fail "stop <bogus-id> must not shut a slot down" "$out"; fi
out="$(run status)"
grep -q 'state: running' <<<"$out" || fail "stop <bogus-id> must not stop the running slot" "$out"
out="$(run stop --force --slot 1 bogus-id)" && fail "stop --force --slot 1 <bogus-id> must not succeed" "$out"
grep -q 'unknown_lease' <<<"$out" || fail "stop --force <bogus-id> should be unknown_lease" "$out"
if grep -q 'stopped:' <<<"$out"; then fail "stop --force --slot 1 <bogus-id> must not shut down any slot" "$out"; fi
out="$(run status)"
grep -q 'state: running' <<<"$out" || fail "stop --force --slot 1 <bogus-id> must not stop slot 0" "$out"
out="$(run stop --slot 2 bogus-id)" && fail "stop --slot 2 <bogus-id> must not succeed" "$out"
if grep -q 'stopped:' <<<"$out"; then fail "stop --slot 2 <bogus-id> must not shut a slot down" "$out"; fi
out="$(run status)"
grep -q 'state: running' <<<"$out" || fail "stop --slot 2 <bogus-id> must not stop slot 0" "$out"
run stop "$d" >/dev/null
run stop --force >/dev/null 2>&1 || true

# canonical slot identity: leading zeros are the same slot
out="$(run start --slot 00)"
grep -q 'slot: 0' <<<"$out" || fail "--slot 00 must count as slot 0" "$out"
grep -q 'cdp: http://127.0.0.1:19222' <<<"$out" || fail "--slot 00 must keep slot 0 ports" "$out"
grep -q -- "--user-data-dir=$tmp/profile" "$tmp/google-chrome.args" || fail "--slot 00 must use the slot-0 profile" "$out"
if [ -e "$tmp/profile-slot00" ]; then fail "--slot 00 must not create a slot00 profile"; fi
case "$(lease "$out")" in s0-*) ;; *) fail "--slot 00 lease id must be s0-*" "$out" ;; esac
out="$(run status --slot 00)"
grep -q 'slot: 0' <<<"$out" || fail "status --slot 00 must count as slot 0" "$out"
run stop --force --slot 00 >/dev/null

# shared slot-flag parser: --slot N and --slot=N on every subcommand
out="$(run start --slot=1)"
grep -q 'slot: 1' <<<"$out" || fail "start must accept --slot=1" "$out"
run stop --force --slot=1 >/dev/null
out="$(run status --slot=0)"
grep -q 'slot: 0' <<<"$out" || fail "status must accept --slot=0" "$out"

# wipe targets exactly the named slot and rejects unknown args
mkdir -p "$tmp/profile" "$tmp/profile-slot1"
echo keep >"$tmp/profile/keep"
echo gone >"$tmp/profile-slot1/gone"
out="$(run wipe --yes --slot=1)"
[ ! -e "$tmp/profile-slot1" ] || fail "wipe --slot=1 must remove only slot 1 profile" "$out"
[ -e "$tmp/profile/keep" ] || fail "wipe --slot=1 must leave slot 0 profile" "$out"
mkdir -p "$tmp/profile-slot1"
for bad in "--slot1" "--slotX" "--bogus" "extra"; do
    out="$(run wipe --yes "$bad")" && fail "wipe must reject unknown arg: $bad" "$out"
    grep -q 'error: usage' <<<"$out" || fail "wipe unknown arg should be usage error: $bad" "$out"
done
# unknown flags with a following value are never silently shifted
for bad in "--slott" "-slot"; do
    out="$(run wipe --yes "$bad" 1)" && fail "wipe must reject unknown option: $bad" "$out"
    grep -q 'error: usage' <<<"$out" || fail "wipe unknown option should be usage error: $bad" "$out"
done
[ -e "$tmp/profile/keep" ] || fail "rejected wipe must not delete slot 0 profile"
[ -e "$tmp/profile-slot1" ] || fail "rejected wipe must not delete slot 1 profile"
for bad in "--bogus" "--slotX" "--slott"; do
    out="$(run check site "$bad")" && fail "check must reject unknown option: $bad" "$out"
    grep -q 'error: usage' <<<"$out" || fail "check unknown option should be usage error: $bad" "$out"
done
out="$(run check site --unknown-site-flag)" && fail "check must reject unknown options" "$out"
grep -q 'error: usage' <<<"$out" || fail "check unknown option should be usage error" "$out"

# check --slot=N is accepted, never treated as the site
out="$(run check github --slot=1)" || true
grep -q 'slot 1 browser is not running' <<<"$out" || fail "check --slot=1 must select slot 1, not site" "$out"
out="$(run check github --slot 1)" || true
grep -q 'slot 1 browser is not running' <<<"$out" || fail "check --slot 1 must select slot 1" "$out"

# agent_browser._record_target never recreates a removed lease file
command -v python3 >/dev/null || fail "python3 not found"
py_lease="$tmp/pylease"
printf 'slot=0\ntarget=T1\ncreated=1\n' >"$py_lease"
PYTHONPATH="$here/home/dot_local/share/agent-browser" python3 - "$py_lease" <<'PY' || fail "_record_target must update existing and never recreate removed lease"
import os, sys
os.environ["AGENT_BROWSER_LEASE_FILE"] = sys.argv[1]
from agent_browser import _record_target
_record_target("T2")
lines = open(sys.argv[1]).read().splitlines()
assert "target=T2" in lines and "slot=0" in lines and not any(l.startswith("target=T1") for l in lines), lines
os.remove(sys.argv[1])
_record_target("T3")
assert not os.path.exists(sys.argv[1]), "a removed lease file must not be recreated"
PY

# py returns as soon as its script does, even when the caller captures its output.
# shellcheck disable=SC2016  # expanded by the stub, not here
printf '#!/usr/bin/env bash\necho "py-ran $AGENT_BROWSER_LEASE"\n' >"$bin/uv"
chmod +x "$bin/uv"
out="$(run start)"
lp="$(lease "$out")"
t0=$(date +%s)
out="$(timeout 20 bash -c "$(declare -f run); $(declare -p tmp bin cli); run py $lp x.py")" ||
    fail "py must finish while its output is captured" "$out"
[ $(($(date +%s) - t0)) -le 5 ] || fail "py held captured output open after the script ended"
grep -q "py-ran $lp" <<<"$out" || fail "py must run the script with its lease" "$out"
run stop "$lp" >/dev/null

# Chrome's children outlive its main process and keep writing to the profile:
# stop must wait for them, and end the ones that do not leave by themselves.
child() {  # child SCRIPT -> a stand-in renderer holding the slot 0 profile
    bash -c 'exec -a "$1 --type=renderer --user-data-dir=$2" bash -c "$3"' _ \
        "$bin/google-chrome" "$tmp/profile" "$1" >/dev/null 2>&1 &
    child_pid=$!
    disown "$child_pid"
    sleep 0.3
}
run start >/dev/null
child "sleep 2; touch '$tmp/child-exited'"
out="$(run stop --force)"
[ -e "$tmp/child-exited" ] || fail "stop must wait for chrome children to exit" "$out"
run start >/dev/null
child 'while :; do sleep 1; done'
out="$(run stop --force)"
if kill -0 "$child_pid" 2>/dev/null && [ "$(ps -o stat= -p "$child_pid" | cut -c1)" != Z ]; then
    kill -KILL "$child_pid"
    fail "stop must kill a chrome child that outlasts the wait" "$out"
fi

# A lost pid file must not start a second viewer, and stop must end every copy.
out="$(run start)"
l1="$(lease "$out")"
web1="$(cat "$tmp/run/web.pid")"
rm -f "$tmp/run/web.pid" "$tmp/run/vnc.pid" "$tmp/run/xvfb.pid"
# A stray copy, as a lost pid file used to leave behind.
(exec -a "$bin/websockify --web /usr/share/novnc 100.64.0.7:16080 localhost:15900" sleep 300) &
stray=$!
out="$(run start)"
l2="$(lease "$out")"
grep -q '^xvfb,up\|  xvfb,up' <<<"$(run)" || fail "status must find xvfb without its pid file" "$(run)"
n="$(pgrep -f '100.64.0.7:16080 localhost:15900' | wc -l)"
[ "$n" = 2 ] || fail "start must not launch another viewer while one runs (have $n)"
# A shell that only mentions the daemons' arguments, like an agent's bash -c, is not one of them.
bash -c "sleep 60; : $bin/Xvfb :470 --user-data-dir=$tmp/profile" &
decoy=$!
run stop "$l1" >/dev/null
out="$(run stop "$l2")"
grep -q 'stopped: 4' <<<"$out" || fail "last lease must stop the slot" "$out"
sleep 0.2
kill -0 "$web1" 2>/dev/null && fail "stop must end the adopted viewer"
kill -0 "$stray" 2>/dev/null && fail "stop must end a duplicate viewer"
kill -0 "$decoy" 2>/dev/null || fail "stop must not kill a shell that only mentions the daemons"
kill "$decoy" 2>/dev/null || true

# Chrome can be on any profile folder, and a damaged one must not keep it down.
mkdir -p "$tmp/profile/Profile 1" "$tmp/profile/Profile 2" "$tmp/profile/Profile 3"
echo '{"profile":{"last_used":"Profile 1"}}' >"$tmp/profile/Local State"
echo '{"homepage":"kept","profile":{"name":"work"}}' >"$tmp/profile/Profile 1/Preferences"
printf '{"trunc' >"$tmp/profile/Profile 2/Preferences"
echo '{"profile":{}}' >"$tmp/profile/Profile 3/Preferences"
rm "$tmp/profile/Default/Preferences"
rm -f "$tmp/google-chrome.args"
out="$(run start)" || fail "a damaged profile must not stop the browser" "$out"
grep -q "warning: could not turn off password saving in $tmp/profile/Profile 2/Preferences" <<<"$out" || fail "a damaged profile needs a warning" "$out"
[ -e "$tmp/google-chrome.args" ] || fail "chrome must still launch"
[ "$(cat "$tmp/profile/Profile 2/Preferences")" = '{"trunc' ] || fail "a damaged file must be left untouched"
for d in Default "Profile 1" "Profile 3"; do
    no_saving "$tmp/profile/$d" || fail "password saving must be off in $d"
done
grep -q '"homepage": "kept"' "$tmp/profile/Profile 1/Preferences" || fail "other settings must survive"
grep -q '"name": "work"' "$tmp/profile/Profile 1/Preferences" || fail "other profile settings must survive"
run stop --force >/dev/null

# Old tabs must not come back, whichever profile holds them; the logins must stay.
for d in Default "Profile 1"; do
    mkdir -p "$tmp/profile/$d/Sessions" "$tmp/profile/$d/Sessions_Encrypted"
    touch "$tmp/profile/$d/Sessions/Session_1" "$tmp/profile/$d/Sessions_Encrypted/Session_1" "$tmp/profile/$d/Cookies"
done
# Each daemon runs in its own memory-capped scope, and its pid file still names it.
cat >"$bin/systemd-run" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$tmp/systemd-run.log"
while [ \$# -gt 0 ]; do
    case "\$1" in --) shift; break ;; -p) shift 2 ;; -*) shift ;; *) break ;; esac
done
exec "\$@"
EOF
chmod +x "$bin/systemd-run"
out="$(run start)"
l1="$(lease "$out")"
for d in Default "Profile 1"; do
    [ ! -e "$tmp/profile/$d/Sessions" ] && [ ! -e "$tmp/profile/$d/Sessions_Encrypted" ] || fail "old tabs must be cleared in $d"
    [ -e "$tmp/profile/$d/Cookies" ] || fail "clearing tabs must keep logins in $d"
done
for c in xvfb chrome vnc web; do
    grep -q -- "MemoryMax=4G.*OOMPolicy=continue --unit=agent-browser-slot0-$c-[0-9]* -- " "$tmp/systemd-run.log" || fail "$c needs its own scope" "$(cat "$tmp/systemd-run.log")"
done
ps -p "$(cat "$tmp/run/chrome.pid")" -o args= | grep -q "^$bin/google-chrome --user-data-dir" || fail "the pid file must name chrome itself"
# A later start finds the browser running and must leave its tabs alone.
mkdir -p "$tmp/profile/Default/Sessions"
l2="$(lease "$(run start)")"
[ -e "$tmp/profile/Default/Sessions" ] || fail "a running browser's tabs must be left alone"
run stop "$l2" >/dev/null
out="$(run stop "$l1")"
grep -q 'stopped: 4' <<<"$out" || fail "stop must end scoped daemons" "$out"
rm "$bin/systemd-run"

# No tailnet means no viewer at all: never fall back to another interface.
printf '#!/usr/bin/env bash\nexit 1\n' >"$bin/tailscale"
out="$(run start)" && fail "start without a tailnet address must fail" "$out"
grep -q 'no_tailnet' <<<"$out" || fail "missing tailnet should be a structured error" "$out"

echo "ok: agent-browser"
