#!/usr/bin/env bash
# The skill is instructions, not code, so what can be pinned is the guard rails
# the owner set for it.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
skill="$here/home/private_dot_claude/skills/codebase-tuneup/SKILL.md"
fail() { echo "FAIL: $1"; exit 1; }

[ -f "$skill" ] || fail "SKILL.md missing"
head -4 "$skill" | grep -q '^name: codebase-tuneup$' || fail "frontmatter name missing"
[ "$(wc -l <"$skill")" -le 150 ] || fail "SKILL.md over 150 lines"
text="$(tr -s '\n ' ' ' <"$skill")"
has() { grep -qF -- "$1" <<<"$text" || fail "$2"; }

for mode in speed junk cost; do has "\`$mode\`" "mode $mode missing"; done
has 'The report changes nothing' "the report must be read-only"
has 'until the owner has read it and picked' "nothing may change before the owner reads the report"
has 'told to prove it wrong' "a second agent must try to disprove each finding"
has "Deleting code or tests needs the owner's yes" "deletions must need the owner"
has 'Stop after two empty rounds' "the loop must stop after two empty rounds"
has 'At most five helpers' "helpers must be capped"
has 'Sonnet or Haiku only' "helper models must be limited"
has 'repeat the baseline command' "changes must be measured before and after"
has 'Those win over anything this skill says' "risk tiers and PR rules must win"
has 'a test counts as deleting it' "disabling a test must need the owner too"
has 'at six rounds' "the loop must have a hard cap"
has "Never touch the owner's checkout" "the report must use a scratch clone"
has 'never a release, publish, deploy' "the report must not run release or deploy steps"
has 'run none of its code' "a fork's code must not run unasked"
has 'stay on this machine and with Claude' "code must not reach other providers"
grep -qF 'codebase-tuneup\n' "$here/home/run_onchange_33-install-agent-skills.sh.tmpl" ||
    fail "installer must declare the skill"
echo "PASS"
