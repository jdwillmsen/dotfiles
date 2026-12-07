#!/usr/bin/env bash
# PreToolUse hook on Bash: blocks driving the shared agent-browser Chrome without a lease. Several agent sessions share
# that browser; a script that connects to its CDP port and picks a tab from context.pages drives another agent's tab or
# the tab the human is signing in on, and every such collision so far came from exactly that. Through a lease
# (`agent-browser start` then `agent-browser py <lease> script.py`) each agent owns one tab.
#
# Denied, outside an `agent-browser` command, only where something would connect:
#   - a network tool (curl, wget, websocat...) given a loopback URL on an agent-browser CDP port (9222 + slot), except
#     the read-only /json/version health check;
#   - inline code (`python -c`, `node -e`, a heredoc or pipe into a runner) holding such a URL;
#   - running a script (through a runner or directly) that holds such a URL and does not use agent_browser or take
#     its own lease with `agent-browser start`.
# Text that merely mentions the URL (commit messages, PR bodies, grep, sed, echo, a heredoc read by a command that is
# not a runner or shell) passes. A heredoc body is judged by the command that owns its `<<`, not the others on its line.
#
# It reads command text and the script files the command runs, so a URL built at runtime is missed; it stops
# cooperating agents that forgot the lease, not a determined process. Any fault exits 0 with no output, so a broken
# hook never stops a command.
set -u
trap 'exit 0' ERR

IFS= read -r -d '' input || true

