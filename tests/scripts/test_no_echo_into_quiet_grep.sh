#!/usr/bin/env bash
# grep -q leaves at the first match. Under pipefail an echo cut off by that turns
# a match into a failure, at random and mostly on a busy machine.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
shape='(echo|printf) [^|]*"\$[^|]*\| *grep (-[a-zA-Z]+ )*-[a-zA-Z]*q'

# shellcheck disable=SC2016
for bad in 'echo "$OUT" | grep -q "x"' 'printf "%s\n" "$out" | grep -vqF x'; do
    grep -qE "$shape" <<<"$bad" || { echo "FAIL: the check misses: $bad"; exit 1; }
done
if hits="$(grep -rnE --include='*.sh' --exclude="$(basename "$0")" "$shape" "$here/tests")"; then
    echo "FAIL: read the text with grep -q … <<<\"\$OUT\" instead of a pipe:"
    echo "$hits"
    exit 1
fi
echo "PASS"
