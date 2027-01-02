"""Session rows for the AI tools other than Claude Code, loaded by agent-metrics.

Every source holds prompts and answers, so a parser copies out only numbers,
timestamps and identifiers, and each string goes through agent-metrics'
`clean_id`. A field the tool does not record is left off the row.
"""
import datetime as dt
import hashlib
import json
import math
import re
import sqlite3
import urllib.parse
from collections import Counter
from pathlib import Path

USAGE = ("input", "output", "cache_read", "cache_write")
# xAI reports cost in ticks of a ten-billionth of a dollar.
GROK_TICKS_PER_USD = 1e10
EARLIEST = dt.datetime(2020, 1, 1, tzinfo=dt.timezone.utc).timestamp()
LATEST = dt.datetime(2100, 1, 1, tzinfo=dt.timezone.utc).timestamp()
# Paths and addresses pass `clean_id`, whose characters allow both: a leading
# `/`, `~`, `./`, `../`, drive letter or `file:`, or an address anywhere.
PATH_OR_ADDRESS = re.compile(r"^(?:[/~]|\.{1,2}/|[A-Za-z]:[\\/]|(?i:file):)|[^\s/@]@[^\s/@]+\.[A-Za-z]{2,}")
# Every session of these comes from one database.
SHARED_STORES = ("opencode", "copilot")
# The columns of an OpenCode session that are read. The others, such as the
# title, are conversation.
OPENCODE_SESSION = ("directory", "version", "parent_id", "model", "cost", "tokens_input", "tokens_output",
                    "tokens_reasoning", "tokens_cache_read", "tokens_cache_write", "time_created")


def num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) and v >= 0 else 0


def clean(am, value):
    return "_invalid" if PATH_OR_ADDRESS.search(str(value)) else am.clean_id(value)


def uncached(total, *cached):
    """Input tokens that missed the cache, or None when no input was recorded."""
    return None if total is None else max(0, num(total) - sum(map(num, cached)))


def added(a, b):
    return None if a is None and b is None else num(a) + num(b)


def finite(v):
    """Without the numbers a sum overflowed: the store refuses them."""
    if not isinstance(v, dict):
        return v
    return {k: finite(x) for k, x in v.items() if not (isinstance(x, float) and not math.isfinite(x))}


def obj(v):
    return v if isinstance(v, dict) else {}


def items(v):
    return v if isinstance(v, list) else []


def text(v):
    return v if isinstance(v, str) else ""


