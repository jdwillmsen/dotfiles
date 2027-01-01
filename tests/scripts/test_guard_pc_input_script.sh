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
fixture copies.py 'subprocess.run(["scp", "click.ps1", "me@pc:"])'
fixture copyshot.py 'subprocess.run(["scp", "shot.ps1", "me@pc:"])'
mkdir -p "$W/looks" "$W/vbs" "$W/docs"
fixture docs/a.md 'text'
fixture vbs/k.vbs 'WshShell.SendKeys "{ENTER}"'
fixture vbs/p.py 'import time, pyautogui'
fixture vbs/c.cs 'Cursor.Position = new Point(1,2);'
fixture looks/db.py 'cursor.position = 5'
fixture vncname.py 'from vncdotool import api
HOST = "127.0.0.1::5971"
c = api.connect(HOST); c.mouseMove(1, 2)'
fixture vncnamepc.py 'from vncdotool import api
HOST = "10.0.0.9::5900"
c = api.connect(HOST); c.mouseMove(1, 2)'
fixture looks/shot.ps1 '$g.CopyFromScreen(0,0,0,0,$m.Size)'
fixture looks/notes.md 'SetCursorPos(1,2)'
fixture commits.sh "git commit -F - <<'E'
SetCursorPos(1,2)
E
ssh me@pc hostname"
fixture pipes.sh "cat <<'E' | ssh me@pc powershell -
[D]::SetCursorPos(1,2)
E"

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
denies "AutoHotkey over ssh" "ssh me@pc 'AutoHotkey64.exe go.ahk'"
denies "AutoHotkey over ssh, unquoted" "ssh -o BatchMode=yes -p 22 me@pc AutoHotkey64.exe go.ahk"
denies "AutoHotkey by full path" "ssh me@pc '& \"C:\Program Files\AutoHotkey\AutoHotkey64.exe\" go.ahk'"
denies "AutoHotkey through Start-Process" "ssh me@pc 'powershell -Command \"Start-Process AutoHotkey64.exe go.ahk\"'"
denies "AutoHotkey through cmd" "ssh me@pc 'cmd /c \"AutoHotkey64.exe go.ahk\"'"
denies "script written by tee" "tee x.ps1 <<'E'
$click
E
scp x.ps1 me@pc:"
denies "AutoHotkey in a heredoc" "ssh me@pc powershell - <<'E'
AutoHotkey64.exe go.ahk
E"
denies "cua-driver over ssh" "ssh me@pc 'cua-driver call click'"
denies "AutoHotkey script sent" "scp go.ahk me@pc:"
for action in sendkey sendkeypress sendmouse setcursor setcursorwin movecursor; do
    denies "nircmd $action" "nircmd.exe $action 1 2"
    denies "nircmd $action over ssh" "ssh me@pc 'nircmd.exe $action 1 2'"
done
denies "vncdo with --server=" "vncdo --server=10.0.0.9::5900 click 1"
denies "vncdo with attached -s" "vncdo -s10.0.0.9::5900 click 1"
denies "vncdotool as a module" "python3 -m vncdotool.command -s 10.0.0.9::5900 click 1"

# Forms of sending that do not name the script directly.
denies "glob" "scp *.ps1 me@pc:"
denies "directory" "scp -r . me@pc:"
denies "directory by rsync" "rsync -a tools/ me@pc:"
denies "loop over scripts" 'for f in shot.ps1 click.ps1; do scp "$f" me@pc:; done'
denies "file piped into ssh" "cat click.ps1 | ssh me@pc powershell -"
denies "file piped across lines" "cat click.ps1 |
  ssh me@pc powershell -"
