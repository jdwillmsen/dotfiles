#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091  # dynamic path resolved at runtime; harness lives at tests/lib.sh
. "$repo/tests/lib.sh"
h="$(chez_sandbox)"
chez_apply "$(chez_init personal)" "$h"
for f in .bashrc .zshrc .gitconfig .config/shell/aliases.sh .config/starship.toml .claude/settings.json .claude/mods/skill-trim/.claude-plugin/plugin.json .claude/mods/skill-trim/hooks/register.js .claude/mods/subagent-rows/.claude-plugin/plugin.json .claude/mods/subagent-rows/hooks/register.js; do
    [ -f "$h/$f" ] || { echo "FAIL: missing $f"; exit 1; }
done
echo "SMOKE OK"
