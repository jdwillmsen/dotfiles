#!/usr/bin/env bash
# shellcheck disable=SC2016  # patterns here match literal shell text in the script under test
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
script="$here/scripts/provision-persistence.sh"
shellcheck -s bash "$script"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

grep -q '\[ "\$(id -u)" = 0 \] ||' "$script" || fail "no root check"
line_no=$(grep -n '\[ "\$(id -u)" = 0 \] ||' "$script" | head -1 | cut -d: -f1)
enable_line=$(grep -n '^\s*loginctl enable-linger' "$script" | head -1 | cut -d: -f1)
[ "$line_no" -lt "$enable_line" ] || fail "root check must run before enabling linger"

grep -q 'SUDO_USER' "$script" || fail "no fallback to \$SUDO_USER for the target user"
grep -q 'TARGET_USER' "$script" || fail "no TARGET_USER override"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/root/run/user/4242/systemd"
: >"$tmp/root/run/user/4242/systemd/private"

# Root-touching commands are stubs that record their argv, so the script runs
# end to end without root and the assertions are on what it wrote and asked for.
cat >"$tmp/bin/id" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = -u ]; then echo 0; else echo 4242; fi
STUB
for c in loginctl systemctl runuser; do
    printf '#!/usr/bin/env bash\necho "%s $*" >>"%s"\n' "$c" "$tmp/calls" >"$tmp/bin/$c"
done
chmod +x "$tmp/bin/"*

PATH="$tmp/bin:$PATH" ROOT="$tmp/root" TARGET_USER=someone bash "$script" >"$tmp/out"

check_file() {
    local path="$tmp/root/$1" diff_out
    [ -f "$path" ] || fail "missing file $1"
    diff_out=$(diff - "$path") || fail "wrong contents in $1" "$diff_out"
}

check_file 'etc/systemd/system/user@4242.service.d/50-oom-recovery.conf' <<'WANT'
[Service]
Restart=always
ManagedOOMMemoryPressure=auto
WANT
check_file 'etc/systemd/system/user-4242.slice.d/50-oom-containment.conf' <<'WANT'
[Slice]
MemoryMax=90%
MemorySwapMax=6G
WANT
check_file 'etc/systemd/user/app-t3code-agents.slice.d/50-oom-containment.conf' <<'WANT'
[Slice]
MemorySwapMax=4G
ManagedOOMMemoryPressure=kill
WANT
check_file 'etc/systemd/system/oomd-watch-agents.service' <<'WANT'
[Unit]
Description=Re-arm systemd-oomd's watch on the agents slice

[Service]
Type=oneshot
User=someone
Environment=XDG_RUNTIME_DIR=/run/user/4242
ExecStart=/usr/local/lib/devbox/oomd-watch-agents
LogLevelMax=notice
WANT
check_file 'etc/systemd/system/oomd-watch-agents.timer' <<'WANT'
[Unit]
Description=Check every minute that systemd-oomd still watches the agents slice

[Timer]
OnActiveSec=5s
OnUnitActiveSec=1min
AccuracySec=5s

[Install]
WantedBy=timers.target
WANT

written=$(cd "$tmp/root" && find etc usr -type f | wc -l)
[ "$written" = 6 ] || fail "expected 6 files, got $written"

# Both managers must load their files before the timer arms the watch.
want_calls='systemctl daemon-reload
runuser -u someone -- env XDG_RUNTIME_DIR=/run/user/4242 systemctl --user daemon-reload
systemctl enable --now oomd-watch-agents.timer'
got_calls=$(grep -E 'daemon-reload|enable --now' "$tmp/calls")
[ "$got_calls" = "$want_calls" ] || fail "reload/enable calls wrong" "$got_calls"
if grep -qE 'systemctl (--user )?([a-z-]+-)?(re)?(start|stop|kill) ' "$tmp/calls"; then
    fail "must not restart or stop anything live" "$(cat "$tmp/calls")"
fi

watch="$tmp/root/usr/local/lib/devbox/oomd-watch-agents"
[ -x "$watch" ] || fail "watch script is not executable"
shellcheck -s sh "$watch"
cat >"$tmp/bin/oomctl" <<'STUB'
#!/usr/bin/env bash
echo "Memory Pressure Monitored CGroups:"
cat "$OOMCTL_PATHS"
STUB
cat >"$tmp/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"$WATCH_CALLS"
case "$*" in
    *is-active*) exit "$SLICE_STATE" ;;
    *ControlGroup*) echo /user.slice/user-4242.slice/app-t3code-agents.slice ;;
esac
STUB
chmod +x "$tmp/bin/oomctl" "$tmp/bin/systemctl"

run_watch() {
    : >"$tmp/watch_calls"
    printf '%s\n' "$2" >"$tmp/paths"
    PATH="$tmp/bin:$PATH" SLICE_STATE="$1" OOMCTL_PATHS="$tmp/paths" \
        WATCH_CALLS="$tmp/watch_calls" "$watch" >/dev/null
}
rearm='systemctl --user set-property --runtime app-t3code-agents.slice ManagedOOMMemoryPressure=kill'
run_watch 0 '	Path: /user.slice/user-4242.slice/user@4242.service'
grep -qxF "$rearm" "$tmp/watch_calls" || fail "lost watch was not re-armed"
run_watch 0 '	Path: /user.slice/user-4242.slice/app-t3code-agents.slice'
if grep -q set-property "$tmp/watch_calls"; then fail "re-armed a watch that was there"; fi
run_watch 0 '	Path: /user.slice/user-7.slice/app-t3code-agents.slice'
grep -qxF "$rearm" "$tmp/watch_calls" || fail "another user's watch counted as ours"
run_watch 3 ''
if grep -q set-property "$tmp/watch_calls"; then fail "armed a slice that is not running"; fi

echo "PASS"
