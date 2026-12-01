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

fixture() {  # name body
    printf '%s\n' "$2" >"$W/$1"
}
fixture raw.py "from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b = p.chromium.connect_over_cdp(\"$cdp\")
    pg = b.contexts[0].pages[-1]"
fixture sub/slot2.js 'const b = await chromium.connectOverCDP("ws://localhost:9224/devtools/browser/x");'
fixture leased.py 'from agent_browser import page
with sync_playwright() as p:
    pg = page(p)'
fixture own-lease.py "out = subprocess.run([\"agent-browser\", \"start\", url], capture_output=True, text=True).stdout
fallback = \"$cdp\""
fixture rig.py 'b = p.chromium.connect_over_cdp("http://127.0.0.1:19333")'
fixture plain.py 'print("hello")'
fixture comment.py "# TODO: switch to agent_browser later; see agent-browser start
b = p.chromium.connect_over_cdp(\"$cdp\")"
fixture health.py "b = p.chromium.connect_over_cdp(\"$cdp/json/version\")"
fixture rawx "#!/usr/bin/env python3
b = p.chromium.connect_over_cdp(\"$cdp\")"
chmod +x "$W/rawx"
cp "$W/raw.py" "$W/rawnoext"
fixture test_x.py "def test_x(): connect_over_cdp(\"$cdp\")"
fixture lease.sh '#!/usr/bin/env bash
out="$(agent-browser start about:blank)"
curl -s http://127.0.0.1:9222/json/version'

fixture badcurl.sh "curl -s $cdp/json/list"
mkdir -p "$W/bin"
cp "$W/rawx" "$W/bin/badexe"
fixture list.json "[{\"webSocketDebuggerUrl\": \"ws://127.0.0.1:9222/devtools/page/A\"}]"
fixture doc.md "Agents ran curl $cdp/json/list"

run() {  # command: sets OUT to the hook stdout; any non-zero exit fails the test
    local json rc=0
    json="$(python3 -I -c 'import json,sys; print(json.dumps({"session_id":"s","hook_event_name":"PreToolUse",
        "tool_name":"Bash","cwd":sys.argv[2],"transcript_path":"/home/x/.claude/projects/p/s.jsonl",
        "tool_input":{"command":sys.argv[1]}}))' "$1" "$W")"
    OUT="$(printf '%s' "$json" | env -u AGENT_BROWSER_CDP_PORT -u AGENT_BROWSER_MAX_SLOTS HOME="$tmp" "$hook")" || rc=$?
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

# Network tools pointed at a CDP port.
denies "curl to a CDP endpoint" "curl -s $cdp/json/new?https://example.com"
denies "curl closing a tab" "curl -s $cdp/json/close/ABC"
denies "listing tabs" "curl -s $cdp/json/list"
denies "localhost spelling" 'curl -s http://localhost:9222/json'
denies "isolated slot port" 'curl -s http://127.0.0.1:9223/json/list'
denies "scheme-less curl" 'curl 127.0.0.1:9222/json/list'
denies "upper-case host" 'curl http://LOCALHOST:9222/json/list'
denies "short loopback" 'curl http://127.1:9222/json/list'
denies "other loopback" 'curl http://127.0.0.2:9222/json/list'
denies "wrapped in timeout" "timeout 30 curl -s $cdp/json/list"
denies "websocket URL" 'websocat ws://127.0.0.1:9222/devtools/page/ABC'
denies "leased command then raw curl" "agent-browser start x; curl -s $cdp/json/list"

# Inline code fed to a runner.
denies "inline python" "python3 -c 'from playwright.sync_api import sync_playwright; sync_playwright().start().chromium.connect_over_cdp(\"$cdp\")'"
denies "heredoc python" "uv run --with playwright python - <<'EOF'
b = p.chromium.connect_over_cdp('$cdp')
EOF"
denies "node -e" "node -e 'chromium.connectOverCDP(\"$cdp\")'"

# Running a script that holds the URL and no lease, however it is launched.
denies "raw script" "python3 raw.py"
denies "raw script via uv" "uv run -q --with playwright python $W/raw.py"
denies "raw script after cd" "cd sub && node slot2.js"
denies "raw script via home" "python3 ~/work/raw.py"
denies "raw script after a leased one" "agent-browser py L1 leased.py && python3 raw.py"
denies "comment is not a lease" "python3 comment.py"
denies "health URL in a script" "python3 health.py"
denies "timeout wrapper" "timeout 30 python3 raw.py"
denies "nice wrapper" "nice -n 5 python3 raw.py"
denies "sudo wrapper" "sudo python3 raw.py"
denies "bash -c" 'bash -c "python3 raw.py"'
denies "PWD path" 'python3 $PWD/raw.py'
denies "direct executable" "./rawx"
denies "script without extension" "python3 rawnoext"
denies "pytest" "pytest test_x.py"
denies "piped into python" "cat raw.py | python3 -"
denies "bash runs a script" "bash badcurl.sh"
denies "sh runs a script" "sh badcurl.sh"
denies "executable in a subdir" "bin/badexe"
denies "executable by absolute path" "$W/bin/badexe"
denies "bash -lc" "bash -lc 'python3 raw.py'"
denies "sh -ec" "sh -ec 'curl $cdp/json'"
denies "env -i flag" "env -i python3 raw.py"
denies "sudo -i flag" "sudo -i python3 raw.py"
denies "echo piped into python" "echo 'connect_over_cdp(\"$cdp\")' | python3"
denies "echo piped into bash" "echo 'curl $cdp/json/list' | bash"
denies "heredoc written then run" "cat > made.py <<'X' && python3 made.py
connect_over_cdp('$cdp')
X"
denies "cat heredoc piped into python" "cat <<'X' | python3 -
connect_over_cdp('$cdp')
X"
denies "nc host and port" 'nc localhost 9222'
denies "ruby -e" "ruby -e 'Net::HTTP.get(URI(\"$cdp/json\"))'"
denies "deno eval" "deno eval 'fetch(\"$cdp/json\")'"
denies "here-string into python" "python3 <<< 'connect_over_cdp(\"$cdp\")'"

