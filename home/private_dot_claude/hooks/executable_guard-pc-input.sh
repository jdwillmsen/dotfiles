#!/usr/bin/env bash
# PreToolUse hook on Bash and PowerShell: blocks scripted mouse and keyboard input on the owner's PCs. Such a script
# takes the real pointer with nothing on screen to say so, and one that stopped halfway left Alt held down, so the
# owner could not type.
#
# Denied:
#   - sending or running (ssh, scp, sftp, rsync, powershell) a script that calls a raw input API: in the command, in
#     what is piped or redirected into it, or in a local file, glob or directory it copies or runs;
#   - a local script that does the sending itself;
#   - vncdo with a pointer or key action on another machine, AutoHotkey, cua-driver, and the input actions of nircmd,
#     here or over ssh.
# Screenshots, file copies, ordinary remote commands and text that only mentions an API (commit messages, grep, docs)
# pass. xdotool passes too: it drives the devbox's own virtual display.
#
# It covers input sent from the devbox to a PC. Claude Code running on a PC itself, through Git Bash, is mostly not
# covered. It reads command text and local files, so a script already on the PC is missed. It stops cooperating agents
# that forgot the rule, not a determined process. Any fault, and any command past the size limits, exits 0 with no
# output, so a broken hook never stops a command.
set -u
trap 'exit 0' ERR

IFS= read -r -d '' input || true

# Runs before every shell call, so most commands leave here without starting Python.
shopt -s nocasematch
case "$input" in
    *ssh* | *scp* | *sftp* | *rsync* | *vncdo* | *powershell* | *pwsh* | *.sh* | *.py* | *autohotkey* | *nircmd* | \
        *cua-driver*) ;;
    *) exit 0 ;;
esac

PY=python3
"$PY" -c "" >/dev/null 2>&1 || PY=python
# shellcheck disable=SC2016  # the single-quoted block is python source, not shell
printf '%s' "$input" | "$PY" -I -c '
import base64, fnmatch, functools, itertools, json, os, re, sys

# Call, declaration and import forms only, so searching for a name is not taken for using it.
INPUT = re.compile(r"\b(SetCursorPos|mouse_event|keybd_event|SendInput)\s*\(|\b(SendKeys)\]?\s*::\s*Send"
                   r"|\.(SendKeys)(?:\s*\(|\s+[\"\x27])"
                   r"|\b(Cursor\]?\s*::\s*Position|(?-i:Cursor\.Position))\s*=(?!=)"
                   r"|\b(?:import|from)\s+(?:[\w.]+(?:\s+as\s+\w+)?\s*,\s*){0,20}(pyautogui|pynput)\b", re.IGNORECASE)
VNC_API = re.compile(r"\.(?:mouseMove|mousePress|mouseDown|mouseUp|mouseDrag|keyPress|keyDown|keyUp)\s*\(")
VNC_ACTIONS = {"move", "mousemove", "click", "mousedown", "mouseup", "drag", "key", "keydown", "keyup", "type",
               "typefile"}
VNC = {"vncdo", "vncdotool", "vncdotool.command"}
LOCAL = re.compile(r"^(?:127\.|localhost|::?\d|\[::1\])")
CONNECT = re.compile(r"\bconnect\(\s*(?:[\"\x27]([^\"\x27]*)|(\w+))")
STRING_ASSIGN = re.compile(r"\b(\w+)\s*=\s*[\"\x27]([^\"\x27]*)")
TOOLS = re.compile(r"^(?:autohotkey\w*|cua-driver)$")
NIRCMD_ACTIONS = {"sendkey", "sendkeypress", "sendmouse", "setcursor", "setcursorwin", "movecursor"}
SHELLS = {"bash", "sh", "zsh", "dash", "source", "."}
POWERSHELL = {"powershell", "pwsh"}
COPIERS = {"scp", "rsync", "sftp"}
RUNNER = re.compile(r"^(?:python[0-9.]*|py|uv|uvx|pipx)$")
LAUNCHERS = {"start-process", "start", "saps", "new-scheduledtaskaction", "cmd"}
SEARCH = {"grep", "rg", "egrep", "fgrep", "findstr", "select-string", "sls"}
ECHO = {"echo", "printf", "write-output", "write-host"}
TEXT_TOOLS = SEARCH | ECHO | {"git", "gh", "jira", "sed", "awk"}
NAMES_ONLY = ECHO | {"ls", "find", "git"}
KEYWORDS = {"then", "do", "else", "if", "elif", "while", "until", "!", "{", "}", "export", "local", "readonly"}
WRAPPERS = {"timeout", "nohup", "time", "sudo", "env", "exec", "command", "nice", "setsid", "stdbuf", "xvfb-run",
            "xargs"}