class Session:
    """What one session recorded. `records` names the counters the tool can
    observe, so that an unobservable one is absent rather than zero."""

    def __init__(self, am, tool, session_id, records=()):
        self.am, self.tool, self.session_id = am, tool, str(session_id)
        self.records = set(records)
        self.times, self.prompt_times = [], set()
        self.counts, self.tools, self.mcp = Counter(), Counter(), Counter()
        self.models, self.seq = {}, []
        self.cost = 0.0
        self.cwd = self.entrypoint = self.cli_version = self.population = None

    def time(self, t):
        """Note a record time, given as epoch seconds or ISO text."""
        if isinstance(t, str):
            t = self.am.parse_ts(t)
        if isinstance(t, (int, float)) and not isinstance(t, bool) and EARLIEST < t < LATEST:
            self.times.append(t)
            return t
        return None

    def prompt(self, t=None):
        self.counts["prompts"] += 1
        t = self.time(t)
        if t is not None:
            self.prompt_times.add(t)

    def tool_call(self, name):
        if name:
            self.tools[clean(self.am, name)] += 1

    def command(self, command):
        """Count the git and gh outcomes of a command that succeeded."""
        command = " ".join(map(str, command)) if isinstance(command, list) else text(command)
        for kind, rx in self.am.OUTPUT_CMDS:
            self.counts[kind] += bool(rx.search(command))

    def usage(self, model, calls=0, cost=0.0, **tokens):
        name = clean(self.am, model) if model else "unknown"
        agg = self.models.setdefault(name, {})
        if calls:
            agg["calls"] = agg.get("calls", 0) + calls
        for k, v in tokens.items():
            if v is not None:
                agg[k] = agg.get(k, 0) + num(v)
        if num(cost):
            agg["cost_usd"] = round(agg.get("cost_usd", 0) + cost, 6)
            self.cost += cost

    def model(self, name):
        if name:
            name = clean(self.am, name)
            self.models.setdefault(name, {})
            self.seq.append(name)

    def row(self):
        """The row, or None when no record carried a time."""
        if not self.times:
            return None
        am = self.am
        sid = clean(am, self.session_id)
        if sid.startswith("_"):
            return None
        times = sorted(self.times)
        r = {"schema": am.SCHEMA, "tool": self.tool, "session_id": sid, "started_at": am.iso(times[0])}
        if len(set(times)) > 1:
            active = idle = wait = 0.0
            for prev, cur in zip(times, times[1:]):
                gap = cur - prev
                if gap > am.IDLE_GAP_S:
                    idle += gap
                    wait += gap if cur in self.prompt_times else 0
                else:
                    active += gap
            r.update(ended_at=am.iso(times[-1]), wall_s=round(times[-1] - times[0]),
                     active_s=round(active), idle_s=round(idle))
            if "prompts" in self.records:
                r["wait_human_s"] = round(wait)
        for key in ("entrypoint", "cli_version", "population"):
            if getattr(self, key):
                r[key] = clean(am, getattr(self, key))
        if isinstance(self.cwd, str) and self.cwd:
            repo, r["pipeline"] = am.locate(self.cwd)
            r["repo"] = repo and clean(am, repo)
            r["cwd_hash"] = hashlib.sha256(self.cwd.encode(errors="replace")).hexdigest()[:12]
        for k in self.records:
            if k == "tools":
                r[k] = dict(self.tools)
            elif k == "mcp":
                r[k] = dict(self.mcp)
            else:
                r[k] = self.counts[k]
        if self.models:
            r["models"] = {"main": self.models}
        if self.cost:
            r["cost_usd"] = round(self.cost, 6)
        tok = Counter()
        for agg in self.models.values():
            tok.update({k: agg.get(k, 0) for k in USAGE})
        denom = tok["input"] + tok["cache_read"] + tok["cache_write"]
        cached = any("cache_read" in agg or "cache_write" in agg for agg in self.models.values())
        if cached and denom and math.isfinite(denom):
            r["cache_read_share"] = round(tok["cache_read"] / denom, 4)
        if self.seq:
            r["model_switches"] = sum(1 for a, b in zip(self.seq, self.seq[1:]) if a != b)
        return finite(r)


# ── Sources ──────────────────────────────────────────────────────────────────

def jsonl(path, s):
    with open(path, errors="replace") as fh:
        for line in fh:
            if not line.strip():
                continue
            try:
                d = json.loads(line)
            except (ValueError, RecursionError):
                s.counts["bad_lines"] += 1
                continue
            if isinstance(d, dict):
                yield d


def load_json(value):
    try:
        return obj(json.loads(value))
    except (ValueError, TypeError, RecursionError):
        return {}


def read_json(path):
    try:
        return load_json(Path(path).read_text(errors="replace"))
    except OSError:
        return {}


def wal_of(path):
    # SQLite keeps the log beside the file a link points to.
    return Path(f"{Path(path).resolve()}-wal")


def open_db(path):
    # Reading an idle write-ahead-log database creates its side files, which
    # then stay. `immutable` avoids that by ignoring locks and logs, so it is
    # only for a database the header calls write-ahead-log and that has no log.
    # Any other is read normally, and refuses while a writer holds it.
    target = Path(path).resolve()
    with open(target, "rb") as fh:
        write_ahead = fh.read(19)[18:] == b"\x02"
    idle = "&immutable=1" if write_ahead and not wal_of(target).exists() else ""
    db = sqlite3.connect(f"file:{urllib.parse.quote(str(target))}?mode=ro{idle}", uri=True, timeout=10)
    # Text that is not UTF-8 raises for the session that holds it. The default
    # raises the same error class as a store that cannot be read at all.
    db.text_factory = bytes.decode
    return db


def tables(db):
    return {r[0] for r in db.execute("select name from sqlite_master where type='table'")}


def newest(*paths):
    times = []
    for p in paths:
        try:
            times.append(Path(p).stat().st_mtime)
        except OSError:
            pass
    return max(times, default=0)


