#!/usr/bin/env bash
# PreToolUse hook on Bash and PowerShell: blocks scripted mouse and keyboard input on the owner's PCs. Such a script
# takes the real pointer with nothing on screen to say so, and one that stopped halfway left Alt held down, so the
# owner could not type.
#
# Denied:
#   - sending or running (ssh, scp, sftp, rsync, powershell) a script that calls a raw input API: in the command, in a
#     heredoc, or in a local script file the command names;
#   - a local script that does the sending itself;
#   - vncdo with a pointer or key action, AutoHotkey, nircmd and cua-driver.
# Screenshots, file copies, ordinary remote commands and text that only mentions an API (commit messages, grep, docs)
# pass. xdotool passes too: it drives the devbox's own virtual display.
#
# It reads command text and local files, so a script already on the PC is missed. It stops cooperating agents that
# forgot the rule, not a determined process. Any fault exits 0 with no output, so a broken hook never stops a command.
set -u
trap 'exit 0' ERR

IFS= read -r -d '' input || true

# Runs before every shell call, so most commands leave here without starting Python.
case "$input" in
    *ssh* | *scp* | *sftp* | *rsync* | *vncdo* | *owershell* | *OWERSHELL* | *pwsh* | *PowerShell* | *.sh* | *.py* | \
        *utohotkey* | *utoHotkey* | *nircmd* | *cua-driver*) ;;
    *) exit 0 ;;
esac

PY=python3
"$PY" -c "" >/dev/null 2>&1 || PY=python
# shellcheck disable=SC2016  # the single-quoted block is python source, not shell
printf '%s' "$input" | "$PY" -I -c '
import base64, json, os, re, sys

# Call, declaration and import forms only, so searching for a name is not taken for using it.
INPUT = re.compile(r"\b(SetCursorPos|mouse_event|keybd_event|SendInput)\s*\(|\b(SendKeys)\]?\s*::\s*Send"
                   r"|\.(SendKeys)\s*\(|\b(Cursor\]?\s*::\s*Position)\s*=(?!=)"
                   r"|\b(?:import|from)\s+(pyautogui|pynput)\b", re.IGNORECASE)
VNC_API = re.compile(r"\.(?:mouseMove|mousePress|mouseDown|mouseUp|mouseDrag|keyPress|keyDown|keyUp)\s*\(")
VNC_ACTIONS = {"move", "mousemove", "click", "mousedown", "mouseup", "drag", "key", "keydown", "keyup", "type",
               "typefile"}
VNC = {"vncdo", "vncdotool"}
TOOLS = re.compile(r"^(?:autohotkey\w*|nircmdc?|cua-driver)(?:\.exe)?$", re.IGNORECASE)
SENDERS = re.compile(r"^(?:ssh|scp|sftp|rsync|sshpass|powershell|pwsh)(?:\.exe)?$", re.IGNORECASE)
SHELLS = {"bash", "sh", "zsh", "dash", "source", "."}
RUNNER = re.compile(r"^(?:python[0-9.]*|py|uv|uvx|pipx)$")
TEXT_TOOLS = {"git", "gh", "jira", "grep", "rg", "egrep", "echo", "printf", "sed", "awk"}
KEYWORDS = {"then", "do", "else", "if", "elif", "while", "until", "!"}
WRAPPERS = {"timeout", "nohup", "time", "sudo", "env", "exec", "command", "nice", "setsid", "stdbuf", "xvfb-run"}
ASSIGN = re.compile(r"^\w+=")
LOCAL = re.compile(r"^(?:127\.|localhost|::?\d)")
LOCAL_API = re.compile(r"connect\(\s*[\"\x27](?:127\.|localhost|:)")
SPAWN = re.compile(r"[\"\x27](?:ssh|scp|sftp|rsync|powershell(?:\.exe)?|pwsh)[\"\x27 ]", re.IGNORECASE)
SCRIPT = re.compile(r"\.(?:ps1|psm1|py|cs|ahk|vbs|js|bat|cmd|sh)$", re.IGNORECASE)
BASE64 = re.compile(r"^[A-Za-z0-9+/]{24,}$")  # padding is lost when the text is split on =
HEREDOC = re.compile(r"(?<!<)<<(?!<)(-?)\s*([\"\x27]?)([A-Za-z_][A-Za-z0-9_]*)\2")
QUOTED = re.compile(r"\x27([^\x27]*)\x27|\"((?:[^\"\\]|\\.)*)\"", re.DOTALL)
SEPARATOR = re.compile(r"[\n;&|(){}`]+")
DOCUMENT = re.compile(r"\.(?:md|txt)$")
MAX_READ = 1024 * 1024
MAX_COMMAND = 512 * 1024


