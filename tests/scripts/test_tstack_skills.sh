#!/usr/bin/env bash
# Codex must render the same skill text as Claude Code, and each skill's
# frontmatter must name its directory.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091  # dynamic path resolved at runtime; harness lives at tests/lib.sh
. "$here/tests/lib.sh"
fail() { echo "FAIL: $1"; exit 1; }

cfg="$(chez_init personal)"
dest="$(chez_sandbox)"
skills="babysit-pr modernize takeover catch-up"
targets=()
for s in $skills; do
    [ -f "$here/home/private_dot_claude/skills/$s/SKILL.md" ] || fail "$s: SKILL.md missing"
    [ -f "$here/home/private_dot_codex/skills/$s/SKILL.md.tmpl" ] || fail "$s: Codex template missing"
    mkdir -p "$dest/.claude/skills/$s" "$dest/.codex/skills/$s"
    targets+=("$dest/.claude/skills/$s/SKILL.md" "$dest/.codex/skills/$s/SKILL.md")
done
HOME="$dest" chezmoi apply --source "$CHEZ_SRC" --config "$cfg" \
    --destination "$dest" --force "${targets[@]}"

for s in $skills; do
    cmp -s "$here/home/private_dot_claude/skills/$s/SKILL.md" \
        "$dest/.codex/skills/$s/SKILL.md" ||
        fail "$s: deployed Codex SKILL.md differs from the Claude source"
    if ! python3 - "$dest/.claude/skills/$s/SKILL.md" "$s" <<'PY'
import sys

path, expected = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    text = fh.read()
if not text.startswith("---\n"):
    raise SystemExit(f"{path}: missing frontmatter opener")
end = text.find("\n---\n", 4)
if end == -1:
    raise SystemExit(f"{path}: missing frontmatter closer")
meta = {}
for line in text[4:end].splitlines():
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    key, sep, value = line.partition(":")
    if not sep or not key.strip():
        raise SystemExit(f"{path}: malformed frontmatter line {line!r}")
    meta[key.strip()] = value.strip().strip("\"'")
if meta.get("name") != expected:
    raise SystemExit(f"{path}: frontmatter name does not match {expected}")
if not meta.get("description"):
    raise SystemExit(f"{path}: frontmatter description missing")
PY
    then
        fail "$s: invalid frontmatter"
    fi
done
echo "PASS"