def db_newest(path):
    return newest(path, wal_of(path))


# ── Codex ────────────────────────────────────────────────────────────────────

def codex_session(am, path):
    s = Session(am, "codex", Path(path).stem,
                ("prompts", "interrupts", "compactions", "tool_errors", "api_errors", "rate_limits",
                 "commits", "pushes", "prs_created", "tools", "mcp", "bad_lines"))
    model, previous, named = None, None, False
    itemised, old_prompts, old_mcp = False, [], []
    for d in jsonl(path, s):
        kind, p = d.get("type"), obj(d.get("payload"))
        sub = p.get("type")
        ts = s.time(d.get("timestamp"))
        if kind == "session_meta" and not named:
            # A later one describes the thread this one was forked from.
            named = True
            s.session_id = p.get("id") or s.session_id
            s.cwd, s.cli_version = p.get("cwd"), p.get("cli_version")
            origin = text(p.get("originator"))
            s.entrypoint = origin.lower().replace(" ", "-") or None
            s.population = "scripted" if origin == "codex_exec" or p.get("thread_source") == "subagent" \
                else "interactive"
        elif kind == "turn_context":
            model = p.get("model") or model
            s.model(p.get("model"))
        elif kind == "compacted":
            s.counts["compactions"] += 1
        elif kind == "response_item" and sub in ("function_call", "custom_tool_call"):
            s.tool_call(p.get("name"))
        elif sub == "turn_aborted":
            s.counts["interrupts"] += 1
        elif sub == "task_complete" and p.get("error"):
            s.counts["api_errors"] += 1
            s.counts["rate_limits"] += "limit" in text(obj(p["error"]).get("codex_error_info"))
        elif sub == "token_count" and isinstance(p.get("info"), dict):
            total = obj(p["info"].get("total_token_usage"))
            if total == previous:
                continue
            # A forked thread's running total starts with its parent's, so the
            # first reading counts only its own last call.
            u = obj(p["info"].get("last_token_usage"))
            if previous is not None and num(total.get("total_tokens")) >= num(previous.get("total_tokens")):
                u = {k: num(v) - num(previous.get(k)) for k, v in total.items() if isinstance(v, (int, float))}
            previous = total
            cached, written = u.get("cached_input_tokens"), u.get("cache_write_input_tokens")
            s.usage(model, calls=1, input=uncached(u.get("input_tokens"), cached, written),
                    output=u.get("output_tokens"), cache_read=cached, cache_write=written)
        elif sub == "user_message":
            old_prompts.append(ts)
        elif sub == "mcp_tool_call_end":
            old_mcp.append(obj(p.get("invocation")).get("server"))
        elif sub == "item_completed":
            itemised = True
            item = obj(p.get("item"))
            what = item.get("type")
            if what == "UserMessage":
                s.prompt(ts)
            elif what == "CommandExecution":
                if item.get("status") == "failed" or item.get("exit_code") not in (0, None):
                    s.counts["tool_errors"] += 1
                else:
                    s.command(item.get("command"))
            elif what == "McpToolCall":
                if item.get("server"):
                    s.mcp[clean(am, item["server"])] += 1
                s.counts["tool_errors"] += item.get("status") == "failed"
    # Legacy history mode has no completed items, only these events, and none
    # that tells how a command ended.
    if not itemised:
        for ts in old_prompts:
            s.prompt(ts)
        s.mcp.update(clean(am, server) for server in old_mcp if server)
        s.records -= {"tool_errors", "commits", "pushes", "prs_created"}
    return s


def codex(am, home, cutoff):
    seen = set()
    root = home / ".codex"
    for path in sorted([*root.glob("sessions/**/*.jsonl*"), *root.glob("archived_sessions/*.jsonl*")]):
        if path.name in seen or newest(path) < cutoff:
            continue
        seen.add(path.name)
        if path.suffix != ".jsonl":
            yield path.name, None
        else:
            yield path.name, lambda path=path: [codex_session(am, path)]


# ── Grok ─────────────────────────────────────────────────────────────────────