# Lease-aware use, other browsers, and text that only mentions the URL.
allows "health check" "curl -s -m3 $cdp/json/version"
allows "agent-browser start" 'agent-browser start https://studio.youtube.com'
allows "agent-browser py with a raw script" "agent-browser py L1 raw.py"
allows "agent-browser py" "agent-browser py L1 $W/leased.py"
allows "leased helper script" "python3 leased.py"
allows "tool taking its own lease" "python3 own-lease.py --lease L1"
allows "shell script taking a lease" "bash lease.sh"
allows "rig browser on another port" "python3 rig.py"
allows "plain script" "python3 plain.py"
allows "missing script" "python3 nope.py"
allows "grepping for the port" 'grep -rn 9222 ~/.local/share/agent-browser'
allows "grep for a URL" 'grep -rn "http://127.0.0.1:9222/json/list" ~/.local/share/agent-browser'
allows "reading a raw script" "cat raw.py"
allows "sed on docs" "sed -i 's#http://127.0.0.1:9222/json#X#' docs/agent-browser.md"
allows "echo to notes" 'echo "ws://127.0.0.1:9222/devtools/browser" >> notes.txt'
allows "commit message" 'git commit -m "fix: stop using http://127.0.0.1:9222/json/list directly"'
allows "PR body" 'gh pr create --body "Agents curled http://127.0.0.1:9222/json/new"'
allows "PR body heredoc" "gh pr edit 210 --body-file - <<'EOF'
Agents ran curl http://localhost:9222/json/list
EOF"
allows "heredoc to a file" "cat > test.sh <<'EOF'
curl -s http://127.0.0.1:9222/json/list
EOF"
allows "echo piped as data" "echo '{\"u\":\"ws://127.0.0.1:9222/devtools/page/A\"}' | python3 -m json.tool"
allows "cat piped to a script as data" "cat list.json | python3 plain.py"
denies "after a subshell" "(echo ready); python3 raw.py"
denies "rtk proxy" "rtk proxy python3 raw.py"
denies "pytest module" "python3 -m pytest test_x.py"
allows "py_compile reads, not runs" "python3 -m py_compile raw.py"
denies "comment line then a raw script" "# inspect browser
python3 raw.py"
denies "heredoc into uv run python" "uv run --with playwright python <<'X'
connect_over_cdp('$cdp')
X"
denies "cat heredoc into uv run python" "cat <<'X' | uv run python
connect_over_cdp('$cdp')
X"
denies "echo into uv run python3" "echo 'connect_over_cdp(\"$cdp\")' | uv run python3"
denies "python -X with a heredoc" "python3 -X dev <<'X'
connect_over_cdp('$cdp')
X"
denies "unclosed quote without a dash" "python3 <<'X' \"
connect_over_cdp('$cdp')
X"
denies "unclosed quote keeps heredoc checks" "python3 - <<'X' \"
connect_over_cdp('$cdp')
X"
allows "markdownlint on a doc" "npx markdownlint-cli2 doc.md"
allows "pre-commit on a doc" "uv run pre-commit run --files doc.md"
allows "json.tool on saved output" "python3 -m json.tool list.json"
allows "commit heredoc then tests" "git commit -F - <<'X' && uv run pytest
Agents ran curl $cdp/json
X"
allows "heredoc to file then a script" "cat > notes.sh <<'X'; bash plain.py
curl $cdp/json/list
X"
allows "jira comment" 'jira comment "see http://127.0.0.1:9222/json"'
allows "unrelated command" 'git status'
allows "different port" 'curl -s http://127.0.0.1:8080/json'

# A huge single-line command must not stall the hook.
start=$(date +%s)
OUT="$(python3 -I -c 'import json; print(json.dumps({"tool_name":"Bash","cwd":"/tmp",
    "tool_input":{"command":"curl " + "a" * 1500000}}))' | HOME="$tmp" "$hook")"
[ -z "$OUT" ] || fail "a huge command should pass" "$OUT"
[ $(($(date +%s) - start)) -le 3 ] || fail "hook took too long on a 1.5 MB command"

echo "guard-shared-browser: ok"