def used(text):
    m = INPUT.search(text)
    return next(g for g in m.groups() if g) if m else None


def read_file(path):
    try:
        if os.path.isfile(path) and os.path.getsize(path) <= MAX_READ:
            with open(path, encoding="utf-8", errors="replace") as f:
                return f.read()
    except (OSError, ValueError):
        pass
    return ""


def split_heredocs(command):
    """Returns (shell text without heredoc bodies, [(owning line, body)])."""
    lines, shell, bodies, i = command.split("\n"), [], [], 0
    while i < len(lines):
        line = lines[i]
        shell.append(line)
        i += 1
        for m in HEREDOC.finditer(line):
            body = []
            while i < len(lines):
                cand = lines[i].lstrip("\t") if m.group(1) else lines[i]
                i += 1
                if cand == m.group(3):
                    break
                body.append(lines[i - 1])
            bodies.append((line, "\n".join(body)))
    return "\n".join(shell), bodies


def unquoted(shell):
    """Keeps a quoted single word, a substitution and the argument of `sh -c`; blanks other quoted text as prose."""
    inner = []

    def word(m):
        text = m.group(1) if m.group(1) is not None else m.group(2)
        if not re.search(r"[\s;&|(){}`]", text):
            return text
        if re.search(r"\b(?:ba|z|da)?sh\s+-\w*c\s*$", shell[max(0, m.start() - 24):m.start()]):
            return "\n" + text + "\n"
        # Judged on its own at the end, so the command around it stays in one piece.
        inner.extend(re.findall(r"\$\(([^()]*)\)", text))
        return "Q"
    return "\n".join([QUOTED.sub(word, shell)] + inner)


def name(token):
    return re.split(r"[/\\]", token)[-1]


