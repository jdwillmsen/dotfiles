#!/usr/bin/env bash
# Covers scripts/provision-captain-account.sh, scripts/check-captain-boundary.sh, scripts/captain-account/mcap-call
# and the forwarding in executable_merge-captain. Nothing here needs root; the two-account behaviour is
# fixtures/captain-account/container.sh.
# shellcheck disable=SC2015  # `A && B || fail` exits
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
tool="$here/home/dot_local/bin/executable_merge-captain"
call="$here/scripts/captain-account/mcap-call"
prov="$here/scripts/provision-captain-account.sh"
check="$here/scripts/check-captain-boundary.sh"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for f in "$call" "$prov" "$check"; do
    [ -x "$f" ] || fail "$f must be executable"
    bash -n "$f" || fail "$f does not parse"
done

# Each of these is refused before the wrapper starts anything.
for args in "" run resume "auth jdwillmsen" auth-app "fleet takeover" "status --x" "--help" "/bin/bash"; do
    rc=0
    # shellcheck disable=SC2086  # each entry is an argument list
    out="$("$call" $args)" || rc=$?
    [ "$rc" = 2 ] && [[ $out == error:* ]] || fail "mcap-call must refuse: '$args'" "$rc $out"
done

if [ "$(id -u)" != 0 ]; then
    rc=0
    "$prov" install nobody >"$tmp/out" 2>&1 || rc=$?
    [ "$rc" = 1 ] && grep -q 'run this as root' "$tmp/out" || fail "provisioning must need root" "$(cat "$tmp/out")"
fi

# The agents' copy passes their verbs to the captain's account once it is marked active, and nothing else.
mkdir -p "$tmp/home"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/sudo.log"\n' "$tmp" >"$tmp/sudo"
chmod +x "$tmp/sudo"
mc() {
    env HOME="$tmp/home" MERGE_CAPTAIN_STATE="$tmp/state" MERGE_CAPTAIN_TOKENS="$tmp/tokens" \
        MERGE_CAPTAIN_ACTIVE="$tmp/active" MERGE_CAPTAIN_SUDO="$tmp/sudo" "$tool" "$@"
}
mc ledger log >"$tmp/out" || fail "an empty ledger is not an error" "$(cat "$tmp/out")"
[ ! -e "$tmp/sudo.log" ] || fail "forwarded before the account was active"
mkdir -p "$tmp/state"
printf '{"n":1}\n' >"$tmp/state/log.jsonl.1"
printf '{"n":2}\n{"n":3}\n' >"$tmp/state/log.jsonl"
[ "$(mc ledger log --tail 2)" = $'{"n":2}\n{"n":3}' ] || fail "ledger --tail"

: >"$tmp/active"
for v in status "explain o/r#1" "pause --reason x" fleet "approve-from-chat o/r#1 --thread t --card"; do
    : >"$tmp/sudo.log"
    # shellcheck disable=SC2086
    mc $v || fail "forwarding $v"
    [ "$(cat "$tmp/sudo.log")" = "-n -u merge-captain -H /opt/merge-captain/bin/mcap-call $v" ] ||
        fail "forwarded wrongly: $v" "$(cat "$tmp/sudo.log")"
done
: >"$tmp/sudo.log"
for v in run resume "auth jdwillmsen" "fleet release"; do
    rc=0
    # shellcheck disable=SC2086
    mc $v >"$tmp/out" 2>&1 || rc=$?
    [ "$rc" = 2 ] && grep -q "owner" "$tmp/out" || fail "$v must be left to the owner" "$(cat "$tmp/out")"
done
[ ! -s "$tmp/sudo.log" ] || fail "an owner command reached sudo" "$(cat "$tmp/sudo.log")"

# Ledgers come over their own socket, never through sudo, and never from this account's stale copy.
: >"$tmp/sudo.log"
rc=0
out="$(mc ledger log 2>&1)" || rc=$?
if [ ! -S /run/merge-captain-ledger.sock ]; then
    [ "$rc" = 1 ] && [[ $out == *"cannot read the log ledger from the captain's account"* ]] ||
        fail "an unanswered ledger request must say so" "$rc $out"
fi
[ ! -s "$tmp/sudo.log" ] || fail "a ledger request went through sudo" "$(cat "$tmp/sudo.log")"

# The wrapper's list and the tool's must agree.
for v in status explain pause approve-from-chat fleet; do
    grep -q "\"$v\"" <(grep '^AGENT_VERBS' "$tool") && grep -qE "(^|[ |])$v([ |)])" "$call" ||
        fail "verb $v is not in both lists"
done
grep -qx 'ConditionPathExists=!/etc/merge-captain/active' "$here/home/dot_config/systemd/user/merge-captain.service" ||
    fail "the user unit must stand down once the captain has its own account"
grep -qx 'User=merge-captain' "$here/scripts/captain-account/merge-captain.service" || fail "system unit user"
# A pause that cannot be written says so instead of crashing.
rm -rf "$tmp/active" "$tmp/state"
rc=0
out="$(ulimit -f 0 && mc pause --reason x 2>&1)" || rc=$?
[ "$rc" != 0 ] && [[ $out != *Traceback* && $out == *"cannot write the pause reason"* ]] ||
    fail "pause with nowhere to write" "$rc $out"

for line in PrivateTmp=yes UMask=0077; do
    grep -qx "$line" "$here/scripts/captain-account/merge-captain.service" || fail "system unit must set $line"
done
echo PASS