def grok_session(am, d):
    events, updates = d / "events.jsonl", d / "updates.jsonl"
    s = Session(am, "grok", d.name)
    # Each log is the only record of its own counters.
    if events.is_file():
        s.records |= {"interrupts", "tool_errors", "api_errors", "tools", "mcp", "bad_lines"}
    if updates.is_file():
        s.records |= {"prompts", "rate_limits", "commits", "pushes", "prs_created", "bad_lines"}
    summary = read_json(d / "summary.json")
    s.cwd = obj(summary.get("info")).get("cwd")
    s.time(summary.get("created_at"))
    s.population = "scripted" if summary.get("session_kind") == "headless" else "interactive"
    for e in jsonl(events, s) if events.is_file() else ():
        kind = e.get("type")
        s.time(e.get("ts"))
        if kind == "tool_started":
            s.tool_call(e.get("tool_name"))
        elif kind == "tool_completed":
            s.counts["tool_errors"] += e.get("outcome") == "error"
        elif kind == "mcp_tool_call_started" and e.get("server_name"):
            s.mcp[clean(am, e["server_name"])] += 1
        elif kind == "turn_started":
            s.model(e.get("model_id"))
        elif kind == "turn_ended":
            s.counts["api_errors"] += e.get("outcome") == "error"
            s.counts["interrupts"] += e.get("outcome") == "cancelled"
    prompts, commands, turns = set(), {}, []
    for line in jsonl(updates, s) if updates.is_file() else ():
        params = obj(line.get("params"))
        u = obj(params.get("update"))
        ms = obj(params.get("_meta")).get("agentTimestampMs")
        ts = s.time(num(ms) / 1000)
        kind = u.get("sessionUpdate")
        if kind == "user_message_chunk":
            index = obj(u.get("_meta")).get("promptIndex")
            if index not in prompts:
                prompts.add(index)
                s.prompt(ts)
        elif kind == "tool_call":
            command = obj(obj(obj(u.get("_meta")).get("x.ai/tool")).get("input")).get("command")
            if command:
                commands[str(u.get("toolCallId"))] = command
        elif kind == "tool_call_update" and u.get("status") == "completed":
            s.command(commands.pop(str(u.get("toolCallId")), ""))
        elif kind == "turn_completed":
            s.counts["rate_limits"] += u.get("stop_reason") == "rate_limit"
            turns.append(obj(u.get("usage")))
    # usage.json holds the session total; an older session has only its turns.
    total = obj(read_json(d / "usage.json").get("session"))
    for usage in [total] if total else turns:
        for model, u in obj(usage.get("modelUsage")).items():
            u = obj(u)
            cached, written = u.get("cachedReadTokens"), u.get("cacheCreationTokens")
            s.usage(model, calls=num(u.get("modelCalls")),
                    cost=num(u.get("costUsdTicks")) / GROK_TICKS_PER_USD,
                    input=uncached(u.get("inputTokens"), cached, written),
                    output=u.get("outputTokens"), cache_read=cached, cache_write=written)
    signals = read_json(d / "signals.json")
    if "compactionCount" in signals:
        s.records.add("compactions")
        s.counts["compactions"] = num(signals["compactionCount"])
    return s


def grok(am, home, cutoff):
    for d in sorted((home / ".grok/sessions").glob("*/*")):
        if d.is_dir() and newest(d / "events.jsonl", d / "updates.jsonl", d / "summary.json") >= cutoff:
            yield d.name, lambda d=d: [grok_session(am, d)]


# ── OpenCode ─────────────────────────────────────────────────────────────────

def opencode_tool(s, name, state):
    s.tool_call(name)
    failed = state.get("status") == "error"
    s.counts["tool_errors"] += failed
    code = obj(state.get("metadata")).get("exit")
    if name in ("bash", "shell") and not failed and code in (0, None):
        s.command(obj(state.get("input")).get("command"))


def opencode_usage(s, model, tokens, calls):
    cache = obj(tokens.get("cache"))
    s.usage(model, calls=calls, input=tokens.get("input"),
            output=added(tokens.get("output"), tokens.get("reasoning")),
            cache_read=cache.get("read"), cache_write=cache.get("write"))