ASSIGN = re.compile(r"^(\w+)=")
SENDER_TEXT = re.compile(r"[\"\x27](?:ssh|scp|sftp|rsync|powershell(?:\.exe)?|pwsh)[\"\x27 ]", re.IGNORECASE)
SPAWN = re.compile(r"\b(?:subprocess|Popen|create_subprocess_\w+|os\.(?:system|popen|exec|spawn|posix_spawn))")
SCRIPT = re.compile(r"[^/\\]\.(?:ps1|psm1|py|cs|ahk|vbs|js|bat|cmd|sh)$", re.IGNORECASE)
# A copied directory is often a whole repository, so only what Windows would run is read there.
TREE_SCRIPT = re.compile(r"\.(?:ps1|psm1|py|cs|ahk|vbs|bat|cmd)$", re.IGNORECASE)
BASE64 = re.compile(r"^[A-Za-z0-9+/]{24,}={0,2}$")
REMOTE = re.compile(r"^[^/\\]{2,}:")
FILE_SUBST = re.compile(r"\$\((?:\s*(?:cat|base64|iconv)\s|<)([^()]*)\)")
SSH_VALUE_FLAG = re.compile(r"^-[bcDEeFIiJLlmOopQRSWw]$")

PLAIN = re.compile(r"[^\s\\\x27\"`$;&|()<>#]+")
PS_PLAIN = re.compile(r"[^\s\x27\"`;&|{}<>#]+")
QUOTED_PLAIN = re.compile(r"[^\"\\$`]+")
PS_QUOTED_PLAIN = re.compile(r"[^\"`]+")
VAR = re.compile(r"\$(?:\{(\w+)[^}\n]*\}|(\w+))")
ARITHMETIC = re.compile(r"\$\(\([^()]*(?:\([^()]*\)[^()]*)*\)\)")
ANSI_QUOTED = re.compile(r"\$\x27((?:[^\x27\\]|\\.)*)\x27", re.DOTALL)
REDIRECT = re.compile(r"&>>?|>>?[|&]?|<&|<")
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:([\"\x27\\])([^\s\"\x27]+)[\"\x27]?|([^\s;&|<>()\"\x27]+))")

MAX_COMMAND = 64 * 1024
MAX_READ = 256 * 1024
MAX_PARSED = 512 * 1024    # characters, over the command and every script it leads to
MAX_EXPANDED = 256 * 1024  # characters, over all variables
MAX_LOOKUPS = 5000         # paths tried and directory entries seen
MAX_FILES = 40
MAX_UPSTREAM = 10
MAX_DEPTH = 4


@functools.lru_cache(maxsize=256)
def used(text):
    m = INPUT.search(text)
    return next(g for g in m.groups() if g) if m else None


def first(reasons):
    return next((r for r in reasons if r), None)


def name(token):
    return re.split(r"[/\\]", token)[-1]


def program(token):
    return re.sub(r"\.exe$", "", name(token).lower().lstrip("(&"))


def after(args, flag):
    return next((args[i + 1:] for i, a in enumerate(args) if re.match(flag, a, re.IGNORECASE)), None)


def join(texts):
    parts, size = [], 0
    for text in texts:
        parts.append(text)
        size += len(text)
        if size > MAX_COMMAND:
            break
    return "\n".join(parts)[:MAX_COMMAND]


class Command:
    def __init__(self, source=None):
        # dirs: where its relative paths may point; more than one only when a script may have changed directory.
        # stdin: heredocs and here-strings. files: `< file`. out: `> file`. source: the command piped into this one.
        self.words, self.raw, self.stdin, self.files, self.out = [], "", [], [], None
        self.source, self.dirs, self.head, self.args = source, [], "", []


class Lexer:
    """Splits shell text into simple commands; one inside $(...) is listed too, and stays in the text of its owner."""

    def __init__(self, guard, text, dirs, ps):
        self.guard, self.s, self.dirs, self.ps, self.pending, self.found = guard, text, dirs, ps, [], []

    def run(self):
        self.block(0, False)
        return self.found

    def block(self, i, nested):
        s, ps, plain = self.s, self.ps, PS_PLAIN if self.ps else PLAIN
        cur, prev, start, word, target, opened, subshells = Command(), None, i, None, None, 0, [self.dirs]

        def add(text):
            nonlocal word
            word = word or []
            word.append(text)

        def end_word():
            nonlocal word, target
            if word is None:
                return
            text, word = "".join(word), None
            if target is None:
                cur.words.append(text)
            elif target == "out":
                cur.out = text
            elif target != "skip":
                getattr(cur, target).append(text)
            target = None

        def end_command(piped=False):
            nonlocal cur, prev, start
            end_word()
            if cur.words or piped:
                cur.raw = s[start:i]
                if self.guard.strip(cur, ps):
                    cur.dirs = self.dirs
                    self.found.append(cur)
                    prev = cur
                    if cur.head in ("cd", "pushd", "set-location"):
                        entered = next(filter(os.path.isdir, self.guard.paths(cur.words[-1], self.dirs)), None)
                        self.dirs = [entered] if entered else self.dirs
                cur = Command(prev if piped else None)
            start = i

        while i < len(s):
            m = plain.match(s, i)
            if m:
                add(m.group())
                i = m.end()
                continue
            ch, pair = s[i], s[i:i + 2]
            if ch == "\n":
                end_command()
                i = start = self.heredocs(i + 1)
            elif ch.isspace():
                end_word()
                i += 1
            elif ch == "\\" or (ch == "`" and ps):
                if pair[1:] != "\n":
                    add(pair[1:])
                i += 2
            elif ch in "\"\x27":
                text, i = self.quoted(i, here=ps and word is not None and word[-1].endswith("@"))
                add(text)
            elif ch in "$`" or (pair in ("<(", ">(") and not ps):
                text, i = self.dollar(i)
                # An unquoted variable splits into words; a command substitution is kept whole.
                if text.split() != [text] and "$(" not in text and ch == "$" and target is None \
                        and not (word and ASSIGN.match(word[0])):
                    for piece in re.split(r"(\s+)", text):
                        if piece.isspace():
                            end_word()
                        elif piece:
                            add(piece)
                else:
                    add(text)
            elif ch == "#":
                if word is None:
                    newline = s.find("\n", i)
                    i = len(s) if newline < 0 else newline
                else:
                    add(ch)
                    i += 1
            elif ps and ch == "<" and not HEREDOC.match(s, i):
                add(ch)
                i += 1
            elif s.startswith("<<<", i):
                end_word()
                target = "stdin"
                i += 3
            elif pair == "<<":
                end_word()
                m = HEREDOC.match(s, i)
                if m:
                    self.pending.append((cur, m.group(1), m.group(3) or m.group(4), bool(m.group(2))))
                i = m.end() if m else i + 2
            elif ch in "<>" or pair == "&>":
                fd = "".join(word) if word else ""
                if fd.isdigit():
                    word = None
                end_word()
                m = REDIRECT.match(s, i)
                i = m.end()
                target = "files" if m.group() == "<" else "skip" if fd == "2" or m.group()[1:] == "&" else "out"
            elif ch == "|" and pair != "||":
                end_command(piped=True)
                i += 2 if pair == "|&" else 1
            elif ch == "(" and word is not None:
                opened += 1
                add(ch)
                i += 1
            elif ch == ")" and opened:
                opened -= 1
                add(ch)
                i += 1
            else:
                end_command()
                i += 1
                if ch == "(":
                    subshells.append(self.dirs)
                elif ch == ")" and len(subshells) > 1:
                    self.dirs = subshells.pop()
                elif ch == ")" and nested:
                    self.dirs = subshells[0]
                    return i
        end_command()
        return i

    def heredocs(self, i):
        s = self.s
        for command, dash, delimiter, literal in self.pending:
            begin = end = i
            while i < len(s):
                end, newline = i, s.find("\n", i)
                line = s[i:] if newline < 0 else s[i:newline]
                i = len(s) if newline < 0 else newline + 1
                if (line.lstrip("\t") if dash else line) == delimiter:
                    break
                end = i
            body = s[begin:end] if literal else self.guard.expand(s[begin:end])
            command.stdin.append(body)
            if command.words[:1] == ["read"]:
                self.guard.vars[command.words[-1]] = body
        self.pending.clear()
        return i

    def quoted(self, i, here=False):
        s, quote = self.s, self.s[i]
        if here or quote == "\x27":
            end = "\n" + quote + "@" if here else quote
            j = s.find(end, i + 1)
            return (s[i + 1:], len(s)) if j < 0 else (s[i + 1:j], j + len(end))
        out, plain = [], PS_QUOTED_PLAIN if self.ps else QUOTED_PLAIN
        i += 1
        while i < len(s) and s[i] != quote:
            m = plain.match(s, i)
            if m:
                out.append(m.group())
                i = m.end()
            elif s[i] == "\\":
                out.append(s[i + 1:i + 2] if s[i + 1:i + 2] in ("\"", "\\", "$", "`") else s[i:i + 2])
                i += 2
            elif self.ps:
                out.append(s[i + 1:i + 2])
                i += 2
            else:
                text, i = self.dollar(i)
                out.append(text)
        return "".join(out), i + 1

    def dollar(self, i):
        s = self.s
        if s[i] == "`":
            j = s.find("`", i + 1)
            if j < 0:
                return "`", i + 1
            self.found.extend(self.guard.parse(s[i + 1:j], self.dirs, False))
            return s[i:j + 1], j + 1
        m = ARITHMETIC.match(s, i)
        if m:
            return m.group(), m.end()
        if s[i + 1:i + 2] == "(":
            j = self.block(i + 2, True)
            return s[i:j], j
        m = ANSI_QUOTED.match(s, i)
        if m:
            return m.group(1), m.end()
        m = VAR.match(s, i)
        return (self.guard.expand(m.group()), m.end()) if m else ("$", i + 1)


class Guard:
    def __init__(self, home, cwd):
        # written: files this same command writes, so running or sending them later in it is judged too.
        self.home, self.written, self.vars = home, {}, {"HOME": home, "PWD": cwd}
        self.texts, self.ran = {}, set()
        self.parsed, self.expanded, self.lookups = MAX_PARSED, MAX_EXPANDED, MAX_LOOKUPS

    def parse(self, text, dirs, ps):
        self.parsed -= len(text)
        return Lexer(self, text, dirs, ps).run() if self.parsed >= 0 else []

    def expand(self, text):
        def value(m):
            found = self.vars.get(m.group(1) or m.group(2))
            if found is None or len(found) > self.expanded:
                return m.group()
            self.expanded -= len(found)
            return found
        return VAR.sub(value, text)

    def strip(self, command, ps):
        """Drops assignments, keywords and wrappers such as timeout; false when no command is left."""
        words, k, wrapped = command.words, 0, False
        if ps and len(words) > 1 and words[0].startswith("$") and words[1] == "=":
            k = 2
        while k < len(words):
            word = words[k]
            m = None if ps else ASSIGN.match(word)
            if m:
                self.vars[m.group(1)] = word[m.end():]
            elif name(word) in WRAPPERS:
                wrapped = True
            elif name(word) == "sshpass":
                k = next((i for i in range(k, len(words)) if name(words[i]) in COPIERS | {"ssh"}), len(words))
                break
            elif word == "for" and words[k + 2:k + 3] == ["in"]:
                self.vars[words[k + 1]] = " ".join(words[k + 3:])
                k = len(words)
            elif not (word in KEYWORDS or word.endswith("()") or (wrapped and re.match(r"-|\d", word))):
                break
            k += 1
        command.words, command.args = words[k:], words[k + 1:]
        command.head = program(words[k]) if command.words else ""
        return bool(command.words)

    def paths(self, token, dirs):
        token = token.replace("\\", "/")
        if token == "~" or token.startswith("~/"):
            token = self.home + token[1:]
        return [os.path.normpath(os.path.join(d, token)) for d in dirs]

    def text(self, path):
        if self.written.get(path):
            return self.written[path]
        if path not in self.texts and self.lookups > 0:
            self.lookups -= 1
            self.texts[path] = ""
            try:
                if os.path.isfile(path) and os.path.getsize(path) <= MAX_READ \
                        and sum(map(bool, self.texts.values())) < MAX_FILES:
                    with open(path, encoding="utf-8", errors="replace") as f:
                        self.texts[path] = f.read()
            except (OSError, ValueError):
                pass
        return self.texts.get(path, "")

    def read(self, token, dirs):
        return next(((p, self.text(p)) for p in self.paths(token, dirs) if self.text(p)), (None, ""))

    def scripts_under(self, token, dirs):
        """Script files a glob or a directory argument stands for."""
        folder, pattern = os.path.split(token.replace("\\", "/"))
        is_glob = re.search(r"[*?\[]", pattern)
        for root in self.paths(folder if is_glob else token, dirs):
            if os.path.isdir(root) or any(p.startswith(root + "/") for p in self.written):
                break
        else:
            return []
        found = [p for p in self.written if p.startswith(root + "/")]
        for parent, subdirs, files in os.walk(root):
            subdirs[:] = [d for d in subdirs if not is_glob and not d.startswith(".") and d != "node_modules"]
            self.lookups -= len(files) + 1
            if self.lookups <= 0:
                break
            found += [os.path.join(parent, f) for f in files]
        return [p for p in found if TREE_SCRIPT.search(p)
                and (not is_glob or fnmatch.fnmatch(os.path.relpath(p, root), pattern))]

    def bad_script(self, token, dirs):
        if token.lower().endswith(".ahk"):
            return f"{name(token)} is an AutoHotkey script"
        path, text = self.read(token, dirs)
        return f"{name(path)} calls {used(text)}" if used(text) else None

    def own_input(self, command):
        yield from command.stdin
        for token in command.files:
            if SCRIPT.search(token):
                yield self.read(token, command.dirs)[1]

    def output(self, command):
        """Texts a local command prints: what it was given, what it echoes and the scripts it reads."""
        yield from self.own_input(command)
        text = " ".join(command.args)
        if command.head in ECHO or used(text):
            yield text
        for token in command.args if command.head not in NAMES_ONLY else []:
            if SCRIPT.search(token):
                yield self.read(token, command.dirs)[1]
            elif command.head == "tar" and not token.startswith("-"):
                yield from map(self.text, self.scripts_under(token, command.dirs))

    def upstream(self, command):
        for _ in range(MAX_UPSTREAM):
            command = command.source
            # A search prints matches and a sender prints the remote output, not what went into them.
            if not command or command.head in SEARCH | COPIERS | {"ssh"}:
                return
            yield from self.output(command)

    def stdin(self, command):
        yield from self.own_input(command)
        yield from self.upstream(command)

    def check(self, text, dirs, on_pc=False, depth=0):
        """on_pc: the text runs on a PC, as PowerShell; otherwise it is shell text run on this machine."""
        if depth > MAX_DEPTH:
            return None
        for command in self.parse(text, dirs, on_pc):
            why = self.tool(command.head, command.args) or self.judge(command, on_pc, depth + 1)
            if why:
                return why
            self.record(command)
        return None

    def judge(self, command, on_pc, depth):
        head, args, dirs = command.head, command.args, command.dirs
        if head == "ssh":
            while args and args[0].startswith("-"):
                args = args[2 if SSH_VALUE_FLAG.match(args[0]) else 1:]
            return self.on_pc(" ".join(args[1:]), command, depth)
        if head in POWERSHELL:
            inline = after(args, r"-c(?:ommand)?$")
            why = None if inline else first(self.bad_script(a, dirs) for a in args if SCRIPT.search(a))
            return why or self.on_pc(" ".join(inline or [a for a in args if a[:1] != "-"]), command, depth)
        if head in COPIERS:
            return self.copied(command)
        why = self.runs_on_pc(command) if on_pc else None
        shell = head in SHELLS or head.endswith(".sh")
        if why or not (shell or RUNNER.match(head) or head.endswith(".py")):
            return why

        def run(text):
            return self.check(text, dirs, on_pc, depth) if shell else self.code(text, dirs, writes=True)
        inline = after(args, r"-\w*c$")
        script = next((w for w in command.words if w.endswith(".sh" if shell else ".py")), None)
        if inline:
            return run(inline[0])
        return self.helper(script, dirs, depth) if script else first(map(run, self.stdin(command)))

    def tool(self, head, args):
        if TOOLS.match(head) or (head in ("nircmd", "nircmdc") and NIRCMD_ACTIONS & {a.lower() for a in args}):
            return f"{head} sends mouse or keyboard input"
        if head in LAUNCHERS:
            args = " ".join(args).split()[:20]
            return first(self.tool(program(a), args[i + 1:]) for i, a in enumerate(args) if program(a) not in LAUNCHERS)
        if head in VNC or RUNNER.match(head):
            at = -1 if head in VNC else max((i for i, a in enumerate(args) if name(a) in VNC), default=None)
            if at is not None and VNC_ACTIONS & set(args[at + 1:]):
                server = re.search(r"(?:^|\s)(?:-s\s?|--server[\s=])(\S+)", " ".join(args[at + 1:]))
                if server and not LOCAL.match(server.group(1)):
                    return "vncdo moves the pointer or presses keys"
        return None

    def takes_script(self, commands):
        """Whether what these commands read on a PC is run or saved as a script, rather than stored as text."""
        for command in commands:
            head, names = command.head, [*command.words, command.out or ""]
            if head in POWERSHELL | SHELLS | {"cmd", "tar"} or RUNNER.match(head) \
                    or (head not in TEXT_TOOLS and any(map(SCRIPT.search, names))):
                return True
        return not commands

    def on_pc(self, text, command, depth):
        """Judges what a command runs on a PC: its arguments, local files pasted into them, and its input."""
        dirs = command.dirs
        pasted = [t for m in FILE_SUBST.finditer(text) for t in m.group(1).split() if SCRIPT.search(t)]
        why = first(self.bad_script(t, dirs) for t in pasted) or self.check(text, dirs, True, depth)
        if why or not (command.stdin or command.files or command.source):
            return why
        if command.head == "ssh" and not self.takes_script(self.parse(text, dirs, True)):
            return None
        return first(self.check(t, dirs, True, depth) for t in self.stdin(command))

    def runs_on_pc(self, command):
        head, why = command.head, None
        if SCRIPT.search(command.words[0]) or RUNNER.match(head) or head in LAUNCHERS:
            why = first(self.bad_script(w, command.dirs) for w in command.words if SCRIPT.search(w))
        if why or (head in TEXT_TOOLS and not SCRIPT.search(command.out or "")):
            return why
        texts = [command.raw, *(command.stdin if self.takes_script([command]) else [])]
        texts += [base64.b64decode(w[:len(w) // 4 * 4]).decode("utf-16-le", "replace")
                  for w in command.words if BASE64.match(w)]
        return first(used(t) and f"the command calls {used(t)}" for t in texts)

    def copied(self, command):
        if command.head == "sftp":
            sources = [t for text in self.stdin(command) for line in text.split("\n")
                       if re.match(r"\s*(?:re|m)?put\s", line) for t in line.split()[1:]]
        else:
            paths = [a for a in command.args if not a.startswith("-")]
            last = max((i for i, p in enumerate(paths) if REMOTE.match(p) or "$" in p), default=0)
            sources = [t for p in paths[:last] for t in {p, *p.split()}]
        return first(self.bad_script(path, command.dirs) for token in sources if not REMOTE.match(token)
                     for path in ([token] if SCRIPT.search(token) and "*" not in token
                                  else self.scripts_under(token, command.dirs)))

    def helper(self, token, dirs, depth):
        path, text = self.read(token, dirs)
        if not text or (path, text) in self.ran:
            return None
        self.ran.add((path, text))
        dirs = dirs[:1] + [os.path.dirname(path)]
        why = self.check(text, dirs, False, depth) if path.endswith(".sh") else self.code(text, dirs)
        return f"{name(path)}: {why}" if why else None

    def code(self, text, dirs, writes=False):
        """Judges python source. writes: also note the scripts it may create for a later part of the command."""
        if "vncdotool" in text and VNC_API.search(text):
            strings = dict(STRING_ASSIGN.findall(text))
            hosts = [m.group(1) or strings.get(m.group(2), "") for m in CONNECT.finditer(text)]
            if hosts and not any(map(LOCAL.match, hosts)):
                return "python code moves the pointer or presses keys over VNC"
        call = used(text)
        sends = SENDER_TEXT.search(text) and SPAWN.search(text)
        if sends and call:
            return f"python code sends a script that calls {call}"
        names = [t for t in re.split(r"[\s\x27\"`(),;=]+", text) if SCRIPT.search(t)]
        if sends:
            return first(self.bad_script(t, dirs) for t in names)
        if writes:
            source = text if call else next((t for t in (self.read(n, dirs)[1] for n in names) if used(t)), None)
            for token in names if source else []:
                if call or not self.read(token, dirs)[1]:
                    self.written[self.paths(token, dirs)[0]] = source
        return None

    def record(self, command):
        """Notes the scripts a local command writes."""
        head, dirs, scripts = command.head, command.dirs, [a for a in command.args if SCRIPT.search(a)]
        if head in ("cp", "mv") and scripts:
            target = self.paths(command.args[-1], dirs)[0]
            for token in scripts:
                path = target if SCRIPT.search(target) else os.path.join(target, name(token))
                self.written[path] = self.read(token, dirs)[1]
        elif head == "tee":
            self.written.update(dict.fromkeys((self.paths(t, dirs)[0] for t in scripts), join(self.stdin(command))))
        elif SCRIPT.search(command.out or "") and head not in SEARCH | COPIERS | {"ssh"}:
            texts = itertools.chain(self.output(command), self.upstream(command))
            self.written[self.paths(command.out, dirs)[0]] = join(texts)


def main():
    data = json.loads(sys.stdin.read())
    command = (data.get("tool_input") or {}).get("command") or ""
    if len(command) > MAX_COMMAND:
        return
    cwd = data.get("cwd") or os.getcwd()
    why = Guard(os.environ.get("HOME", ""), cwd).check(command, [cwd], on_pc=data.get("tool_name") == "PowerShell")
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