# Runs before every Bash call, so the cheap test reads only the command string: the rest of the input (the transcript
# path ends in .jsonl) would match a script pattern every time. A quote after a backslash is taken as escaped.
# Bash pattern matching is quadratic on a long string, so a large input goes straight to Python, which is linear.
if ((${#input} <= 65536)); then
    rest=${input#*\"command\"}
    [[ $rest != "$input" ]] || exit 0
    rest=${rest#*\"}
    cmd=""
    while [[ $rest == *\"* ]]; do
        chunk=${rest%%\"*}
        cmd+=$chunk
        rest=${rest:$((${#chunk} + 1))}
        [[ $chunk == *\\ ]] || break
    done
    case "$cmd" in
        *922[2-9]* | *python* | *node* | *uv* | *deno* | *bun* | *tsx* | *pytest* | *npx* | *pnpm* | *pipx* | \
            *.py* | *.js* | *.ts* | *.mjs* | *.cjs* | *.sh* | */* | *sh\ *) ;;
        *) exit 0 ;;
    esac
fi

PY=python3
"$PY" -c "" >/dev/null 2>&1 || PY=python
# shellcheck disable=SC2016  # the single-quoted block is python source, not shell
printf '%s' "$input" | "$PY" -I -c '
import json, os, re, shlex, sys

SLOTS = int(os.environ.get("AGENT_BROWSER_MAX_SLOTS") or 4)
BASE = int(os.environ.get("AGENT_BROWSER_CDP_PORT") or 9222)
PORTS = "|".join(str(BASE + s) for s in range(SLOTS))
HOST = r"(?:127(?:\.\d{1,3}){1,3}|localhost|\[::1\]|0\.0\.0\.0)"
# The scheme is optional: curl takes a bare host:port, and a script may build the URL around one.
CDP_URL = re.compile(r"(?<![\w.-])(?:(?:https?|wss?)://)?" + HOST + r":(?:" + PORTS + r")(?!\d)(/[^\s\"\x27`)]*)?",
                     re.IGNORECASE)
SCRIPT_EXT = (".py", ".js", ".mjs", ".cjs", ".ts", ".sh")
# Real use, not a mention in a comment or help text.
LEASE_USE = re.compile(r"^\s*(?:from\s+agent_browser\s+import|import\s+agent_browser)"
                       r"|[\"\x27]agent-browser[\"\x27]\s*,\s*[\"\x27]start[\"\x27]"
                       r"|require\(\s*[\"\x27][^\"\x27]*agent_browser", re.MULTILINE)
SHELL_LEASE = re.compile(r"^[^#\n]*\bagent-browser\s+start\b", re.MULTILINE)
NET = {"curl", "wget", "websocat", "wscat", "http", "https", "xh", "nc", "ncat", "httpie", "grpcurl"}
RUNNER = re.compile(r"^(?:python[0-9.]*|py|pypy[0-9.]*|uv|uvx|pipx|pytest|node|nodejs|deno|bun|npx|pnpm|tsx|ts-node"
                    r"|ruby|perl)$")
SHELLS = {"bash", "sh", "zsh", "dash"}
INLINE = {"-c", "-e", "-E", "--eval", "-p", "--print", "eval"}
WRAPPERS = {"rtk", "command", "exec", "time", "env", "nohup", "nice", "ionice", "stdbuf", "setsid", "xvfb-run",
            "sudo", "timeout", "chronic", "caffeinate"}
# Options that take a separate value, per wrapper; every other option is a flag (env -i, sudo -i).
WRAPPER_VALUE_OPTS = {"timeout": {"-s", "-k", "--signal", "--kill-after"}, "nice": {"-n", "--adjustment"},
                      "ionice": {"-c", "-n", "-p", "--class", "--classdata"}, "stdbuf": {"-i", "-o", "-e"},
                      "sudo": {"-u", "-g", "-C", "-h", "-p", "-U", "-r", "-t", "-D", "--user", "--group"},
                      "env": {"-u", "-C", "-S", "--unset", "--chdir", "--split-string"}, "xvfb-run": {"-n", "-s", "-f"}}
TOOL_RUNNERS = {"npx", "pnpm", "uvx", "pipx"}
MODULES_RUNNING_FILES = {"pytest", "runpy", "unittest", "pdb", "cProfile", "profile", "trace", "doctest"}
INTERPRETER = re.compile(r"^(?:python[0-9.]*|pypy[0-9.]*|node|nodejs|deno|bun|tsx|ts-node|ruby|perl)$")
LOOPBACK = re.compile(r"^" + HOST + r"$", re.IGNORECASE)
SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "|&"}
MAX_READ = 2 * 1024 * 1024
MAX_TOKENIZE = 64 * 1024
HEREDOC = re.compile(r"(?<!<)<<(?!<)(-?)\s*([\"\x27]?)([A-Za-z_][A-Za-z0-9_]*)\2")


def bad_url(text, allow_health=True):
    for m in CDP_URL.finditer(text):
        if not (allow_health and (m.group(1) or "").rstrip("/") == "/json/version"):
            return m.group(0)
    return None


def expand(path, home, cwd):
    if path == "~" or path.startswith("~/"):
        path = home + path[1:]
    path = re.sub(r"^\$(HOME|\{HOME\})(?=/|$)", lambda _: home, path)
    return re.sub(r"^\$(PWD|\{PWD\})(?=/|$)", lambda _: cwd, path)


def split_heredocs(command):
    """Yields (line, bodies): each command line with the heredoc bodies it feeds, so a body is judged by its reader."""
    lines = command.split("\n")
    i = 0
    while i < len(lines):
        line, bodies = lines[i], []
        i += 1
        for m in HEREDOC.finditer(line):
            body, strip = [], m.group(1) == "-"
            while i < len(lines):
                cand = lines[i].lstrip("\t") if strip else lines[i]
                i += 1
                if cand == m.group(3):
                    break
                body.append(lines[i - 1])
            bodies.append("\n".join(body))
        yield line, bodies


def segments(line):
    """Splits one line into (separator_before, tokens) pieces."""
    lexer = shlex.shlex(line, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    seg, sep = [], None
    for tok in lexer:
        # shlex groups adjacent punctuation, so "); " arrives as one token.
        if tok in SEPARATORS or (tok and set(tok) <= set("();&|")):
            yield sep, seg
            seg, sep = [], tok
        else:
            seg.append(tok)
    yield sep, seg


def strip_wrappers(seg):
    seg = list(seg)
    while seg:
        head = os.path.basename(seg[0])
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", seg[0]):
            seg = seg[1:]
            continue
        if head not in WRAPPERS:
            break
        seg = seg[1:]
        if head == "rtk" and seg[:1] == ["proxy"]:
            seg = seg[1:]
        while seg and seg[0].startswith("-"):
            opt = seg[0]
            seg = seg[1:]
            if opt in WRAPPER_VALUE_OPTS.get(head, ()) and seg:
                seg = seg[1:]
        if head == "timeout" and seg and re.match(r"^\d+(\.\d+)?[smhd]?$", seg[0]):
            seg = seg[1:]
    return seg


def read_file(path):
    try:
        if os.path.isfile(path) and os.path.getsize(path) <= MAX_READ:
            with open(path, encoding="utf-8", errors="replace") as f:
                return f.read()
    except OSError:
        pass
    return None


def file_reason(tok, path):
    text = read_file(path)
    return None if text is None else text_reason(tok, path, text)


def text_reason(tok, path, text):
    url = bad_url(text, allow_health=False)
    if not url:
        return None
    shell = path.endswith(".sh") or re.match(r"#!.*\b(?:ba|z|da)?sh\b", text)
    if LEASE_USE.search(text) or (shell and SHELL_LEASE.search(text)):
        return None
    return f"{tok} connects to the shared browser at {url} without a lease"


class Checker:
    def __init__(self, home, cwd):
        # written: files a heredoc in this same command writes, so running them later in the command is judged too.
        self.home, self.cwd, self.reasons, self.written = home, cwd, [], {}

    def deny(self, why):
        if why and why not in self.reasons:
            self.reasons.append(why)

    def path(self, tok):
        return os.path.normpath(os.path.join(self.cwd, expand(tok, self.home, self.cwd)))

    def file_reason(self, tok, path):
        if path in self.written:
            return text_reason(tok, path, self.written[path])
        return file_reason(tok, path)

    def is_file(self, path):
        return path in self.written or os.path.isfile(path)

    def head(self, path):
        return self.written[path] if path in self.written else (read_file(path) or "")

    def command(self, command, depth=0):
        for line, bodies in split_heredocs(command):
            self.line(line, bodies, depth)

    def line(self, line, bodies, depth):
        if len(line) > MAX_TOKENIZE:
            return  # shlex is quadratic on one long token; a line that size is data, not a browser call
        try:
            segs = list(segments(line))
        except ValueError:
            # An unclosed quote: the << tokens cannot be trusted, so every body goes to every command.
            raw = [t for t in line.split() if not t.startswith("<<")]
            self.segment(strip_wrappers(raw), None, list(bodies), depth)
            return
        prev, prev_own, queue = None, [], list(bodies)
        for sep, raw in segs:
            # Each << takes the next body in order; a <<< here-string is its own body.
            own = []
            for i, tok in enumerate(raw):
                if tok == "<<" and queue:
                    own.append(queue.pop(0))
                elif tok == "<<<" and i + 1 < len(raw):
                    own.append(raw[i + 1])
            seg = strip_wrappers([t for i, t in enumerate(raw) if t not in ("<<", "<<<")
                                  and not (i and raw[i - 1] in ("<<", "<<<"))])
            piped = sep in ("|", "|&")
            # cat <<X | python3: the body cat prints is the code the runner reads.
            fed = own + (prev_own if piped and prev and os.path.basename(prev[0]) == "cat" else [])
            self.segment(seg, prev if piped else None, fed, depth)
            prev, prev_own = seg, own

    def segment(self, seg, piped_from, bodies, depth):
        if not seg:
            return
        prog = os.path.basename(seg[0])
        args = seg[1:]
        if prog == "agent-browser":
            return
        if prog == "cd":
            self.cwd = self.path(args[0]) if args else self.home
            return
        if prog in ("cat", "tee") and bodies:
            targets = [args[i + 1] for i, a in enumerate(args[:-1]) if a in (">", ">>")]
            targets += [a for a in args if prog == "tee" and not a.startswith("-") and a not in (">", ">>")]
            for tok in targets:
                self.written[self.path(tok)] = bodies[0]
            return
        if prog in NET:
            url = next((u for u in (bad_url(a) for a in args) if u), None)
            if not url and prog in ("nc", "ncat"):
                hosts = [a for a in args if LOOPBACK.match(a)]
                ports = [a for a in args if re.match(r"^(?:" + PORTS + r")$", a)]
                url = f"{hosts[0]} {ports[0]}" if hosts and ports else None
            if url:
                self.deny(f"the command reaches the shared browser at {url} directly")
            return
        if prog in SHELLS:
            if depth >= 3:
                return
            flag = next((i for i, a in enumerate(args) if re.match(r"^-[A-Za-z]*c[A-Za-z]*$", a)), None)
            if flag is not None:
                if flag + 1 < len(args):
                    self.command(args[flag + 1], depth + 1)
                return
            for text in bodies + self.piped_text(piped_from):
                self.command(text, depth + 1)
            for tok in self.piped_files(piped_from) + [a for a in args if not a.startswith("-")][:1]:
                self.deny(self.file_reason(tok, self.path(tok)))
            return
        if RUNNER.match(prog):
            self.runner(prog, args, piped_from, bodies)
            return
        if "/" in seg[0]:
            self.deny(self.file_reason(seg[0], self.path(seg[0])))

    def runner(self, prog, args, piped_from, bodies):
        for i, a in enumerate(args):
            if a in INLINE and i + 1 < len(args):
                url = bad_url(args[i + 1])
                if url:
                    self.deny(f"inline code reaches the shared browser at {url} directly")
        # With a module (-m) or a tool runner, only script files count; other file arguments are data.
        module = args[args.index("-m") + 1] if "-m" in args and args.index("-m") + 1 < len(args) else None
        if module and module.split(".")[0] not in MODULES_RUNNING_FILES:
            return  # py_compile, json.tool and the like read their file arguments, they do not run them
        data_args = bool(module) or prog in TOOL_RUNNERS
        positional = [a for a in args if not a.startswith("-")]
        # Stdin is code unless something else is: -c/-e, a module, or an argument that names a script. Other words
        # (uv run, --with values, the interpreter name, -X values) are not scripts.
        script_arg = any(t.endswith(SCRIPT_EXT) or self.is_file(self.path(t)) for t in positional if t != "-")
        stdin_code = ("-" in args or not script_arg) and not data_args and not any(a in INLINE for a in args)
        if stdin_code:
            for body in bodies + self.piped_text(piped_from):
                url = bad_url(body)
                if url:
                    self.deny(f"code fed to {prog} reaches the shared browser at {url} directly")
            for tok in self.piped_files(piped_from):
                self.deny(self.file_reason(tok, self.path(tok)))
        # A plain interpreter runs its first argument whatever the name; other runners (uv run, pytest) are judged by
        # script extensions and shebangs, so a data file they read is never taken for code.
        first = positional[:1] if INTERPRETER.match(prog) and not data_args else []
        for tok in positional:
            path = self.path(tok)
            shebang = not data_args and self.is_file(path) and not os.path.splitext(tok)[1] and \
                self.head(path).startswith("#!")
            if tok in first or tok.endswith(SCRIPT_EXT) or shebang:
                self.deny(self.file_reason(tok, path))

    @staticmethod
    def piped_text(piped_from):
        if piped_from and os.path.basename(piped_from[0]) in ("echo", "printf"):
            return [" ".join(piped_from[1:])]
        return []

    @staticmethod
    def piped_files(piped_from):
        if piped_from and os.path.basename(piped_from[0]) == "cat":
            return [t for t in piped_from[1:] if not t.startswith("-")]
        return []


def main():
    data = json.loads(sys.stdin.read())
    command = (data.get("tool_input") or {}).get("command") or ""
    c = Checker(os.environ.get("HOME", ""), data.get("cwd") or os.getcwd())
    c.command(command)
    if c.reasons:
        msg = ("guard-shared-browser: " + "; ".join(c.reasons) + ". Other agents and the human share that Chrome, "
               "so a raw CDP connection drives whichever tab it picks. Take a lease and drive only its tab: "
               "`agent-browser start <URL>` (save the printed lease id), then `agent-browser py <lease> script.py` "
               "with `from agent_browser import page; pg = page(p)` in the script, `agent-browser show <lease>` when "
               "the human must sign in, and `agent-browser stop <lease>` at the end. A tool with its own CDP code "
               "takes its lease with `agent-browser start` and attaches to the printed target. Use "
               "`agent-browser start --slot auto <URL>` for a separate browser. Details: the agent-browser skill.")
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                 "permissionDecisionReason": msg}}))


try:
    main()
except Exception:
    pass
' || true
exit 0
