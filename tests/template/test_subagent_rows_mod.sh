#!/usr/bin/env bash
# CI has no claude binary to run the mod's own suite, so the parts that keep
# model-written text from reaching the terminal raw are also checked with node.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mod="$tmp/subagent-rows"
cp -r "$here/home/private_dot_claude/mods/subagent-rows" "$mod"
mv "$mod/dot_claude-plugin" "$mod/.claude-plugin"

if command -v node >/dev/null 2>&1; then
    node --input-type=module -e '
import { pathToFileURL } from "node:url"
const { rowBody, register } = await import(pathToFileURL(process.argv[1]).href)
const plain = (s) => s.replace(/\x1b\[[0-9;]*m/g, "")
const now = 1_800_000_000_000
const agent = { type: "Explore", status: "running", description: "find\x1b]52;c;x\x07 callers", startTime: now - 60_000, tokenCount: 1500, columns: 80 }
const row = plain(rowBody(agent, now))
if (row !== "⟳ Explore  find]52;c;x callers  1k  1m0s") throw new Error("row: " + JSON.stringify(row))
const heard = []
register((event, matcher) => heard.push(event + ":" + matcher.component))
if (heard.join() !== "ui.render:AgentRow") throw new Error("hooks: " + heard)
console.log("PASS")
' "$mod/hooks/register.js"
else
    echo "SKIP: node not installed"
fi

if command -v claude >/dev/null 2>&1 && claude plugin test --help >/dev/null 2>&1; then
    (cd "$mod" && claude plugin test . >"$tmp/plugin-test.log" 2>&1) || { cat "$tmp/plugin-test.log"; echo "FAIL: claude plugin test"; exit 1; }
    tail -n 3 "$tmp/plugin-test.log"
    echo "PASS"
else
    echo "SKIP: claude plugin test unavailable"
fi