denies "file redirected into ssh" "ssh me@pc powershell - < click.ps1"
denies "directory piped into ssh" "tar cz tools | ssh me@pc tar xz"
denies "file pasted into ssh" 'ssh me@pc "$(cat click.ps1)"'
denies "variable read from a heredoc" "read -r -d '' P <<'E'
$click
E
ssh me@pc \"\$P\""
denies "copied under another name" "cp click.ps1 a.ps1 && scp a.ps1 me@pc:"
denies "copied into a temporary directory" 'D=$(mktemp -d); cp click.ps1 $D/x.ps1; scp $D/x.ps1 me@pc:'
denies "edited by sed then sent" "sed 's/10/20/' click.ps1 > b.ps1; scp b.ps1 me@pc:"
denies "sftp batch" "sftp me@pc <<'E'
put click.ps1
E"
denies "python that copies an input script" "python3 copies.py"
denies "python -c calling ssh" "python3 -c 'import os; os.system(\"ssh me@pc [D]::SetCursorPos(1,2)\")'"
denies "shell script piping a heredoc" "bash pipes.sh"
denies "apostrophe in a comment" "# don't
scp click.ps1 me@pc:"
denies "escaped apostrophe" "echo it\\'s; scp click.ps1 me@pc:"

denies "VBScript SendKeys statement" "scp vbs/k.vbs me@pc:"
denies "module later in an import list" "scp vbs/p.py me@pc:"
denies "cursor position from C#" "scp vbs/c.cs me@pc:"
denies "vncdotool API with a named PC" "python3 vncnamepc.py"
denies "directory after cd" "cd tools && scp -r . me@pc:"
denies "sending after a subshell changed directory" "(cd docs && ls); scp click.ps1 me@pc:"
denies "sending after a cd that cannot be followed" 'cd "$(git rev-parse --show-toplevel)" && scp click.ps1 me@pc:'
denies "heredoc saved as a script on the PC" "ssh me@pc 'cat > x.ps1' <<'E'
$click
E"
denies "heredoc into a bare remote shell" "ssh me@pc <<'E'
$click
E"
denies "remote heredoc saved as a script" "ssh me@pc \"cat > x.ps1 <<'E'
$click
E\""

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
allows "copying a directory after cd" "cd docs && scp -r . me@pc:"
allows "rsync after cd" "cd docs && rsync -a ./ me@pc:d/"
allows "glob after cd" "cd docs && scp *.ps1 me@pc:"
allows "name missing after cd" "cd docs && scp click.ps1 me@pc:"
allows "directory after a cd inside a substitution" 'cd docs; R=$(cd ../tools && pwd); scp -r . me@pc:'
allows "a lower-case cursor position" "scp looks/db.py me@pc:"
allows "python that edits text" "python3 - <<'E'
p='docs/a.md'; s=open(p).read()
s=s.replace('ssh me@pc', 'do not call SetCursorPos(x), see click.ps1'); open(p,'w').write(s)
E"
allows "notes stored on a remote host" "ssh srv 'cat > notes.md' <<'E'
It called SetCursorPos(1,2).
E"
allows "notes stored by a remote heredoc" "ssh srv \"cat > notes.md <<'E'
It called SetCursorPos(1,2).
E\""
allows "commit message sent to a remote host" "ssh srv 'cd r && git commit -F -' <<'E'
drop SetCursorPos(x)
E"
allows "vncdotool API with a named local display" "python3 vncname.py"
allows "vncdo on the IPv6 loopback" "vncdo -s [::1]::5971 click 1"
allows "nircmd screenshot" "nircmd.exe savescreenshot a.png"
allows "nircmd screenshot over ssh" "ssh me@pc 'nircmd.exe savescreenshot a.png'"
allows "looking for AutoHotkey" "ssh me@pc 'Get-Process AutoHotkey*'"
allows "reading a script beside ssh" "cat click.ps1; ssh me@pc hostname"
allows "deleting a script beside ssh" "rm click.ps1; ssh me@pc hostname"
allows "committing a script beside ssh" "git add click.ps1 && git commit -m x && ssh me@pc hostname"
allows "deleting a script on the PC" "ssh me@pc 'Remove-Item click.ps1'"
allows "fetching a script" "scp me@pc:click.ps1 click.ps1"
allows "directory without input scripts" "scp -r looks me@pc:"
allows "glob without input scripts" "scp looks/*.ps1 me@pc:"
allows "python that copies a screenshot script" "python3 copyshot.py"
allows "commit message from a nested heredoc" "git commit -m \"\$(cat <<'E'
fix: don't call SetCursorPos(x) through 'ssh pc'
E
)\" && ssh me@pc hostname"
allows "PR body from a nested heredoc" "gh pr create --body \"\$(cat <<'E'
It called mouse_event(2) and \`scp click.ps1 me@pc:\`.
E
)\"; ssh me@pc hostname"
allows "script that commits a message" "bash commits.sh"
allows "apostrophe in a comment before a commit" "# don't
git commit -m 'drop SetCursorPos(x); scp click.ps1 me@pc:'"
allows "escaped apostrophe before a commit" "echo it\\'s; git commit -m 'drop SetCursorPos(x); scp click.ps1 me@pc:'"
allows "vncdo with a local --server=" "vncdo --server=127.0.0.1::5971 move 1 2 click 1"
allows "vncdo with a local attached -s" "vncdo -s127.0.0.1::5971 click 1"
allows "vncdo with no server" "vncdo click 1"
allows "vncdo with a local server in a variable" 'H=127.0.0.1::5971; vncdo -s $H click 1'
allows "PowerShell tool reading a script" "Get-Content click.ps1" PowerShell
allows "PowerShell tool staging a script" "git add click.ps1" PowerShell
allows "PowerShell tool searching" "Select-String -Path *.ps1 -Pattern 'SetCursorPos('" PowerShell
allows "running this test" "cd $here && bash tests/scripts/test_guard_pc_input_script.sh"
allows "running the hook" "bash $hook"

# A variable that refers to itself must not loop, and a huge command must not stall the session.
start=$(date +%s)
allows "self-referring variable" 'N=$N; A=$B; B=$A; $N x; $A y; ssh me@pc hostname'
OUT="$(python3 -I -c 'import json; print(json.dumps({"tool_name":"Bash","cwd":"/tmp",
    "tool_input":{"command":"ssh " + "a" * 400000 + " $(" * 20000}}))' | HOME="$tmp" "$hook")"
[ -z "$OUT" ] || fail "a huge command should pass" "$OUT"

generated() {  # python expression for a command
    OUT="$(python3 -I -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[2],
        "tool_input":{"command":eval(sys.argv[1])}}))' "$1" "$W" |
        (ulimit -v 1000000; HOME="$tmp" timeout 3 "$hook"))" || fail "hook failed or took over 3 s on: $1"
    [ -z "$OUT" ] || fail "should be allowed: $1" "$OUT"
}
generated '"cd a\n" * 2000 + "scp " + " ".join(f"f{i}.ps1" for i in range(3000)) + " me@pc:"'
generated '"A=1 " * 15000 + "; ssh me@pc hostname"'
generated '"A=1 " * 125000 + "; ssh me@pc hostname"'
generated '"ssh me@pc hostname " + "<<E " * 15000'
generated '"ssh me@pc hostname " + "<<E" * 20000'
generated '"A=xxxxxxxx\n" + "A=\"$A$A\"\n" * 36 + "ssh me@pc $A"'
generated '"echo x > a.sh\n" + "cat a.sh a.sh > b.sh; cat b.sh b.sh > a.sh\n" * 40 + "ssh me@pc hostname"'
generated '"ssh a|" * 9000 + "ssh a"'
generated '"scp -r looks a:;" * 3500'
generated '"$(" * 20000 + "ssh"'
[ $(($(date +%s) - start)) -le 25 ] || fail "hook took too long"

# Broken input never stops a command.
for bad in '' 'not json ssh' '{"tool_input":null,"x":"ssh"}' '{"tool_input":{"command":["ssh"]}}'; do
    OUT="$(printf '%s' "$bad" | HOME="$tmp" "$hook")" || fail "hook must exit 0 on: $bad"
    [ -z "$OUT" ] || fail "hook must stay quiet on: $bad" "$OUT"
done

echo "guard-pc-input: ok"