def opencode_messages(s, db, table, sid):
    """Feed one session's messages in; returns the tokens they account for."""
    seen = Counter()
    if table == "session_v2":
        query = "select type, time_created, data from session_message where session_id=? order by seq"
    else:
        query = ("select json_extract(data,'$.role'), time_created, data from message"
                 " where session_id=? and json_valid(data) order by time_created")
    for kind, created, raw in db.execute(query, (sid,)):
        ts = num(created) / 1000
        d = load_json(raw)
        if not d:
            s.counts["bad_lines"] += 1
        elif kind == "user":
            s.prompt(ts)
        elif kind == "compaction":
            s.time(ts)
            s.counts["compactions"] += 1
        elif kind == "assistant":
            s.time(ts)
            model = obj(d.get("model")).get("id") or obj(d.get("model")).get("modelID") or d.get("modelID")
            s.model(model)
            s.counts["api_errors"] += bool(d.get("error"))
            tokens = obj(d.get("tokens"))
            if tokens:
                opencode_usage(s, model, tokens, 1)
                cache = obj(tokens.get("cache"))
                seen.update({k: num(tokens.get(k)) for k in ("input", "output", "reasoning")})
                seen.update(read=num(cache.get("read")), write=num(cache.get("write")))
            for part in items(d.get("content")):
                if obj(part).get("type") == "tool":
                    opencode_tool(s, part.get("name"), obj(part.get("state")))
    if table == "session":
        query = "select data from part where session_id=? and json_valid(data)" \
                " and json_extract(data,'$.type') in ('tool','compaction')"
        for (raw,) in db.execute(query, (sid,)):
            part = load_json(raw)
            if part.get("type") == "tool":
                opencode_tool(s, part.get("tool"), obj(part.get("state")))
            else:
                s.counts["compactions"] += 1
    return seen


def opencode_session(am, path, table, sid):
    db = open_db(path)
    try:
        have = {c[1] for c in db.execute(f"pragma table_info({table})")}
        columns = [c for c in OPENCODE_SESSION if c in have]
        r = dict(zip(columns, db.execute(f"select {','.join(columns)} from {table} where id=?", (sid,)).fetchone()))
        s = Session(am, "opencode", sid,
                    ("prompts", "compactions", "tool_errors", "api_errors",
                     "commits", "pushes", "prs_created", "tools", "bad_lines"))
        s.cwd, s.cli_version = r.get("directory"), r.get("version")
        if r.get("parent_id"):
            s.population = "scripted"
        s.time(num(r.get("time_created")) / 1000)
        seen = opencode_messages(s, db, table, sid)
        # The session's own totals also cover calls no message carries, such as
        # compaction, so the difference goes to the session's model.
        columns = {"input": "tokens_input", "output": "tokens_output", "reasoning": "tokens_reasoning",
                   "read": "tokens_cache_read", "write": "tokens_cache_write"}
        rest = {k: max(0, num(r[c]) - seen[k]) for k, c in columns.items() if r.get(c) is not None}
        if any(rest.values()):
            model = load_json(r.get("model")).get("id") or (s.seq[-1] if s.seq else None)
            opencode_usage(s, model, {**rest, "cache": rest}, 0)
        s.cost = float(num(r.get("cost")))
        return [s]
    finally:
        db.close()


def opencode(am, home, cutoff):
    path = home / ".local/share/opencode/opencode.db"
    if not path.is_file():
        return
    db = open_db(path)
    try:
        have, found = tables(db), {}
        # The newer table wins: it holds the migrated copy of an older session.
        for table in ("session", "session_v2"):
            if table in have:
                # As bytes, so that one bad id cannot end the listing.
                for (sid,) in db.execute(f"select cast(id as blob) from {table} where time_updated >= ?",
                                         (int(cutoff * 1000),)):
                    found[sid or b""] = table
    finally:
        db.close()
    for sid, table in sorted(found.items()):
        yield sid.decode(errors="replace"), lambda sid=sid, table=table: opencode_session(am, path, table, sid.decode())


# ── Antigravity ──────────────────────────────────────────────────────────────

def varint(buf, i):
    value = shift = 0
    while True:
        byte = buf[i]
        i += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, i
        shift += 7


