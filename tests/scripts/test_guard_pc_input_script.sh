#!/usr/bin/env bash
# shellcheck disable=SC2016  # the command fixtures are deliberately unexpanded shell syntax
# The hook is fed the JSON Claude Code sends a PreToolUse hook and judged by its exit code and stdout. Script fixtures
# are written to a temp dir that doubles as the session cwd; nothing here reaches another machine.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
hook="$here/home/private_dot_claude/hooks/executable_guard-pc-input.sh"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

[ -x "$hook" ] || fail "guard-pc-input.sh missing or not executable"
head -1 "$hook" | grep -qx '#!/usr/bin/env bash' || fail "hook needs the bash env shebang"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
W="$tmp/work"
mkdir -p "$W/tools"

fixture() {  # name body
    printf '%s\n' "$2" >"$W/$1"
}
click='[D]::SetCursorPos(10,20); [D]::mouse_event(2,0,0,0,0)'
fixture click.ps1 "$click"
fixture shot.ps1 '$g.CopyFromScreen(0,0,0,0,$m.Size)'
fixture notes.md 'The script called SetCursorPos(1,2) and mouse_event(2).'
fixture tools/click.ps1 "$click"
fixture tools/doclick.sh 'scp -q click.ps1 me@pc: && ssh me@pc "powershell -File click.ps1"'
fixture tools/snap.sh 'scp -q ../shot.ps1 me@pc: && ssh me@pc "powershell -File shot.ps1"'
fixture upload.py 'subprocess.run(["scp", "x.ps1", "me@pc:"]); body = "[D]::keybd_event(18,0,0,0)"'
fixture vncapi.py 'from vncdotool import api
c = api.connect("10.0.0.9::5900"); c.mouseMove(1, 2); c.mousePress(1)'
fixture vnclocal.py 'from vncdotool import api
c = api.connect("127.0.0.1::5971"); c.mouseMove(1, 2)'

payload() {  # command [tool name]
    python3 -I -c 'import json,sys; print(json.dumps({"session_id":"s","hook_event_name":"PreToolUse",
        "tool_name":sys.argv[3],"cwd":sys.argv[2],"transcript_path":"/home/x/.claude/projects/p/s.jsonl",
        "tool_input":{"command":sys.argv[1]}}))' "$1" "$W" "${2:-Bash}"
}
run() {  # command [tool name]: sets OUT to the hook stdout; any non-zero exit fails the test
    local rc=0
    OUT="$(payload "$@" | HOME="$tmp" "$hook")" || rc=$?
    [ "$rc" = 0 ] || fail "hook must always exit 0, got $rc for: $1" "$OUT"
}
denies() {  # description command [tool name]
    run "$2" "${3:-Bash}"
    [ -n "$OUT" ] || fail "$1 should be denied: $2"
    printf '%s' "$OUT" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["hookSpecificOutput"]
assert d["hookEventName"] == "PreToolUse", d
assert d["permissionDecision"] == "deny", d
assert d["permissionDecisionReason"].startswith("guard-pc-input: "), d' || fail "$1: bad output" "$OUT"
}
allows() {  # description command [tool name]
    run "$2" "${3:-Bash}"
    [ -z "$OUT" ] || fail "$1 should be allowed: $2" "$OUT"
}

