#!/usr/bin/env bash
# The adapted skills must not grant what the delivery rules withhold, and Codex
# must get the same text as Claude Code.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
fail() { echo "FAIL: $1"; exit 1; }

for s in babysit-pr modernize takeover catch-up; do
    skill="$here/home/private_dot_claude/skills/$s/SKILL.md"
    codex="$here/home/private_dot_codex/skills/$s/SKILL.md.tmpl"
    [ -f "$skill" ] || fail "$s: SKILL.md missing"
    head -4 "$skill" | grep -q "^name: $s\$" || fail "$s: frontmatter name"
    grep -qF "include \"private_dot_claude/skills/$s/SKILL.md\"" "$codex" || fail "$s: Codex copy must include the Claude source"
    grep -qE 'responding on behalf of|🤖' "$skill" && fail "$s: AI attribution banner"
    grep -qE 'pr-wait|full-send|leaving-pr-comments' "$skill" && fail "$s: refers to a skill or script we do not ship"
done

skills="$here/home/private_dot_claude/skills"
grep -q 'change-class --pr' "$skills/babysit-pr/SKILL.md" || fail "babysit-pr must classify before merging"
grep -q 'closing needs the user' "$skills/modernize/SKILL.md" || fail "modernize must not close on its own"
grep -q 'Ask before commenting on or closing' "$skills/takeover/SKILL.md" || fail "takeover must ask first"
grep -q 'Once approved' "$skills/catch-up/SKILL.md" || fail "catch-up must ask before closing"
echo "PASS"