def proto(buf):
    """Field number to first value of one protobuf message; the schema is not
    published, so the numbers used below were read off local conversations."""
    out, i = {}, 0
    buf = buf if isinstance(buf, bytes) else b""
    while i < len(buf):
        key, i = varint(buf, i)
        field, wire = key >> 3, key & 7
        if wire == 0:
            value, i = varint(buf, i)
        elif wire in (1, 2, 5):
            size = 8 if wire == 1 else 4
            if wire == 2:
                size, i = varint(buf, i)
            value, i = buf[i:i + size], i + size
        else:
            raise ValueError("wire type")
        if i > len(buf):
            raise ValueError("truncated")
        out.setdefault(field, value)
    return out


USER_INPUT_STEP, FROM_USER, STEP_ERROR = 14, 4, 7


def antigravity_session(am, path):
    s = Session(am, "antigravity", path.stem, ("prompts", "tool_errors", "tools", "mcp", "bad_lines"))
    s.cwd = read_json(path.with_suffix(".meta")).get("cwd")
    db = open_db(path)
    try:
        for kind, status, raw in db.execute("select step_type, status, metadata from steps order by idx"):
            try:
                meta = proto(raw)
                ts = num(proto(meta.get(1)).get(1))
                name = proto(meta.get(4)).get(2, b"")
                name = name.decode(errors="replace") if isinstance(name, bytes) else ""
            except (ValueError, IndexError):
                s.counts["bad_lines"] += 1
                continue
            if kind == USER_INPUT_STEP and meta.get(3) == FROM_USER:
                s.prompt(ts)
                continue
            s.time(ts)
            if name:
                s.tool_call(name)
                s.counts["tool_errors"] += status == STEP_ERROR
                parts = name.split("_", 2)
                if parts[0] == "mcp" and len(parts) == 3:
                    s.mcp[clean(am, parts[1])] += 1
        for (raw,) in db.execute("select data from gen_metadata order by idx"):
            try:
                gen = proto(proto(raw).get(1))
                u = proto(gen.get(4))
                model = gen.get(19, b"")
                model = model.decode(errors="replace") if isinstance(model, bytes) else ""
            except (ValueError, IndexError):
                s.counts["bad_lines"] += 1
                continue
            s.model(model)
            if u:
                s.usage(model, calls=1, input=u.get(2), output=u.get(3),
                        cache_write=u.get(4), cache_read=u.get(5))
    finally:
        db.close()
    return s


def antigravity(am, home, cutoff):
    seen = set()
    for pattern in (".t3/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db",
                    ".gemini/antigravity/conversations/*.db"):
        for path in sorted(home.glob(pattern)):
            if path.stem not in seen and db_newest(path) >= cutoff:
                seen.add(path.stem)
                yield path.stem, lambda path=path: [antigravity_session(am, path)]


# ── Cursor ───────────────────────────────────────────────────────────────────

def cursor_session(am, path):
    """Cursor stores no per-message time, tokens or model."""
    s = Session(am, "cursor", path.parent.name, ("prompts", "tools"))
    s.cwd = read_json(path.parent / "meta.json").get("cwd")
    db = open_db(path)
    try:
        for (value,) in db.execute("select value from meta"):
            try:
                meta = load_json(bytes.fromhex(value))
            except (ValueError, TypeError):
                meta = load_json(value)
            s.time(num(meta.get("createdAt")) / 1000)
        # Blobs that are not JSON are the tree that links the messages.
        for (raw,) in db.execute("select data from blobs"):
            d = load_json(raw)
            if d.get("role") == "user" and "requestId" in obj(obj(d.get("providerOptions")).get("cursor")):
                s.counts["prompts"] += 1
            elif d.get("role") == "assistant":
                for part in items(d.get("content")):
                    if obj(part).get("type") == "tool-call":
                        s.tool_call(part.get("toolName"))
    finally:
        db.close()
    return s


def fullest_copy(am, paths, cutoff):
    """One of the places a session is kept. The window is applied after the
    choice, so that --since never decides which copy makes the row."""
    def fullness(found):
        s, path = found
        return s.counts["prompts"], max(s.times, default=0), sum(s.tools.values()), db_newest(path)

    s, path = max(((cursor_session(am, p), p) for p in paths), key=fullness)
    return [s] if db_newest(path) >= cutoff else []


