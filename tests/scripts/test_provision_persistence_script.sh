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
mkdir -p "$tmp/bin" "$tmp/root/run/user/4242/systemd" "$tmp/root/proc"
: >"$tmp/root/run/user/4242/systemd/private"
echo 'MemTotal:       16375584 kB' >"$tmp/root/proc/meminfo"

# Root-touching commands are stubs that record their argv, so the script runs
# end to end without root and the assertions are on what it wrote and asked for.
cat >"$tmp/bin/id" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = -u ]; then echo 0; else echo 4242; fi
STUB
for c in loginctl systemctl runuser; do
    cat >"$tmp/bin/$c" <<STUB
#!/usr/bin/env bash
echo "$c \$*" >>"$tmp/calls"
case "\$*" in *daemon-reload) echo "files=\$(find "$tmp/root/etc" -type f | wc -l)" >>"$tmp/calls" ;; esac
STUB
done
chmod +x "$tmp/bin/"*

run_script() {
    : >"$tmp/calls"
    PATH="$tmp/bin:$PATH" ROOT="$tmp/root" TARGET_USER=someone bash "$script" >"$tmp/out"
}
run_script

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
MemoryMax=85%
MemorySwapMax=6G
WANT
# 16375584 kB less 6G is above half of it; 512M below that is 9335M.
check_file 'etc/systemd/user/app-t3code.slice.d/50-oom-containment.conf' <<'WANT'
[Slice]
MemoryMax=9335M
MemorySwapMax=4G
WANT
check_file 'etc/systemd/user/t3code-.scope.d/50-oom-containment.conf' <<'WANT'
[Scope]
MemoryMax=4G
MemorySwapMax=1G
WANT

written=$(cd "$tmp/root" && find etc -type f | wc -l)
[ "$written" = 4 ] || fail "expected 4 files, got $written"

# Both managers reload, and only once every file is in place.
want_calls='systemctl daemon-reload
files=4
runuser -u someone -- env XDG_RUNTIME_DIR=/run/user/4242 systemctl --user daemon-reload
files=4'
got_calls=$(grep -E 'daemon-reload|^files=' "$tmp/calls")
[ "$got_calls" = "$want_calls" ] || fail "reload calls wrong" "$got_calls"
if grep -qE '(^| )(start|stop|restart|try-restart|reload-or-restart|disable|mask|kill|isolate)( |$)' "$tmp/calls"; then
    fail "must not restart or stop anything live" "$(cat "$tmp/calls")"
fi

# One agent gets 8G only where the shared cap leaves the others 4G beside it.
for want in '20569888 8' '19398656 8' '19398655 4'; do
    echo "MemTotal: ${want% *} kB" >"$tmp/root/proc/meminfo"
    run_script
    check_file 'etc/systemd/user/t3code-.scope.d/50-oom-containment.conf' <<WANT
[Scope]
MemoryMax=${want#* }G
MemorySwapMax=1G
WANT
done

# RAM under 9 GiB would put the shared cap below one agent's own, so such a host
# keeps only the recovery drop-in and loses any caps written before a resize.
for kb in 2014208 9437183; do
    echo "MemTotal: $kb kB" >"$tmp/root/proc/meminfo"
    run_script
    left=$(cd "$tmp/root" && find etc -type f)
    [ "$left" = 'etc/systemd/system/user@4242.service.d/50-oom-recovery.conf' ] || fail "$kb kB: caps must go" "$left"
    check_file 'etc/systemd/system/user@4242.service.d/50-oom-recovery.conf' <<'WANT'
[Service]
Restart=always
ManagedOOMMemoryPressure=auto
# memory caps skipped: host too small
WANT
    grep -q 'no protection from a runaway agent' "$tmp/out" || fail "$kb kB: the skip must be said" "$(cat "$tmp/out")"
    grep -q 'systemctl daemon-reload' "$tmp/calls" || fail "$kb kB: must still reload"
done

echo 'MemTotal: 9437184 kB' >"$tmp/root/proc/meminfo"
run_script
grep -qx 'MemoryMax=4096M' "$tmp/root/etc/systemd/user/app-t3code.slice.d/50-oom-containment.conf" ||
    fail "9 GiB is the smallest host that gets caps"
written=$(cd "$tmp/root" && find etc -type f | wc -l)
[ "$written" = 4 ] || fail "expected 4 files at the threshold, got $written"

echo "PASS"
