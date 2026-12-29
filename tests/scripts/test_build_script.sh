#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091  # dynamic path resolved at runtime; harness lives at tests/lib.sh
. "$here/tests/lib.sh"
rendered="$(chez_render "$(chez_init personal)" "$here/home/run_onchange_after_20-build-claude-status.sh.tmpl")"
echo "$rendered" | shellcheck -s bash -
grep -q 'go build' <<<"$rendered" || { echo "FAIL: no go build"; exit 1; }
# onchange hash line must reference the Go source so edits retrigger.
grep -q 'claude-status' <<<"$rendered" || { echo "FAIL: missing target"; exit 1; }
# The glob over *.go must actually resolve to source files, not render empty.
grep -qE '[0-9a-f]{64}' <<<"$rendered" || { echo "FAIL: no Go source hash in rebuild trigger"; exit 1; }
echo "PASS"