def cursor(am, home, cutoff):
    copies = {}
    for path in sorted([*home.glob(".cursor/acp-sessions/*/store.db"), *home.glob(".cursor/chats/*/*/store.db")]):
        copies.setdefault(path.parent.name, []).append(path)
    for sid, paths in copies.items():
        if any(db_newest(p) >= cutoff for p in paths):
            yield sid, lambda paths=paths: fullest_copy(am, paths, cutoff)


# ── Pi ───────────────────────────────────────────────────────────────────────

def pi_usage(s, model, u, calls):
    cost = num(obj(u.get("cost")).get("total"))
    s.usage(model, calls=calls, cost=cost, input=u.get("input"), output=u.get("output"),
            cache_read=u.get("cacheRead"), cache_write=u.get("cacheWrite"))


def pi_session(am, path):
    s = Session(am, "pi", path.stem,
                ("prompts", "interrupts", "compactions", "tool_errors", "api_errors",
                 "commits", "pushes", "prs_created", "tools", "bad_lines"))
    model, commands = None, {}
    for d in jsonl(path, s):
        kind = d.get("type")
        ts = s.time(d.get("timestamp"))
        if kind == "session":
            s.session_id, s.cwd = d.get("id") or s.session_id, d.get("cwd")
        elif kind == "compaction":
            s.counts["compactions"] += 1
            if isinstance(d.get("usage"), dict):
                pi_usage(s, model, d["usage"], 1)
        elif kind == "message":
            m = obj(d.get("message"))
            role = m.get("role")
            if role == "user":
                s.prompt(ts)
            elif role == "toolResult":
                failed = m.get("isError") is True
                s.counts["tool_errors"] += failed
                command = commands.pop(str(m.get("toolCallId")), "")
                if not failed:
                    s.command(command)
            elif role == "assistant":
                model = m.get("model") or model
                s.model(m.get("model"))
                s.counts["api_errors"] += m.get("stopReason") == "error"
                s.counts["interrupts"] += m.get("stopReason") == "aborted"
                pi_usage(s, model, obj(m.get("usage")), 1)
                for part in items(m.get("content")):
                    if obj(part).get("type") == "toolCall":
                        s.tool_call(part.get("name"))
                        if part.get("name") == "bash":
                            commands[str(part.get("id"))] = obj(part.get("arguments")).get("command")
    return s


def pi(am, home, cutoff):
    for path in sorted((home / ".pi/agent/sessions").glob("*/*.jsonl")):
        if newest(path) >= cutoff:
            yield path.name, lambda path=path: [pi_session(am, path)]


# ── Muse ─────────────────────────────────────────────────────────────────────

def muse_models(am, home):
    path = home / ".local/share/muse/session-index.db"
    if not path.is_file():
        return {}
    try:
        db = open_db(path)
        try:
            rows = db.execute("select cast(session_id as blob), cast(model_id as blob) from sessions")
            return {(sid or b"").decode(errors="replace"): (model or b"").decode(errors="replace")
                    for sid, model in rows}
        finally:
            db.close()
    except sqlite3.Error as e:
        am.log(f"skipped muse model index: {type(e).__name__}")
        return {}


def muse_session(am, path, models):
    """No local Muse session has reached a model reply, so where it would put
    token counts is unknown and none are read."""
    s = Session(am, "muse", path.parent.name, ("prompts", "api_errors", "bad_lines"))
    for d in jsonl(path, s):
        at = num(d.get("recorded_at"))
        # The unit is not documented; scale down to seconds.
        while at > LATEST:
            at /= 1000
        ts = s.time(at)
        kind, p = d.get("payload_type"), obj(d.get("payload"))
        s.cwd = s.cwd or obj(p.get("record")).get("workspace_root")
        if kind == "runtime.user_intent.accepted":
            s.prompt(ts)
        elif obj(p.get("event")).get("kind") == "model_failure_terminal_intent":
            s.counts["api_errors"] += 1
    s.model(models.get(path.parent.name))
    return s


def muse(am, home, cutoff):
    models = muse_models(am, home)
    for path in sorted((home / ".local/share/muse/sessions").glob("*/*/*/*/session.jsonl")):
        if newest(path) >= cutoff:
            yield path.parent.name, lambda path=path: [muse_session(am, path, models)]


# ── Qwen ─────────────────────────────────────────────────────────────────────