# The 2026-12-31 incident: a script written by a heredoc, copied over and run in the desktop session.
denies "heredoc script sent and run" "cat > act.ps1 <<'E'
Add-Type @'
[DllImport(\"user32.dll\")]public static extern void keybd_event(byte k,byte s,uint f,UIntPtr e);
'@
[Q]::keybd_event(18,0,0,[UIntPtr]::Zero)
E
scp -q act.ps1 \$PC:steps/; ssh \$PC 'powershell -File steps\\runtask.ps1 act.ps1'"
denies "script edited by python then sent" "python3 - <<'E'
s=open('click.ps1').read()
open('click2.ps1','w').write(s)
E
scp -q click2.ps1 me@pc:"
denies "elevated variant" "sed 's/a/b/' x > y; python3 - <<'E'
open('adm.ps1','w').write('[System.Windows.Forms.SendKeys]::SendWait(\"^a\")')
E
scp adm.ps1 me@pc:"

# Each way a script reaches a PC.
denies "scp of a saved script" "scp -q click.ps1 me@pc:"
denies "scp by absolute path" "timeout 20 scp $W/click.ps1 me@pc:"
denies "scp by home path" "scp ~/work/click.ps1 me@pc:"
denies "scp after cd" "cd tools && scp click.ps1 me@pc:"
denies "scp through a variable" 'S=tools; scp "$S/click.ps1" me@pc:'
denies "rsync" "rsync -a click.ps1 me@pc:"
denies "inline over ssh" "ssh me@pc 'powershell -Command \"$click\"'"
denies "heredoc into ssh" "ssh me@pc powershell - <<'E' > out.txt
$click
E"
denies "echo piped into ssh" "echo '$click' | ssh me@pc powershell -"
denies "encoded command" "ssh me@pc powershell -EncodedCommand $(python3 -I -c 'import base64; print(base64.b64encode("[D]::SetCursorPos(1,2)".encode("utf-16-le")).decode())')"
denies "helper script" './tools/doclick.sh "960,908"'
denies "helper script through bash" "bash tools/doclick.sh 1,2"
denies "helper script after cd" "cd tools && ./doclick.sh 1,2"
denies "helper written then run" "cat > go.sh <<'E'
scp click.ps1 me@pc:
E
bash go.sh"
denies "python that uploads" "python3 upload.py"
denies "inline python that uploads" "python3 - <<'E'
subprocess.run(['ssh', 'me@pc', '[D]::mouse_event(2,0,0,0,0)'])
E"
denies "assigning the cursor position" "ssh me@pc '[System.Windows.Forms.Cursor]::Position = \$p'"
denies "pyautogui sent over" "cat > m.py <<'E'
import pyautogui
E
scp m.py me@pc:"
denies "local PowerShell on Windows" "powershell -NoProfile -File click.ps1"
denies "PowerShell tool" "$click" PowerShell
denies "PowerShell tool running a script" ".\\click.ps1; ./click.ps1" PowerShell

# VNC clicks and keys, and dedicated input tools.
denies "vncdo click" "vncdo -s 10.0.0.9::5900 move 10 20 pause 0.4 click 1"
denies "vncdo key by path" "timeout 30 ~/.venv/bin/vncdo -s 10.0.0.9::5900 key enter"
denies "vncdo in a variable" 'V=".venv/bin/vncdo -s 10.0.0.9::5900" && timeout 30 $V move 1 2 click 1'
denies "vncdo in a loop" 'V="vncdo -s 10.0.0.9::5900"; for y in 1 2; do timeout 30 $V move 1 $y; done'
denies "uvx with a password lookup" 'uvx --from vncdotool vncdotool -s 10.0.0.9::5900 -p "$(cat $F)" move 1 2 click 1'
denies "vncdotool API" "python3 vncapi.py"
denies "AutoHotkey" "ssh me@pc hostname; AutoHotkey64.exe go.ahk"
denies "cua-driver" "cua-driver call list_apps"

# Looking, ordinary remote work and text that only names an API.
allows "vncdo capture" "vncdo -s 10.0.0.9::5900 pause 1 capture move.png"
allows "vncdo on the devbox display" 'V="vncdo -s 127.0.0.1::5971"; $V move 1 2 click 1'
allows "vncdotool API on the devbox display" "python3 vnclocal.py"
allows "screenshot script" "scp shot.ps1 me@pc: && ssh me@pc 'powershell -File shot.ps1'"
allows "screenshot helper" "./tools/snap.sh a.png"
allows "remote command" "ssh me@pc 'Get-Process obs64'"
allows "copying a picture" "scp me@pc:desk.png ."
allows "sending notes" "scp notes.md me@pc:"
allows "reading an input script" "cat click.ps1"
allows "grep then ssh" "grep -rn 'SetCursorPos(' . ; ssh me@pc hostname"
allows "searching the PC for a name" "ssh me@pc 'Select-String -Path *.ps1 -Pattern SetCursorPos'"
allows "commit message" "git commit -m 'fix: stop calling SetCursorPos(x) over ssh' && ssh me@pc hostname"
allows "commit heredoc" "git commit -F - <<'E' && ssh me@pc hostname
The script called mouse_event(2) and keybd_event(18).
E"
allows "notes heredoc" "cat > plan.md <<'E'
scp click.ps1, then SendInput(...)
E
ssh me@pc hostname"
allows "writing a script without sending it" "cat > helper.ps1 <<'E'
$click
E"
allows "xdotool on the devbox display" "DISPLAY=:99 xdotool click 1"
allows "missing script" "./nope.sh; scp nope.ps1 me@pc:"
allows "unrelated command" "git status"

# A variable that refers to itself must not loop, and a huge command must not stall the session.
start=$(date +%s)
allows "self-referring variable" 'N=$N; A=$B; B=$A; $N x; $A y; ssh me@pc hostname'
OUT="$(python3 -I -c 'import json; print(json.dumps({"tool_name":"Bash","cwd":"/tmp",
    "tool_input":{"command":"ssh " + "a" * 400000 + " $(" * 20000}}))' | HOME="$tmp" "$hook")"
[ -z "$OUT" ] || fail "a huge command should pass" "$OUT"
[ $(($(date +%s) - start)) -le 5 ] || fail "hook took too long"

# Broken input never stops a command.
for bad in '' 'not json ssh' '{"tool_input":null,"x":"ssh"}' '{"tool_input":{"command":["ssh"]}}'; do
    OUT="$(printf '%s' "$bad" | HOME="$tmp" "$hook")" || fail "hook must exit 0 on: $bad"
    [ -z "$OUT" ] || fail "hook must stay quiet on: $bad" "$OUT"
done

echo "guard-pc-input: ok"
