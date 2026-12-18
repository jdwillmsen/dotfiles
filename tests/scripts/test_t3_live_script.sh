#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
script="$here/home/dot_local/bin/executable_t3-live"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -x "$script" ] || fail "t3-live missing or not executable"
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck "$script" || fail "shellcheck"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/sys"
for b in env bash sh sed head ls sort tail; do
    src="$(command -v "$b")" || fail "test host is missing $b"
    ln -s "$src" "$tmp/sys/$b"
done

stub() {  # $1 = path, $2 = name it reports
    mkdir -p "$(dirname "$1")"
    printf '#!/bin/sh\necho "%s $*"\n' "$2" >"$1"
    chmod +x "$1"
}

case_no=0
reset() {  # a new directory per case, so nothing leaks from the one before
    case_no=$((case_no + 1))
    root="$tmp/case$case_no"
    mkdir -p "$root/home/.t3/userdata" "$root/home/.t3/runtime" "$root/bin"
    stub "$root/home/.t3/runtime/versions/0.1.14/t3" v14
    stub "$root/home/.t3/runtime/versions/0.1.16/t3" v16
}
server() {  # $1 = pid, $2 = version
    printf '{"version":1,"pid":%s,"port":3773,"serverVersion":"%s"}\n' "$1" "$2" \
        >"$root/home/.t3/userdata/server-runtime.json"
}
service() {
    printf '{\n  "protocol": 4,\n  "activeVersion": "%s"\n}\n' "$1" >"$root/home/.t3/runtime/service-state.json"
}
run() {
    rc=0
    out="$(PATH="$root/bin:$tmp/sys" HOME="$root/home" BASH_ENV=/dev/null T3CODE_HOME='' \
        "$(command -v bash)" "$script" "$@" 2>&1)" || rc=$?
}
expect() {  # $1 = output, $2 = message
    if [ "$rc" -ne 0 ] || [ "$out" != "$1" ]; then fail "$2" "rc=$rc out=$out"; fi
}

reset; server "$$" 0.1.14; service 0.1.16; stub "$root/bin/t3" path-t3
run auth session list
expect "v14 auth session list" "did not use the running server's version"

reset; server 999999999 0.1.14; service 0.1.16
run pair
expect "v16 pair" "trusted a dead server's record over the service's version"

reset; service 0.1.14
run pair --label "work laptop"
expect "v14 pair --label work laptop" "did not use the service's version"

reset; server "$$" 0.1.15; stub "$root/bin/npx" npx; stub "$root/bin/t3" path-t3
run pair
expect "npx --yes t3@0.1.15 pair" "a version with no installed binary must be fetched exactly"

reset; stub "$root/bin/t3" path-t3
run pair
expect "path-t3 pair" "no T3 state should fall back to t3 on PATH"

reset; stub "$root/bin/npx" npx
run pair
expect "npx --yes t3@latest pair" "no T3 state and no t3 should fall back to latest"

reset
run pair
[ "$rc" -ne 0 ] || fail "succeeded with no way to reach t3" "$out"
echo "$out" | grep -q "neither t3 nor npx" || fail "missing dependency not named" "$out"

echo "PASS"
