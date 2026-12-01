#!/usr/bin/env bash
# PreToolUse hook on Bash: blocks driving the shared agent-browser Chrome without a lease. Several agent sessions share
# that browser; a script that connects to its CDP port and picks a tab from context.pages drives another agent's tab or
# the tab the human is signing in on, and every such collision so far came from exactly that. Through a lease
# (`agent-browser start` then `agent-browser py <lease> script.py`) each agent owns one tab.
#
# Denied, outside an `agent-browser` command:
#   - an http(s)/ws(s) URL to a loopback agent-browser CDP port (9222 + slot) in the command text, except the
#     read-only /json/version health check;
#   - running a script file (.py .js .mjs .cjs .ts) that hardcodes such a URL and never mentions agent_browser or
#     `agent-browser start`, i.e. one that cannot be holding a lease.
# Reading or grepping such files is not denied: only a URL with a scheme, or a script being run, counts.
#
# It reads command text and the script files the command names, so a URL built at runtime is missed; it stops
# cooperating agents that forgot the lease, not a determined process. Any fault exits 0 with no output, so a broken
# hook never stops a command.
set -u
trap 'exit 0' ERR

IFS= read -r -d '' input || true

# Runs before every Bash call: skip Python unless the command could reach CDP or run a script.
case "$input" in
    *922[2-9]* | *.py* | *.js* | *.mjs* | *.cjs* | *.ts*) ;;
    *) exit 0 ;;
esac

PY=python3
"$PY" -c "" >/dev/null 2>&1 || PY=python
# shellcheck disable=SC2016  # the single-quoted block is python source, not shell
printf '%s' "$input" | "$PY" -I -c '
import json, os, re, shlex, sys

SLOTS = int(os.environ.get("AGENT_BROWSER_MAX_SLOTS") or 4)
BASE = int(os.environ.get("AGENT_BROWSER_CDP_PORT") or 9222)
PORTS = "|".join(str(BASE + s) for s in range(SLOTS))
HOST = r"(?:127\.0\.0\.1|localhost|\[::1\]|0\.0\.0\.0)"
CDP_URL = re.compile(r"(?:https?|wss?)://" + HOST + r":(?:" + PORTS + r")\b(/[^\s\"\x27]*)?")
SCRIPT_EXT = (".py", ".js", ".mjs", ".cjs", ".ts")
LEASE_AWARE = re.compile(r"agent_browser|agent-browser[\s\"\x27,]+start")
RUNNERS = re.compile(r"^(python[0-9.]*|py|uv|uvx|pipx|node|nodejs|deno|bun|npx|pnpm|tsx|ts-node)$")
SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "|&"}
MAX_READ = 2 * 1024 * 1024


def segments(command):
    lexer = shlex.shlex(command.replace("\n", " ; "), posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    seg = []
    for tok in lexer:
        if tok in SEPARATORS:
            yield seg
            seg = []
        else:
            seg.append(tok)
    yield seg


def program(seg):
    while seg and (re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", seg[0]) or seg[0] in ("rtk", "command", "exec", "time", "env", "nohup")):
        seg = seg[1:]
    return (os.path.basename(seg[0]), seg) if seg else ("", seg)


def bad_url(text):
    for m in CDP_URL.finditer(text):
        if (m.group(1) or "").rstrip("/") != "/json/version":
            return m.group(0)
    return None


def expand(path, home):
    if path == "~" or path.startswith("~/"):
        path = home + path[1:]
    return re.sub(r"^\$(HOME|\{HOME\})(?=/|$)", lambda _: home, path)


def main():
    data = json.loads(sys.stdin.read())
    command = (data.get("tool_input") or {}).get("command") or ""
    home = os.environ.get("HOME", "")
    here = data.get("cwd") or os.getcwd()
    try:
        segs = list(segments(command))
    except ValueError:
        segs = [command.split()]
    # Without agent-browser anywhere in the command, the whole text is checked, which also covers heredocs and -c code
    # that the tokenizer splits oddly. With it, only the other segments are.
    leased = any(program(s)[0] == "agent-browser" for s in segs)
    reasons = []
    if not leased:
        url = bad_url(command)
        if url:
            reasons.append(f"the command reaches the shared browser at {url} directly")
    for seg in segs:
        prog, seg = program(seg)
        if prog == "agent-browser":
            continue
        if prog == "cd":
            here = os.path.normpath(os.path.join(here, expand(seg[1], home))) if len(seg) > 1 else home
            continue
        if leased:
            url = bad_url(" ".join(seg))
            if url:
                reasons.append(f"the command reaches the shared browser at {url} directly")
        # Only a script being run counts; cat, grep or an editor opening one does not.
        if not (RUNNERS.match(prog) or prog.endswith(SCRIPT_EXT)):
            continue
        for tok in seg:
            if not tok.endswith(SCRIPT_EXT):
                continue
            path = os.path.normpath(os.path.join(here, expand(tok, home)))
            try:
                if not os.path.isfile(path) or os.path.getsize(path) > MAX_READ:
                    continue
                with open(path, encoding="utf-8", errors="replace") as f:
                    text = f.read()
            except OSError:
                continue
            url = bad_url(text)
            if url and not LEASE_AWARE.search(text):
                reasons.append(f"{tok} connects to the shared browser at {url} without a lease")
    if reasons:
        msg = ("guard-shared-browser: " + "; ".join(dict.fromkeys(reasons)) + ". Other agents and the human share "
               "that Chrome, so a raw CDP connection drives whichever tab it picks. Take a lease and drive only its "
               "tab: `agent-browser start <URL>` (save the printed lease id), then `agent-browser py <lease> script.py` "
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
