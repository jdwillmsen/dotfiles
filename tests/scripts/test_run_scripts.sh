#!/usr/bin/env bash
# The CI runner decides which test files run and whether a failure is seen, so
# both are asserted against a throwaway suite.
# shellcheck disable=SC2015,SC2016  # `A && B || fail` exits; fixtures are deliberately unexpanded
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
runner="$here/tests/run_scripts.py"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
suite="$tmp/scripts"
mkdir -p "$suite/fixtures"
echo data >"$suite/fixtures/data.txt"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}
run() {
    rc=0
    out="$(python3 -I "$runner" --dir "$suite" "$@" 2>&1)" || rc=$?
}

for n in a b c d e; do
    printf 'echo "out-%s"; sleep 0.2; echo "more-%s"\n' "$n" "$n" >"$suite/test_$n.sh"
done

manifests=()
for i in 1 2 3; do
    run --shard "$i/3" --jobs 2 --manifest "$tmp/m$i"
    [ "$rc" = 0 ] || fail "shard $i failed" "$out"
    manifests+=("$tmp/m$i")
done
run --verify "${manifests[@]}"
[ "$rc" = 0 ] || fail "three shards should cover every file once" "$out"
run --verify "$tmp/m1" "$tmp/m2"
[ "$rc" = 1 ] && grep -q 'never ran' <<<"$out" || fail "a missing shard must be reported" "$out"
run --verify "${manifests[@]}" "$tmp/m1"
[ "$rc" = 1 ] && grep -q 'ran more than once' <<<"$out" || fail "a repeated file must be reported" "$out"

run --jobs 5
[ "$rc" = 0 ] || fail "passing suite" "$out"
for n in a b c d e; do
    grep -A1 "^out-$n\$" <<<"$out" | grep -qx "more-$n" || fail "output of test_$n.sh is interleaved" "$out"
done

printf 'echo boom; exit 3\n' >"$suite/test_c.sh"
run --jobs 5
[ "$rc" = 1 ] || fail "a failing file must fail the run (rc=$rc)" "$out"
grep -q "^FAILED: $suite/test_c.sh\$" <<<"$out" || fail "the failing file is not named" "$out"
grep -q '5 files in .*, 1 failed' <<<"$out" || fail "the other files must still run" "$out"

# A file's private directories differ from its neighbour's.
printf 'echo "home=$HOME tmp=$TMPDIR"\n' >"$suite/test_c.sh"
cp "$suite/test_c.sh" "$suite/test_d.sh"
run
[ "$(grep '^home=' <<<"$out" | sort -u | wc -l)" = 2 ] || fail "two files shared a HOME or TMPDIR" "$out"

for stray in check_thing.sh test_thing.py sub/test_nested.sh; do
    mkdir -p "$suite/$(dirname "$stray")"
    echo 'exit 0' >"$suite/$stray"
    run
    [ "$rc" = 1 ] && grep -qF "$stray" <<<"$out" || fail "$stray would be silently left out" "$out"
    rm "$suite/$stray"
done
echo "PASS"