class Guard:
    def __init__(self, home, cwd):
        # written: files a heredoc in this same command writes, so running or sending them later in it is judged too.
        self.home, self.written, self.vars = home, {}, {"HOME": home, "PWD": cwd}

    def expand(self, text):
        return re.sub(r"\$(?:\{(\w+)[^}]*\}|(\w+))",
                      lambda m: self.vars.get(m.group(1) or m.group(2), m.group(0)), text)

    def paths(self, token, dirs):
        token = self.expand(token)
        if token == "~" or token.startswith("~/"):
            token = self.home + token[1:]
        return [os.path.normpath(os.path.join(d, token)) for d in dirs]

    def read(self, token, dirs):
        for path in self.paths(token, dirs):
            text = self.written.get(path) or read_file(path)
            if text:
                return path, text
        return None, ""

    def commands(self, code):
        """Yields each simple command as tokens, without assignments, keywords and wrappers such as timeout."""
        for piece in SEPARATOR.split(code):
            tokens = piece.split()
            wrapped = expanded = False
            while tokens:
                head = tokens[0]
                if ASSIGN.match(head) or head in KEYWORDS or (wrapped and re.match(r"^-|^\d", head)):
                    tokens = tokens[1:]
                elif name(head) in WRAPPERS:
                    tokens, wrapped = tokens[1:], True
                elif head.startswith("$") and not expanded:
                    # Once only: a variable may refer to itself.
                    tokens, expanded = self.expand(head).split() + tokens[1:], True
                else:
                    break
            if tokens:
                yield tokens

    def check(self, command, dirs, sending=False, depth=0):
        shell, bodies = split_heredocs(command)
        for m in re.finditer(r"(?:^|[\s;&|(])(\w+)=(?:\"((?:[^\"\\]|\\.)*)\"|\x27([^\x27]*)\x27|([^\s;&|]*))", shell):
            self.vars[m.group(1)] = self.expand(next(g for g in m.groups()[1:] if g is not None))
        commands = list(self.commands(unquoted(shell)))
        for tokens in commands:
            if tokens[0] == "cd" and len(tokens) > 1:
                dirs = self.paths(tokens[1], dirs[:1]) + dirs
        loose = []
        for owner, body in bodies:
            owners = list(self.commands(unquoted(owner.split("<<")[0])))
            reader = name(owners[-1][0]) if owners else ""
            m = re.search(r">>?\s*[\"\x27]?([^\s;&|<>\"\x27]+)", owner)
            target = m.group(1) if m and reader == "cat" else None
            if reader == "tee":
                target = next((t for t in owners[-1][1:] if not t.startswith("-")), None)
            if target:
                self.written[self.paths(target, dirs)[0]] = body
            # A commit message, a PR body or notes written to a document are text, not a script.
            if reader not in TEXT_TOOLS and not (target and DOCUMENT.search(target)):
                loose.append((bool(target), body))

        for tokens in commands:
            head = name(tokens[0])
            if TOOLS.match(head):
                return f"{head} sends mouse or keyboard input"
            if head in VNC or RUNNER.match(head):
                at = max((i for i, t in enumerate(tokens) if name(t) in VNC), default=None)
                if at is not None:
                    args = tokens[at + 1:]
                    host = next((args[i + 1] for i, a in enumerate(args[:-1]) if a in ("-s", "--server")), "")
                    if VNC_ACTIONS & set(args) and not LOCAL.match(host):
                        return "vncdo moves the pointer or presses keys"
            sending = sending or bool(SENDERS.match(head))
        for written, body in loose:
            if written:
                continue
            if "vncdotool" in body and VNC_API.search(body) and not LOCAL_API.search(body):
                return "a vncdotool script moves the pointer or presses keys"
            if SPAWN.search(body) and used(body):
                return f"inline code sends a script that calls {used(body)}"
        if sending:
            why = self.sent(shell, [body for _, body in loose], dirs)
            if why:
                return why
        if depth < 2:
            for tokens in commands:
                head = name(tokens[0])
                args = tokens[1:] if head in SHELLS or RUNNER.match(head) else tokens[:1]
                for token in [t for t in args if t.endswith((".sh", ".py"))][:1]:
                    path, text = self.read(token, dirs)
                    why = self.script(path, text, dirs, depth) if text else None
                    if why:
                        return f"{name(path)}: {why}"
        return None

    def sent(self, shell, bodies, dirs):
        """Judges everything a command that reaches a PC could be carrying."""
        for piece in re.split(r"\n|;|&&|\|\|", shell):
            if used(piece):
                found = list(self.commands(unquoted(piece)))
                # `echo ... | ssh` sends its text; `grep SendInput( file` does not.
                if not found or name(found[0][0]) not in TEXT_TOOLS or any(SENDERS.match(name(t[0])) for t in found):
                    return f"the command calls {used(piece)}"
        for body in bodies:
            if used(body):
                return f"the script it sends calls {used(body)}"
        for token in set(re.split(r"[\s\x27\"`;&|<>(),=]+", "\n".join([shell] + bodies))):
            if SCRIPT.search(token):
                path, text = self.read(token, dirs)
                if used(text):
                    return f"{name(path)} calls {used(text)}"
            elif BASE64.match(token):
                try:
                    text = base64.b64decode(token + "=" * (-len(token) % 4)).decode("utf-16-le", "replace")
                except ValueError:
                    continue
                if used(text):
                    return f"the encoded command calls {used(text)}"
        return None

    def script(self, path, text, dirs, depth):
        if path.endswith(".sh"):
            return self.check(text, [dirs[0], os.path.dirname(path)], depth=depth + 1)
        if SPAWN.search(text) and used(text):
            return f"it sends a script that calls {used(text)}"
        if "vncdotool" in text and VNC_API.search(text) and not LOCAL_API.search(text):
            return "it moves the pointer or presses keys over VNC"
        return None


def main():
    data = json.loads(sys.stdin.read())
    command = (data.get("tool_input") or {}).get("command") or ""
    if len(command) > MAX_COMMAND:
        return
    cwd = data.get("cwd") or os.getcwd()
    why = Guard(os.environ.get("HOME", ""), cwd).check(command, [cwd], sending=data.get("tool_name") == "PowerShell")
    if why:
        msg = (f"guard-pc-input: {why}. Scripted input takes the owner\x27s real mouse and keyboard with no notice on "
               "screen, and has left a key held down before. Use the app\x27s own API (OBS WebSocket), a file or a "
               "command over SSH, or the devbox browser. If only a click will do, tell the owner which one and let "
               "them do it. Taking a screenshot is fine. Do not work around this guard.")
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                 "permissionDecisionReason": msg}}))


try:
    main()
except Exception:
    pass
' || true
exit 0
