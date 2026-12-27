#!/usr/bin/env bash
# The skill is instructions, not code, so what can be pinned is the guard rails
# the owner set for it: Done only for R0-R2 work this session checked live,
# everything else bundled into one decision, OPS left untouched, and every
# transition re-read.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
skill="$here/home/private_dot_claude/skills/backlog-sweep/SKILL.md"
fail() { echo "FAIL: $1"; exit 1; }

[ -f "$skill" ] || fail "SKILL.md missing"
head -4 "$skill" | grep -q '^name: backlog-sweep$' || fail "frontmatter name missing"
grep -q '^description: .*where are we' "$skill" || fail "description must carry the rundown trigger"
[ "$(wc -l <"$skill")" -le 150 ] || fail "SKILL.md over 150 lines"

grep -q 'stream key' "$skill" || fail "skill must resolve the project with 'stream key'"
grep -qF "\`live\`, R0-R2, and **this session ran the final check itself** → comment" "$skill" ||
    fail "Done must be limited to R0-R2 tickets this session checked live"
grep -qF -- "- R3, \`needs-human\` or \`human-only\`, or a final check that is the owner" "$skill" ||
    fail "R3 and owner-checked tickets must go to the owner decision"
tr -s '\n ' ' ' <"$skill" | grep -qF 'owner decision, never Done, however strong the evidence' ||
    fail "R3 and owner-checked tickets must never be closed on evidence"
tr -s '\n ' ' ' <"$here/home/dot_config/agents/delivery.md" |
    grep -qF "Only the owner decides Done for a ticket that is R3, is labelled \`needs-human\`" ||
    fail "delivery.md must keep R3 and needs-human closes with the owner"
grep -qF 'status in ("In Progress", Blocked, Review, Verify)' "$skill" ||
    fail "the sweep must include Verify tickets"
grep -qi 'owner decision' "$skill" || fail "unshipped closes must go to one owner decision"
grep -q 'getJiraIssue' "$skill" || fail "every transition must be re-read"
grep -qF "Report only. No comments, no links, no transitions on \`OPS\`" "$skill" ||
    fail "OPS triage must be report-only"
grep -q 't3_thread_list' "$skill" || fail "rundown must include open T3 threads"
echo "PASS"
