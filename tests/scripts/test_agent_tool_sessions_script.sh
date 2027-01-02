#!/usr/bin/env bash
# shellcheck disable=SC2015  # `A && B || fail`: fail exits, so it never runs after a true B
# The other AI tools' histories are conversations, and their rows are pushed to
# a git remote. Every free-text field of every synthetic history below carries
# LEAKMARK; none of it may reach the store or the terminal.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
bin="$here/home/dot_local/bin"
metrics="$bin/executable_agent-metrics"

fail() {
    echo "FAIL: $1"
    if [ $# -gt 1 ]; then echo "$2"; fi
    exit 1
}

tmp="$(mktemp -d)"
# shellcheck disable=SC2064  # $tmp must expand now: the trap outlives its scope
trap "rm -rf '$tmp'" EXIT
fx="$tmp/home"
mkdir -p "$fx" "$tmp/config"
cp "$here/home/dot_config/agent-metrics"/*.json "$tmp/config/"
git init -q -b main "$tmp/store"

export HOME="$fx"
export CLAUDE_CONFIG_DIR="$fx/.claude"
export AGENT_METRICS_STORE="$tmp/store"
export AGENT_METRICS_STATE="$tmp/state"
export AGENT_METRICS_CONFIG="$tmp/config"
export AGENT_METRICS_NOW="2026-10-09T12:00:00+00:00"
export XDG_STATE_HOME="$tmp/xdg"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

python3 - "$fx" <<'PY'
import json, os, sqlite3, sys
fx = sys.argv[1]
M = "LEAKMARK"
MAIL = f"{M}@example.invalid"
CWD = os.path.join(fx, "projects/acme/app", M)
BAD = f"bad {M} name"
T = 1791453600  # 2026-10-08T10:00:00Z
def stamp(s): return f"2026-10-08T10:{s // 60:02d}:{s % 60:02d}.000Z"

def path(rel):
    p = os.path.join(fx, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    return p
def jsonl(rel, recs):
    with open(path(rel), "w") as f:
        for r in recs:
            f.write((r if isinstance(r, str) else json.dumps(r)) + "\n")
def put(rel, data):
    with open(path(rel), "w") as f:
        f.write(data if isinstance(data, str) else json.dumps(data))
def db(rel, schema, **rows):
    c = sqlite3.connect(path(rel))
    c.executescript(schema)
    for table, values in rows.items():
        for v in values:
            c.execute(f"insert into {table} values ({','.join('?' * len(v))})", v)
    c.commit()
    c.close()

# Codex: a forked rollout whose running total starts with its parent's.
def ev(s, kind, **p): return {"timestamp": stamp(s), "type": "event_msg", "payload": {"type": kind, **p}}
def count(s, total, last):
    u = lambda i, cr, o: {"input_tokens": i, "cached_input_tokens": cr, "cache_write_input_tokens": 0,
                          "output_tokens": o, "total_tokens": i + o}
    return ev(s, "token_count", info={"total_token_usage": u(*total), "last_token_usage": u(*last)},
              rate_limits={"plan_type": M})
def item(s, **i): return ev(s, "item_completed", item=i)
jsonl(".codex/sessions/2026/10/08/rollout-a.jsonl", [
    {"timestamp": stamp(0), "type": "session_meta", "payload": {"id": "cdx-1", "cwd": CWD, "originator": "T3 Code",
        "cli_version": "1.2.3", "creator_account_id": MAIL, "base_instructions": {"text": M},
        "git": {"repository_url": M}}},
    {"timestamp": stamp(1), "type": "turn_context", "payload": {"model": "gpt-x", "developer_instructions": M}},
    item(2, type="UserMessage", content=[{"type": "text", "text": M}]),
    {"timestamp": stamp(3), "type": "response_item", "payload": {"type": "custom_tool_call", "name": "exec", "input": M}},
    {"timestamp": stamp(3), "type": "response_item", "payload": {"type": "function_call", "name": BAD, "arguments": M}},
    item(4, type="CommandExecution", status="completed", exit_code=0, command=["bash", "-lc", f"git commit -m {M}"],
         aggregated_output=M),
    item(5, type="CommandExecution", status="failed", exit_code=1, command=["git", "push", M], stderr=M),
    item(6, type="McpToolCall", server="jira", tool="search", status="completed", arguments={"q": M}, result=M),
    count(7, (1000, 400, 50), (100, 40, 10)),
    count(8, (1000, 400, 50), (100, 40, 10)),
    count(9, (1300, 600, 70), (300, 200, 20)),
    ev(10, "turn_aborted", reason=M),
    ev(11, "task_complete", last_agent_message=M, error={"message": M, "codex_error_info": "usage_limit_exceeded"}),
    {"timestamp": stamp(12), "type": "session_meta", "payload": {"id": "cdx-parent", "cwd": "/x", "originator": "codex_exec"}},
    "{ broken " + M,
])

# An older rollout writes events of its own in place of completed items.
jsonl(".codex/sessions/2026/10/08/rollout-b.jsonl", [
    {"timestamp": stamp(0), "type": "session_meta", "payload": {"id": "cdx-old", "cwd": CWD, "originator": "codex-tui"}},
    ev(1, "user_message", message=M),
    ev(2, "mcp_tool_call_end", invocation={"server": "jira", "tool": M, "arguments": {"q": M}}, result={"Ok": M}),
])

# Grok
d = ".grok/sessions/%2Fx/grk-1"
put(d + "/summary.json", {"info": {"id": "grk-1", "cwd": CWD}, "created_at": stamp(0), "generated_title": M,
                          "session_summary": M, "session_kind": "headless"})
jsonl(d + "/events.jsonl", [
    {"ts": stamp(1), "type": "turn_started", "model_id": "grok-x"},
    {"ts": stamp(2), "type": "tool_started", "tool_name": "run_terminal_command"},
    {"ts": stamp(3), "type": "tool_completed", "outcome": "error", "error_message": M},
    {"ts": stamp(4), "type": "mcp_tool_call_started", "server_name": "jira", "tool_name": M},
    {"ts": stamp(5), "type": "turn_ended", "outcome": "error", "error_message": M},
])
def up(s, **u): return {"method": "session/update", "params": {"update": u, "_meta": {"agentTimestampMs": (T + s) * 1000}}}
usage = {"modelUsage": {"grok-x": {"inputTokens": 100, "cachedReadTokens": 60, "cacheCreationTokens": 0,
                                   "outputTokens": 7, "modelCalls": 2, "costUsdTicks": 5000000000}}}
jsonl(d + "/updates.jsonl", [
    up(1, sessionUpdate="user_message_chunk", content={"type": "text", "text": M}, _meta={"promptIndex": 0}),
    up(2, sessionUpdate="tool_call", toolCallId="c1", title=M, _meta={"x.ai/tool": {"input": {"command": f"git push {M}"}}}),
    up(3, sessionUpdate="tool_call_update", toolCallId="c1", status="completed", rawOutput={"output": M}),
    up(4, sessionUpdate="agent_message_chunk", content={"type": "text", "text": M}),
    up(5, sessionUpdate="turn_completed", stop_reason="rate_limit", usage=usage),
])
put(d + "/usage.json", {"session": usage})
put(d + "/signals.json", {"compactionCount": 1, "toolsUsed": [M]})

# OpenCode: one session in each schema.
cols = ("id text, directory text, title text, version text, parent_id text, model text, cost real,"
        " tokens_input int, tokens_output int, tokens_reasoning int, tokens_cache_read int,"
        " tokens_cache_write int, time_created int, time_updated int")
ses = lambda i: (i, CWD, M, "1.0.0", None, json.dumps({"id": "free-x"}), 0, 30, 5, 1, 200, 0, T * 1000, (T + 60) * 1000)
bash = {"status": "completed", "input": {"command": f"gh pr create --title {M}"}, "output": M, "title": M,
        "metadata": {"exit": 0, "output": M}}
reply = {"model": {"id": "free-x"}, "tokens": {"input": 20, "output": 5, "reasoning": 1,
                                               "cache": {"read": 200, "write": 0}},
         "error": {"message": M}, "content": [{"type": "text", "text": M},
                                              {"type": "tool", "name": "bash", "state": bash}]}
db(".local/share/opencode/opencode.db",
   f"create table session ({cols}); create table session_v2 ({cols});"
   "create table account (email text, access_token text);"
   "create table session_message (session_id text, type text, seq int, time_created int, data text);"
   "create table message (id text, session_id text, time_created int, data text);"
   "create table part (message_id text, session_id text, data text);",
   account=[(MAIL, M)], session=[ses("ses_old")], session_v2=[ses("ses_new")],
   session_message=[("ses_new", "user", 1, T * 1000, json.dumps({"text": M})),
                    ("ses_new", "assistant", 2, (T + 5) * 1000, json.dumps(reply)),
                    ("ses_new", "compaction", 3, (T + 6) * 1000, json.dumps({"summary": M})),
                    ("ses_new", "synthetic", 4, (T + 7) * 1000, "{ broken " + M)],
   message=[("m1", "ses_old", T * 1000, json.dumps({"role": "user", "system": M})),
            ("m2", "ses_old", (T + 5) * 1000, json.dumps({"role": "assistant", "modelID": "free-x",
                                                          "path": {"cwd": CWD}}))],
   part=[("m2", "ses_old", json.dumps({"type": "tool", "tool": "bash", "state": bash})),
         ("m2", "ses_old", json.dumps({"type": "text", "text": M}))])

# Antigravity: hand-encoded protobuf.
def vi(n):
    out = bytearray()
    while True:
        out.append((n & 127) | (128 if n > 127 else 0))
        n >>= 7
        if not n:
            return bytes(out)
def pb(*fields):
    out = b""
    for n, v in fields:
        if isinstance(v, int):
            out += vi(n << 3) + vi(v)
        else:
            v = v.encode() if isinstance(v, str) else v
            out += vi(n << 3 | 2) + vi(len(v)) + v
    return out
meta = lambda s, src, *more: pb((1, pb((1, T + s))), (3, src), *more)
call = lambda name: (4, pb((2, name), (3, json.dumps({"CommandLine": M}))))
conv = ".t3/userdata/providers/antigravity/x/antigravity-acp/conversations/agy-1"
db(conv + ".db",
   "create table steps (idx int, step_type int, status int, metadata blob, step_payload blob);"
   "create table gen_metadata (idx int, data blob);",
   steps=[(0, 14, 3, meta(0, 4), M.encode()), (1, 101, 3, meta(1, 5), M.encode()),
          (2, 132, 7, meta(2, 2, call("mcp_t3-code_delegate_task")), M.encode()),
          (3, 21, 3, meta(3, 2, call("run_command")), M.encode()), (4, 15, 3, b"\xff\xff", M.encode())],
   gen_metadata=[(0, pb((1, pb((4, pb((2, 11), (3, 12), (5, 13))), (19, "gemini-x"), (20, M))))),
                 (1, b"\xff\xff")])
put(conv + ".meta", {"cwd": CWD, "mode_id": M})

# Cursor
blobs = [{"role": "system", "content": M},
         {"role": "user", "content": M, "providerOptions": {"cursor": {}}},
         {"role": "user", "content": [{"type": "text", "text": M}], "providerOptions": {"cursor": {"requestId": "r1"}}},
         {"role": "assistant", "content": [{"type": "text", "text": M},
                                           {"type": "tool-call", "toolName": "Read", "args": {"path": M}}]}]
c = ".cursor/acp-sessions/cur-1/"
db(c + "store.db", "create table meta (key text, value text); create table blobs (id text, data blob);",
   meta=[("0", json.dumps({"createdAt": T * 1000, "name": M, "blobEncryptionKey": M}).encode().hex())],
   blobs=[(str(i), json.dumps(b).encode()) for i, b in enumerate(blobs)] + [("tree", b"\x0a\x20" + M.encode())])
put(c + "meta.json", {"cwd": CWD, "title": M})

# Pi
msg = lambda s, **m: {"type": "message", "timestamp": stamp(s), "message": m}
jsonl(".pi/agent/sessions/--x--/pi-1.jsonl", [
    {"type": "session", "id": "pi-1", "cwd": CWD, "timestamp": stamp(0)},
    {"type": "session_info", "timestamp": stamp(0), "name": M},
    msg(1, role="system", content=M, sections={"preamble": M}),
    msg(2, role="user", content=[{"type": "text", "text": M}]),
    msg(3, role="assistant", model="pi-model", stopReason="aborted", errorMessage=M,
        usage={"input": 5, "output": 6, "cacheRead": 0, "cacheWrite": 0, "cost": {"total": 0.25}},
        content=[{"type": "toolCall", "id": "t1", "name": "bash", "arguments": {"command": f"git commit -m {M}"}}]),
    msg(4, role="toolResult", toolCallId="t1", isError=False, content=M),
    {"type": "compaction", "timestamp": stamp(5), "summary": M},
])

# Muse
rec = lambda s, kind, payload: {"payload_type": kind, "recorded_at": (T + s) * 1000000, "payload": payload}
jsonl(".local/share/muse/sessions/2026/10/08/muse-1/session.jsonl", [
    rec(0, "runtime.command_intake.received", {"record": {"workspace_root": CWD, "command": {"prompt": M}}}),
    rec(1, "runtime.user_intent.accepted", {"refill_blocks": [{"kind": "text", "text": M}]}),
    rec(2, "runtime.session", {"event": {"kind": "model_failure_terminal_intent", "reason": M, "prompt": M}}),
])
db(".local/share/muse/session-index.db",
   "create table sessions (session_id text, model_id text, title text, first_user_prompt text);",
   sessions=[("muse-1", "muse-model", M, M)])

# Qwen
jsonl(".qwen/projects/-x/chats/qw-1.jsonl", [
    {"type": "user", "sessionId": "qw-1", "cwd": CWD, "timestamp": stamp(0), "version": "0.1.0",
     "message": {"role": "user", "parts": [{"text": M}]}},
    {"type": "system", "subtype": "ui_telemetry", "timestamp": stamp(1), "systemPayload": {"uiEvent": {
        "event.name": "qwen-code.api_error", "model": BAD, "error_message": M, "auth_type": MAIL}}},
])

# The same Cursor session in both places, the chats copy holding less.
db(".cursor/chats/x/cur-1/store.db", "create table meta (key text, value text); create table blobs (id text, data blob);",
   meta=[("0", json.dumps({"createdAt": T * 1000}))], blobs=[("0", json.dumps(blobs[0]).encode())])

# Sessions that recorded less than their tool can.
put(".grok/sessions/%2Fx/grk-2/summary.json", {"info": {"id": "grk-2"}, "created_at": stamp(0)})
jsonl(".pi/agent/sessions/--x--/pi-2.jsonl", [
    {"type": "session", "id": "pi-2", "timestamp": stamp(0)},
    msg(1, role="assistant", model="pi-model", content=[]),
])
huge = {"input": 1e308, "output": 1, "cost": {"total": 1e308}}
jsonl(".pi/agent/sessions/--x--/pi-3.jsonl", [
    {"type": "session", "id": "pi-3", "timestamp": stamp(0)},
    msg(1, role="assistant", model="pi-model", usage=huge, content=[]),
    msg(2, role="assistant", model="pi-model", usage=huge, content=[]),
])
# Identifier-shaped strings that are a path or an address.
jsonl(".pi/agent/sessions/--x--/pi-4.jsonl", [
    {"type": "session", "id": "pi-4", "timestamp": stamp(0)},
    msg(1, role="assistant", model="joe@corp.com", content=[
        {"type": "toolCall", "id": "a", "name": "/home/u/x/.env"}, {"type": "toolCall", "id": "b", "name": "~/x/.env"},
        {"type": "toolCall", "id": "c", "name": "@scope/tool"}]
        + [{"type": "toolCall", "id": n, "name": n} for n in
           ("C:/Users/u/.env", "file:/home/u/.env", "FILE:x/.env", "./x/.env", "../x/.env")]),
])
jsonl(".pi/agent/sessions/--x--/pi-5.jsonl", [
    {"type": "session", "id": "pi-5", "timestamp": stamp(0)},
    msg(1, role="assistant", model="pi-model", usage={"input": 5, "output": 6}, content=[]),
])

# Write-ahead-log databases: one closed cleanly, one whose writer still has
# its last commit only in the log.
def wal(rel):
    c = sqlite3.connect(path(rel))
    c.execute("pragma journal_mode=wal")
    c.execute("create table meta (key text, value text)")
    c.execute("create table blobs (id text, data blob)")
    c.execute("insert into meta values ('0', ?)", (json.dumps({"createdAt": T * 1000}),))
    c.commit()
    return c
wal(".cursor/acp-sessions/cur-idle/store.db").close()
live = wal(".cursor/acp-sessions/cur-live/store.db")
live.execute("pragma wal_checkpoint(truncate)")
live.execute("insert into blobs values ('1', ?)", (json.dumps(
    {"role": "assistant", "content": [{"type": "tool-call", "toolName": "Grep"}]}).encode(),))
live.commit()

linked = wal("elsewhere/cur-link.db")
linked.execute("pragma wal_checkpoint(truncate)")
linked.execute("insert into blobs values ('1', ?)", (json.dumps(
    {"role": "assistant", "content": [{"type": "tool-call", "toolName": "Glob"}]}).encode(),))
linked.commit()
os.symlink(os.path.join(fx, "elsewhere/cur-link.db"), path(".cursor/acp-sessions/cur-link/store.db"))

# Aider
put(".aider.chat.history.md", "\n".join([
    "", "# aider chat started at 2026-10-08 10:00:00", "", f"> {M}", "> Model: aider-model with diff",
    f"#### {M}", f"#### {M}", "", M, f"> Tokens: 2.3k sent, 45 received. Cost: $0.02 message, $0.02 session.", ""]))

# Copilot Chat
db(".vscode-server/data/User/globalStorage/github.copilot-chat/session-store.db",
   "create table sessions (id text, cwd text, branch text, summary text, created_at text, updated_at text);"
   "create table turns (id int, session_id text, turn_index int, user_message text, assistant_response text,"
   " timestamp text);",
   sessions=[("cop-1", CWD, M, M, stamp(0), stamp(9))], turns=[(1, "cop-1", 0, M, M, "2026-10-08 10:00:01")])

# Histories that cannot be read must not stop the run.
put(".local/share/muse/sessions/2026/10/08/muse-2/session.jsonl", M + " not json\n")
put(".cursor/chats/x/cur-bad/store.db", M + " not a database")
put(".grok/sessions/%2Fx/grk-bad/summary.json", M)
put(".codex/sessions/2026/10/08/rollout-z.jsonl.zst", M)
def spoil(rel, *statements):
    c = sqlite3.connect(path(rel))
    for s in statements:
        c.execute(s)
    c.commit()
    c.close()
bad = "cast(x'ff4c' as text)"
spoil(".vscode-server/data/User/globalStorage/github.copilot-chat/session-store.db",
      f"insert into sessions values ('cop-badcwd', {bad}, 'b', 's', '{stamp(0)}', '{stamp(9)}')",
      f"insert into sessions values ({bad}, '/x', 'b', 's', '{stamp(0)}', '{stamp(9)}')")
copied = ("insert into session_v2 select {}, {}, {}, version, parent_id, model, cost, tokens_input, tokens_output,"
          " tokens_reasoning, tokens_cache_read, tokens_cache_write, time_created, time_updated from session"
          " where id='ses_old'")
spoil(".local/share/opencode/opencode.db", copied.format("'ses_badtitle'", "directory", bad),
      copied.format("'ses_badcwd'", bad, "title"))
sys.stdout.flush()
os._exit(0)  # leaves the live writer's log behind, as a running tool would
PY

out="$tmp/out" err="$tmp/err"
"$metrics" collect --no-push --no-enrich >"$out" 2>"$err" || fail "collect failed" "$(cat "$out" "$err")"
! grep -rq LEAKMARK "$tmp/store" "$out" "$err" || fail "free text leaked" "$(grep -r LEAKMARK "$tmp/store" "$out" "$err")"
grep -q "skipped cursor session cur-bad: DatabaseError" "$err" || fail "a broken database is not reported" "$(cat "$err")"
grep -q "skipped codex session rollout-z.jsonl.zst" "$err" || fail "a compressed rollout is not reported" "$(cat "$err")"
grep -q "^tool_sessions_skipped: 5" "$out" || fail "skipped sessions are not counted" "$(cat "$out" "$err")"
! grep -qE "skipped (copilot|opencode):" "$err" || fail "one undecodable session hid its store" "$(cat "$err")"
idle="$fx/.cursor/acp-sessions/cur-idle"
[ "$(ls "$idle")" = store.db ] || fail "reading an idle database left files beside it" "$(ls "$idle")"

python3 - "$tmp/store" <<'PY' || fail "tool rows are wrong" "$(cat "$tmp"/store/sessions/*.jsonl)"
import glob, json, sys
rows = {(r["tool"], r["session_id"]): r
        for f in glob.glob(sys.argv[1] + "/sessions/*.jsonl") for r in map(json.loads, open(f))}
def row(tool, sid): return rows[(tool, sid)]
def has(r, **want):
    for k, v in want.items():
        assert r.get(k) == v, (r["tool"], r["session_id"], k, r.get(k), v)
def lacks(r, *keys):
    assert not [k for k in keys if k in r], (r["tool"], r)

r = row("codex", "cdx-1")
has(r, prompts=1, interrupts=1, tool_errors=1, api_errors=1, rate_limits=1, commits=1, pushes=0, bad_lines=1,
    tools={"exec": 1, "_invalid": 1}, mcp={"jira": 1}, repo="acme/app", population="interactive",
    entrypoint="t3-code")
has(r["models"]["main"]["gpt-x"], calls=2, input=160, cache_read=240, output=30)
lacks(r, "cost_usd", "skills", "subagent_runs", "denials")

r = row("codex", "cdx-old")
has(r, prompts=1, mcp={"jira": 1})
lacks(r, "commits", "pushes", "prs_created", "tool_errors")

r = row("grok", "grk-1")
has(r, prompts=1, tool_errors=1, api_errors=1, rate_limits=1, pushes=1, compactions=1, cost_usd=0.5,
    population="scripted", mcp={"jira": 1})
has(r["models"]["main"]["grok-x"], calls=2, input=40, cache_read=60, output=7)

r = row("opencode", "ses_new")
has(r, prompts=1, compactions=1, api_errors=1, prs_created=1, tools={"bash": 1}, bad_lines=1)
has(r["models"]["main"]["free-x"], calls=1, input=30, output=6, cache_read=200)
lacks(r, "cost_usd", "interrupts", "population")
has(row("opencode", "ses_old"), prompts=1, prs_created=1, tools={"bash": 1})

r = row("antigravity", "agy-1")
has(r, prompts=1, tool_errors=1, mcp={"t3-code": 1}, bad_lines=2,
    tools={"mcp_t3-code_delegate_task": 1, "run_command": 1})
has(r["models"]["main"]["gemini-x"], calls=1, input=11, output=12, cache_read=13)
lacks(r, "commits", "cost_usd")

r = row("cursor", "cur-1")
has(r, prompts=1, tools={"Read": 1})
lacks(r, "ended_at", "wall_s", "models", "cost_usd", "tool_errors", "commits")

has(row("pi", "pi-1"), prompts=1, interrupts=1, compactions=1, commits=1, cost_usd=0.25)
has(row("muse", "muse-1"), prompts=1, api_errors=1, models={"main": {"muse-model": {}}})
lacks(row("muse", "muse-1"), "tools", "cost_usd", "commits")
has(row("qwen", "qw-1"), prompts=1, api_errors=1, cli_version="0.1.0")
assert not [k for k in rows if k[0] == "aider"], "aider history cannot be parsed safely"
has(row("cursor", "cur-live"), tools={"Grep": 1})
lacks(row("grok", "grk-2"), "prompts", "interrupts", "tool_errors", "api_errors", "rate_limits", "commits",
      "pushes", "prs_created", "tools", "mcp", "bad_lines", "compactions", "models", "cost_usd")
has(row("pi", "pi-2"), models={"main": {"pi-model": {"calls": 1}}})
lacks(row("pi", "pi-2"), "cost_usd", "cache_read_share")
lacks(row("pi", "pi-3"), "cost_usd", "cache_read_share")
has(row("pi", "pi-3")["models"]["main"]["pi-model"], calls=2, output=2)
assert not {"input", "cost_usd"} & set(row("pi", "pi-3")["models"]["main"]["pi-model"])
has(row("pi", "pi-4"), tools={"_invalid": 7, "@scope/tool": 1})
lacks(row("pi", "pi-5"), "cache_read_share")
has(row("cursor", "cur-link"), tools={"Glob": 1})
has(row("opencode", "ses_badtitle"), tools={})
assert list(row("pi", "pi-4")["models"]["main"]) == ["_invalid"]
has(row("copilot", "cop-1"), prompts=1)
assert len(rows) == 20, sorted(rows)
PY

# ── Readers stay Claude-only ──
# Month files now hold the rows above, none with a Claude row's fields.
"$metrics" budget >"$out" 2>"$err" || fail "budget cannot read a store with other tools' rows" "$(cat "$out" "$err")"
grep -q "^base_usd: 0" "$out" || fail "another tool's cost reached the budget base" "$(cat "$out")"
python3 - "$bin" <<'PY' || fail "a reader of sessions/ does not skip other tools' rows"
import sys
from importlib.machinery import SourceFileLoader
load = lambda n: SourceFileLoader(n.replace("-", "_"), f"{sys.argv[1]}/executable_{n}").load_module()
lo, hi = "2026-10-01T00:00:00Z", "2026-11-01T00:00:00Z"
assert load("agent-report").load_sessions(lo, hi) == []
assert load("agent-trends").load_sessions("2026-10") == []
assert load("agent-propose").window_rows(lo, hi) == []
assert load("agent-label").window_sessions(30) == []
PY

# A shared store that stops reading part-way is one line, not one per session.
mkdir -p "$tmp/broken/.local/share/opencode"
python3 - "$tmp/broken/.local/share/opencode/opencode.db" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table session_v2 (id text, time_updated int)")
c.executemany("insert into session_v2 values (?, ?)", [(f"ses_{i}", 1791453600000) for i in range(3)])
c.commit()
PY
HOME="$tmp/broken" "$metrics" collect --dry-run --no-enrich --no-claude >"$out" 2>"$err" ||
    fail "a broken store failed the run" "$(cat "$out" "$err")"
[ "$(grep -c "skipped opencode" "$err")" = 1 ] || fail "a broken store is not one line" "$(cat "$err")"

# A rollback-journal database with a writer in a transaction is locked, not
# read around.
python3 - "$tmp/locked" "$metrics" <<'PY' || fail "a locked store was read or not reported once"
import os, sqlite3, subprocess, sys
home, metrics = sys.argv[1:]
d = os.path.join(home, ".vscode-server/data/User/globalStorage/github.copilot-chat")
os.makedirs(d)
c = sqlite3.connect(os.path.join(d, "session-store.db"), isolation_level=None)
c.execute("create table sessions (id text, cwd text, created_at text, updated_at text)")
c.execute("create table turns (session_id text, turn_index int, timestamp text)")
for i in range(3):
    c.execute("insert into sessions values (?, '/x', '2026-10-08T10:00:00Z', '2026-10-08T10:00:00Z')", (f"c{i}",))
c.execute("begin exclusive")
c.execute("update sessions set cwd='/uncommitted'")
r = subprocess.run([metrics, "collect", "--dry-run", "--no-enrich", "--no-claude"],
                   env={**os.environ, "HOME": home}, capture_output=True, text=True)
assert r.returncode == 0, r.stdout + r.stderr
assert r.stderr.count("skipped copilot: OperationalError") == 1, r.stderr
assert "copilot:" not in r.stdout, r.stdout
PY

# A Cursor session kept twice: the copy with more prompts stands, whatever
# --since leaves in the window.
git init -q -b main "$tmp/dupstore"
python3 - "$tmp/dup" <<'PY'
import json, os, sqlite3, sys
T = 1791453600
def copy(rel, created, prompts, mtime=None):
    p = os.path.join(sys.argv[1], rel)
    os.makedirs(os.path.dirname(p))
    c = sqlite3.connect(p)
    c.execute("create table meta (key text, value text)")
    c.execute("create table blobs (id text, data blob)")
    c.execute("insert into meta values ('0', ?)", (json.dumps({"createdAt": created * 1000}),))
    for i in range(prompts):
        c.execute("insert into blobs values (?, ?)", (str(i), json.dumps(
            {"role": "user", "providerOptions": {"cursor": {"requestId": str(i)}}}).encode()))
    c.commit()
    c.close()
    if mtime:
        os.utime(p, (mtime, mtime))
copy(".cursor/acp-sessions/cur-2/store.db", T, 1, T - 40 * 86400)
copy(".cursor/chats/x/cur-2/store.db", T + 100, 0)
PY
dup() { HOME="$tmp/dup" AGENT_METRICS_STORE="$tmp/dupstore" "$metrics" collect --no-push --no-enrich --no-claude \
    --since "$1" >"$out" 2>"$err" || fail "collect failed" "$(cat "$out" "$err")"; }
dup 3
! grep -rq cur-2 "$tmp/dupstore/sessions" 2>/dev/null ||
    fail "the emptier copy was taken because the fuller one is older" "$(cat "$tmp"/dupstore/sessions/*.jsonl)"
dup 90
grep -q '"prompts":1,.*"session_id":"cur-2"' "$tmp"/dupstore/sessions/2026-10.jsonl ||
    fail "the copy with more prompts did not stand" "$(cat "$tmp"/dupstore/sessions/*.jsonl)"

# A second run changes nothing, and --no-claude leaves transcripts alone.
mkdir -p "$fx/.claude/projects/-a"
printf '%s\n' '{"type":"user","timestamp":"2026-10-08T10:00:00Z","message":{"content":"hi"}}' >"$fx/.claude/projects/-a/c1.jsonl"
"$metrics" collect --no-push --no-enrich --no-claude >"$out" 2>"$err" || fail "--no-claude failed" "$(cat "$out" "$err")"
grep -q "^sessions_written: 0" "$out" || fail "a second run rewrote rows" "$(cat "$out")"
"$metrics" collect --no-push --no-enrich >"$out" 2>"$err" || fail "collect failed" "$(cat "$out" "$err")"
grep -q '"session_id":"c1".*"tool":"claude"' "$tmp"/store/sessions/2026-10.jsonl ||
    fail "a Claude row does not name its tool" "$(cat "$out")"

echo "test_agent_tool_sessions_script: OK"