def qwen_session(am, path):
    """As with Muse, no local session has a model reply to read usage from."""
    s = Session(am, "qwen", path.stem, ("prompts", "api_errors", "bad_lines"))
    for d in jsonl(path, s):
        ts = s.time(d.get("timestamp"))
        s.session_id = d.get("sessionId") or s.session_id
        s.cwd, s.cli_version = d.get("cwd") or s.cwd, d.get("version") or s.cli_version
        event = obj(obj(d.get("systemPayload")).get("uiEvent"))
        if d.get("type") == "user" and not d.get("subtype"):
            s.prompt(ts)
        elif event.get("event.name") == "qwen-code.api_error":
            s.counts["api_errors"] += 1
            s.model(event.get("model"))
    return s


def qwen(am, home, cutoff):
    for path in sorted((home / ".qwen/projects").glob("*/chats/*.jsonl")):
        if newest(path) >= cutoff:
            yield path.name, lambda path=path: [qwen_session(am, path)]


# ── Copilot Chat ─────────────────────────────────────────────────────────────

def copilot_session(am, path, sid):
    """Only ids and times are selected; the other columns are conversation."""
    db = open_db(path)
    try:
        s = Session(am, "copilot", sid, ("prompts",))
        s.cwd, created, updated = db.execute(
            "select cwd, created_at, updated_at from sessions where id=?", (sid,)).fetchone()
        s.time(sql_time(created))
        s.time(sql_time(updated))
        for (stamp,) in db.execute("select timestamp from turns where session_id=? order by turn_index", (sid,)):
            s.prompt(sql_time(stamp))
        return [s]
    finally:
        db.close()


def sql_time(v):
    """SQLite's own timestamps are UTC with no zone written."""
    try:
        t = dt.datetime.fromisoformat(str(v).replace("Z", "+00:00"))
    except ValueError:
        return None
    return (t if t.tzinfo else t.replace(tzinfo=dt.timezone.utc)).timestamp()


def copilot(am, home, cutoff):
    path = home / ".vscode-server/data/User/globalStorage/github.copilot-chat/session-store.db"
    if not path.is_file() or db_newest(path) < cutoff:
        return
    db = open_db(path)
    try:
        ids = [r[0] or b"" for r in db.execute("select cast(id as blob) from sessions")]
    finally:
        db.close()
    for sid in ids:
        yield sid.decode(errors="replace"), lambda sid=sid: copilot_session(am, path, sid.decode())


SOURCES = (codex, grok, opencode, antigravity, cursor, pi, muse, qwen, copilot)


def collect(am, home, since_days):
    """Rows of every session changed inside the window. Nothing here may fail
    the run. A log line names the tool and the error type only: an error's
    message can quote the file. Returns the rows and how many sessions were
    skipped."""
    cutoff = am.now().timestamp() - since_days * 86400
    rows, skipped = [], 0
    for source in SOURCES:
        tool = source.__name__
        try:
            for name, parse in source(am, home, cutoff):
                if parse is None:
                    am.log(f"skipped {tool} session {clean(am, name)}: unreadable format")
                    skipped += 1
                    continue
                try:
                    rows += [r for r in (s.row() for s in parse()) if r]
                except sqlite3.Error as e:
                    if tool in SHARED_STORES:
                        am.log(f"skipped {tool}: {type(e).__name__}")
                        break
                    am.log(f"skipped {tool} session {clean(am, name)}: {type(e).__name__}")
                    skipped += 1
                except Exception as e:
                    am.log(f"skipped {tool} session {clean(am, name)}: {type(e).__name__}")
                    skipped += 1
        except Exception as e:
            am.log(f"skipped {tool}: {type(e).__name__}")
    return one_per_session(rows), skipped


def one_per_session(rows):
    """A session can be kept in two places. Taking both would replace its row
    with the other copy's on every run, so the fullest one stands."""
    def fullness(r):
        return (r.get("prompts", 0), r.get("ended_at") or r["started_at"], sum(r.get("tools", {}).values()),
                json.dumps(r, sort_keys=True))

    best = {}
    for r in sorted(rows, key=fullness):
        best[r["tool"], r["session_id"]] = r
    return list(best.values())
