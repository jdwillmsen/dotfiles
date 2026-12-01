#!/usr/bin/env bash
# shellcheck disable=SC2016  # the command fixtures are deliberately unexpanded shell syntax
# The hook is fed the JSON Claude Code sends a PreToolUse Bash hook and judged by its exit code and stdout. Script
# fixtures are written to a temp dir that doubles as the session cwd.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
hook="$here/home/private_dot_claude/hooks/executable_guard-shared-browser.sh"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -x "$hook" ] || fail "guard-shared-browser.sh missing or not executable"
head -1 "$hook" | grep -qx '#!/usr/bin/env bash' || fail "hook needs the bash env shebang"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
W="$tmp/work"
mkdir -p "$W/sub"
cdp="http://127.0.0.1:9222"

cat >"$W/raw.py" <<EOF
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b = p.chromium.connect_over_cdp("$cdp")
    pg = b.contexts[0].pages[-1]
EOF
cat >"$W/sub/slot2.js" <<'EOF'
const b = await chromium.connectOverCDP("ws://localhost:9224/devtools/browser/x");
EOF
cat >"$W/leased.py" <<'EOF'
from agent_browser import page
with sync_playwright() as p:
    pg = page(p)
EOF
cat >"$W/own-lease.py" <<EOF
out = subprocess.run(["agent-browser", "start", url], capture_output=True, text=True).stdout
fallback = "$cdp"
EOF
cat >"$W/rig.py" <<'EOF'
b = p.chromium.connect_over_cdp("http://127.0.0.1:19333")
EOF
cat >"$W/plain.py" <<'EOF'
print("hello")
EOF

run() {  # command: sets OUT to the hook stdout; any non-zero exit fails the test
    local json rc=0
    json="$(python3 -I -c 'import json,sys; print(json.dumps({"session_id":"s","hook_event_name":"PreToolUse",
        "tool_name":"Bash","cwd":sys.argv[2],"tool_input":{"command":sys.argv[1]}}))' "$1" "$W")"
    OUT="$(printf '%s' "$json" | HOME="$tmp" "$hook")" || rc=$?
    [ "$rc" = 0 ] || fail "hook must always exit 0, got $rc for: $1" "$OUT"
}
denies() {  # description command
    run "$2"
    [ -n "$OUT" ] || fail "$1 should be denied: $2"
    printf '%s' "$OUT" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["hookSpecificOutput"]
assert d["hookEventName"] == "PreToolUse", d
assert d["permissionDecision"] == "deny", d
r = d["permissionDecisionReason"]
assert r.startswith("guard-shared-browser: "), r
assert "agent-browser start" in r and "agent-browser py <lease>" in r, r' || fail "$1: bad output" "$OUT"
}
allows() {  # description command
    run "$2"
    [ -z "$OUT" ] || fail "$1 should be allowed: $2" "$OUT"
}

# Raw CDP in the command text.
denies "curl to a CDP endpoint" "curl -s $cdp/json/new?https://example.com"
denies "curl closing a tab" "curl -s $cdp/json/close/ABC"
denies "listing tabs" "curl -s $cdp/json/list"
denies "localhost spelling" 'curl -s http://localhost:9222/json'
denies "isolated slot port" 'curl -s http://127.0.0.1:9223/json/list'
denies "inline python" "python3 -c 'from playwright.sync_api import sync_playwright; sync_playwright().start().chromium.connect_over_cdp(\"$cdp\")'"
denies "heredoc python" "uv run --with playwright python - <<'EOF'
b = p.chromium.connect_over_cdp('$cdp')
EOF"
denies "websocket URL" 'websocat ws://127.0.0.1:9222/devtools/page/ABC'

# Running a script that hardcodes the port and holds no lease.
denies "raw script" "python3 raw.py"
denies "raw script via uv" "uv run -q --with playwright python $W/raw.py"
denies "raw script after cd" "cd sub && node slot2.js"
denies "raw script via home" "python3 ~/work/raw.py"
denies "raw script after a leased one" "agent-browser py L1 leased.py && python3 raw.py"

# Lease-aware use and everything that is not driving the browser.
allows "health check" "curl -s -m3 $cdp/json/version"
allows "agent-browser start" 'agent-browser start https://studio.youtube.com'
allows "agent-browser py with a raw script" "agent-browser py L1 raw.py"
allows "agent-browser py" "agent-browser py L1 $W/leased.py"
allows "leased helper script" "python3 leased.py"
allows "tool taking its own lease" "python3 own-lease.py --lease L1"
allows "rig browser on another port" "python3 rig.py"
allows "plain script" "python3 plain.py"
allows "missing script" "python3 nope.py"
allows "grepping for the port" 'grep -rn 9222 ~/.local/share/agent-browser'
allows "reading a raw script" "cat raw.py"
allows "unrelated command" 'git status'
allows "different port" 'curl -s http://127.0.0.1:8080/json'

echo "guard-shared-browser: ok"
