#!/usr/bin/env python3
"""Turn a small JSON file into one self-contained HTML picture.

Templates: decision, plan, compare, status. Standard library only, no network.
"""

import argparse
import difflib
import html
import json
import sys
import zipfile
from pathlib import Path

SKILL_NAME = "visual-explainer"


class InputError(Exception):
    """A problem with what the caller gave us; the message is the whole report."""


# ---------------------------------------------------------------- field rules
#
# Every template is described once, as data. A rule checks a value and names the
# field path in its error, so the renderers below can trust what they read.


def text(limit, required=False):
    def check(value, path):
        if not isinstance(value, str) or not value.strip():
            raise InputError(f"{path}: must be non-empty text")
        if len(value) > limit:
            raise InputError(f"{path}: {len(value)} characters, the limit is {limit}")
        try:
            value.encode("utf-8")
        except UnicodeEncodeError:
            raise InputError(f"{path}: contains a broken character")

    check.required = required
    return check


def choice(*allowed, required=False):
    def check(value, path):
        if value not in allowed:
            raise InputError(f"{path}: must be one of {', '.join(allowed)}")

    check.required = required
    return check


def flag():
    def check(value, path):
        if not isinstance(value, bool):
            raise InputError(f"{path}: must be true or false")

    check.required = False
    return check


def listing(item, most, required=False):
    def check(value, path):
        if not isinstance(value, list) or not value:
            raise InputError(f"{path}: must be a non-empty list")
        if len(value) > most:
            raise InputError(f"{path}: {len(value)} entries, the limit is {most}")
        for index, entry in enumerate(value):
            item(entry, f"{path}[{index}]")

    check.required = required
    return check


def record(fields, required=False):
    def check(value, path):
        prefix = f"{path}." if path else ""
        if not isinstance(value, dict):
            raise InputError(f"{path or 'input'}: must be an object {{...}}")
        for key in value:
            if key not in fields:
                near = difflib.get_close_matches(key, fields, 1)
                hint = f" (did you mean '{near[0]}'?)" if near else ""
                raise InputError(f"{prefix}{key}: unknown field{hint}")
        for key, rule in fields.items():
            if key in value:
                rule(value[key], prefix + key)
            elif rule.required:
                raise InputError(f"{prefix}{key}: missing required field")

    check.required = required
    return check


def row(*columns, needed):
    """A fixed-order list such as [what, value, tone]; trailing columns may be left out."""

    def check(value, path):
        names = ", ".join(name for name, _ in columns)
        if not isinstance(value, list) or not needed <= len(value) <= len(columns):
            raise InputError(f"{path}: must be a list [{names}] with at least {needed} entries")
        for entry, (name, rule) in zip(value, columns):
            rule(entry, f"{path}.{name}")

    check.required = False
    return check


TONES = ("good", "warn", "bad", "info", "vio", "none")
PROGRESS = ("done", "now", "next")

HEADER = {
    "title": text(90, required=True),
    "sub": text(220),
    "tags": listing(record({"text": text(32, True), "tone": choice(*TONES)}), 4),
}
NOTES = listing(
    record({"tone": choice(*TONES), "title": text(40, True), "text": text(260, True)}), 4
)
CHANGE_ROW = row(("what", text(70)), ("value", text(32)), ("tone", choice(*TONES, "")), needed=2)

TEMPLATES = {
    "decision": {
        "title": HEADER["title"],
        "sub": HEADER["sub"],
        "no": text(24),
        "team": text(32),
        "tag": text(32),
        "live": flag(),
        "advice": choice("yes", "wait", "no", required=True),
        "advice_text": text(160, required=True),
        "risk": choice("low", "medium", "high", required=True),
        "notice": text(40),
        "undo_short": text(40),
        "checked": text(40),
        "steps": listing(
            row(("state", choice(*PROGRESS)), ("label", text(20)), ("text", text(70)), needed=3), 6
        ),
        "before_title": text(32),
        "after_title": text(32),
        "before": listing(CHANGE_ROW, 6),
        "after": listing(CHANGE_ROW, 6),
        "worst": text(260),
        "undo": text(260),
        "unproven": text(260),
        "your_part": text(260),
    },
    "plan": {
        **HEADER,
        "items": listing(
            record(
                {
                    "when": text(24, True),
                    "title": text(60, True),
                    "detail": text(180),
                    "status": choice(*PROGRESS),
                    "needs": text(32),
                }
            ),
            14,
            required=True,
        ),
        "notes": NOTES,
    },
    "compare": {
        **HEADER,
        "before_title": text(32),
        "after_title": text(32),
        "rows": listing(
            record(
                {
                    "what": text(60, True),
                    "before": text(90, True),
                    "after": text(90, True),
                    "before_tone": choice(*TONES),
                    "after_tone": choice(*TONES),
                }
            ),
            10,
            required=True,
        ),
        "notes": NOTES,
    },
    "status": {
        **HEADER,
        "summary": record({"tone": choice(*TONES, required=True), "text": text(160, True)}),
        "stats": listing(
            record({"label": text(24, True), "value": text(16, True), "tone": choice(*TONES)}), 4
        ),
        "items": listing(
            record(
                {
                    "name": text(60, True),
                    "state": choice("done", "working", "waiting", "blocked", "failed", required=True),
                    "note": text(160),
                }
            ),
            14,
            required=True,
        ),
        "notes": NOTES,
    },
}

# ------------------------------------------------------------- example inputs
# Invented content only.

EXAMPLES = {
    "decision": {
        "no": "Card 1",
        "team": "Garden club site",
        "tag": "Test site only",
        "live": False,
        "title": "Send the weekly plant reminder by email?",
        "sub": "Members ask for it. Today they have to open the site to see what needs water.",
        "advice": "yes",
        "advice_text": "My advice: yes. It is small and easy to switch off.",
        "risk": "low",
        "notice": "One email a week",
        "undo_short": "One switch",
        "checked": "A second reviewer",
        "steps": [
            ["done", "The ask", "Members want a reminder"],
            ["done", "Build", "Email works on a copy of the site"],
            ["now", "Now", "Your yes or no"],
            ["next", "Later", "Send to all members"],
        ],
        "before_title": "Today",
        "after_title": "After your yes",
        "before": [
            ["Reminder to water", "None", "bad"],
            ["Where to look", "The site", "warn"],
        ],
        "after": [
            ["Reminder to water", "Every Monday", "good"],
            ["Where to look", "Your inbox", "good"],
        ],
        "worst": "A member gets the email twice. We switch it off and fix it.",
        "undo": "Turn off the weekly switch. Nothing else changes.",
        "unproven": "It has not been sent to a large list yet.",
        "your_part": "Nothing after your yes.",
    },
    "plan": {
        "title": "Moving the club library to the new shelf system",
        "sub": "One step a week, so a problem is easy to trace.",
        "tags": [{"text": "3 weeks", "tone": "info"}],
        "items": [
            {"when": "Mon 3 May", "title": "Count the books", "status": "done"},
            {
                "when": "Mon 10 May",
                "title": "Label the shelves",
                "detail": "Two people, one afternoon.",
                "status": "now",
                "needs": "2 helpers",
            },
            {
                "when": "Mon 17 May",
                "title": "Move the books",
                "detail": "The library is closed for the day.",
                "needs": "Your yes",
            },
        ],
        "notes": [{"tone": "warn", "title": "If a week slips", "text": "Later dates move with it."}],
    },
    "compare": {
        "title": "Booking a room: before and after",
        "before_title": "Paper sheet",
        "after_title": "Online form",
        "rows": [
            {
                "what": "Who can book",
                "before": "Whoever is in the building",
                "after": "Any member, from anywhere",
                "before_tone": "warn",
                "after_tone": "good",
            },
            {
                "what": "Double bookings",
                "before": "Happen now and then",
                "after": "The form refuses them",
                "before_tone": "bad",
                "after_tone": "good",
            },
            {"what": "Cost", "before": "Nothing", "after": "Nothing"},
        ],
    },
    "status": {
        "title": "Spring fair: where we are",
        "summary": {"tone": "warn", "text": "On track, except the tent."},
        "stats": [
            {"label": "Tasks done", "value": "7 of 12", "tone": "good"},
            {"label": "Days left", "value": "9", "tone": "info"},
        ],
        "items": [
            {"name": "Posters", "state": "done"},
            {"name": "Food stall", "state": "working", "note": "Menu is being priced."},
            {"name": "Music", "state": "waiting", "note": "The band answers on Friday."},
            {"name": "Tent", "state": "blocked", "note": "The rental shop has none left."},
            {"name": "Card reader", "state": "failed", "note": "The test payment did not go through."},
        ],
    },
}

# ------------------------------------------------------------------ rendering

ICONS = {
    "check": '<path d="M20 6 9 17l-5-5"/>',
    "x": '<path d="M6 6l12 12M18 6 6 18"/>',
    "wait": '<path d="M9 5v14M15 5v14"/>',
    "arrow": '<path d="M5 12h14M13 6l6 6-6 6"/>',
    "alert": '<path d="M12 3 2 20h20z"/><path d="M12 10v4M12 17h.01"/>',
    "info": '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/>',
    "star": '<path d="M12 4v16M4 12h16M6.5 6.5l11 11M17.5 6.5l-11 11"/>',
    "dot": '<circle cx="12" cy="12" r="4"/>',
    "help": '<circle cx="12" cy="12" r="9"/><path d="M9.5 9a2.5 2.5 0 1 1 3.5 2.3c-.7.3-1 .9-1 1.7M12 17h.01"/>',
    "clock": '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
    "undo": '<path d="M9 14 4 9l5-5"/><path d="M4 9h10a6 6 0 0 1 0 12h-3"/>',
    "eye": '<path d="M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
    "shield": '<path d="M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6z"/>',
}

# Each tone has its own shape, so the meaning survives without colour.
TONE_ICON = {"good": "check", "warn": "alert", "bad": "x", "info": "info", "vio": "star", "none": "dot"}
TONE_WORD = {"good": "good", "warn": "watch", "bad": "problem", "info": "note", "vio": "new", "none": ""}
ITEM_STATE = {
    "done": ("good", "check", "Done"),
    "working": ("info", "arrow", "Working"),
    "waiting": ("warn", "wait", "Waiting"),
    "blocked": ("bad", "alert", "Blocked"),
    "failed": ("bad", "x", "Failed"),
}
PLAN_STATE = {
    "done": ("good", "check", "Done"),
    "now": ("warn", "arrow", "Now"),
    "next": ("info", "clock", "Next"),
}

CSS = """
:root{color-scheme:light dark;
--fg:var(--foreground,light-dark(#1a1f2b,#e9ecf3));--mut:color-mix(in srgb,var(--fg) 76%,transparent);
--line:var(--border,light-dark(#dde2ec,#2a3040));--good:light-dark(#08643d,#4ade9c);--warn:light-dark(#7e4a00,#fbbf4d);
--bad:light-dark(#a6221b,#ff9a91);--info:light-dark(#1d4cac,#9cbeff);--vio:light-dark(#5c33ad,#c9b0ff);--r:var(--radius,10px)}
:root[data-theme="light"]{color-scheme:light}:root[data-theme="dark"]{color-scheme:dark}
*{box-sizing:border-box}
body{margin:0;font:14px/1.5 var(--font-sans,system-ui,sans-serif);color:var(--fg);overflow-wrap:anywhere}
h1,h2,h3,p,ul{margin:0;padding:0}ul{list-style:none}svg{flex:none}
.sr{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%);white-space:nowrap}
.good{--c:var(--good)}.warn{--c:var(--warn)}.bad{--c:var(--bad)}.info{--c:var(--info)}.vio{--c:var(--vio)}.none{--c:var(--fg)}
.hero{padding:20px;border-radius:calc(var(--r) + 4px);
background:linear-gradient(120deg,color-mix(in srgb,var(--info) 13%,transparent),color-mix(in srgb,var(--vio) 12%,transparent))}
h1{font-size:22px;line-height:1.25;text-wrap:balance}.hero p{margin-top:6px;color:var(--mut)}
.tags{display:flex;flex-wrap:wrap;gap:8px;margin-bottom:12px}
.pill{display:inline-flex;gap:6px;align-items:center;max-width:100%;padding:3px 10px;border-radius:14px;font-size:12px;font-weight:600;
color:var(--c);background:color-mix(in srgb,var(--c) 11%,transparent)}
.callout{display:flex;gap:10px;align-items:flex-start;margin-top:14px;font-weight:600;color:var(--c)}.callout span{color:var(--fg)}
h2{font-size:15px;margin:24px 0 10px}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(140px,1fr));gap:10px;margin-top:12px}
.tile{min-width:0;padding:12px;border-radius:var(--r);background:color-mix(in srgb,var(--c) 9%,transparent)}
.tile small{display:flex;gap:6px;align-items:center;color:var(--c);font-weight:600;font-size:12px}
.tile strong{display:block;font-size:16px;margin-top:6px;line-height:1.3}
.meter{display:flex;gap:4px;margin-top:9px}.meter i{height:6px;flex:1;border-radius:9px;border:1px solid var(--c)}.meter i.on{background:var(--c)}
.steps{display:grid;grid-auto-flow:column;grid-auto-columns:minmax(0,1fr);gap:10px}
.steps li{position:relative;min-width:0;font-size:13px;line-height:1.4}
.steps li::before{content:"";position:absolute;left:24px;right:-10px;top:11px;height:2px;background:var(--line)}
.steps li:last-child::before{display:none}.steps li.done::before{background:var(--good)}
.dot{display:grid;place-items:center;width:24px;height:24px;border-radius:50%;position:relative;color:light-dark(#fff,#10141d)}
.done .dot{background:var(--good)}.now .dot{background:var(--warn)}.next .dot{box-shadow:inset 0 0 0 2px var(--mut)}
.steps small{display:block;margin-top:6px;color:var(--mut);font-size:12px}.steps .now small{color:var(--warn);font-weight:600}
.pair{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:12px}
.lane{min-width:0;padding:14px;border-radius:var(--r);border:1px solid var(--line)}
.lane.after{border-color:var(--good)}
h3{font-size:13px;font-weight:600;display:flex;gap:8px;align-items:center;margin-bottom:8px}
.flow{display:grid;grid-template-columns:minmax(0,1fr) auto minmax(0,1fr);gap:8px;align-items:center;padding:5px 0}
.flow>svg{color:var(--mut)}.flow .pill{justify-self:end}
.notes{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:12px;margin-top:16px}
.note{min-width:0;padding:14px;border-radius:var(--r);background:color-mix(in srgb,var(--c) 8%,transparent)}
.note h3{color:var(--c);margin-bottom:4px}
.cal li,.list li{display:grid;gap:6px 14px;align-items:start;margin-bottom:8px;padding:12px 14px;border-radius:var(--r);
background:color-mix(in srgb,var(--c) 8%,transparent)}
.cal li{grid-template-columns:104px minmax(0,1fr) minmax(0,auto)}.list li{grid-template-columns:116px minmax(0,1fr)}
.cal time{font-weight:700;color:var(--c)}.cal p,.list p{color:var(--mut)}
.side{display:flex;flex-direction:column;gap:6px;align-items:flex-end;min-width:0}.list .pill{justify-self:start}
.cmp{display:grid;grid-template-columns:minmax(0,3fr) minmax(0,4fr) minmax(0,4fr);gap:8px 12px;align-items:start;
padding:10px 0;border-bottom:1px solid var(--line)}
.cmp.head{font-weight:700;padding-top:0}.cmp>div{min-width:0}.cmp .label{display:none;font-size:12px;color:var(--mut)}
.cmp .pill{font-size:13px}
@media(max-width:600px){
h1{font-size:19px}.tiles{grid-template-columns:repeat(auto-fit,minmax(130px,1fr))}
.pair,.notes{grid-template-columns:minmax(0,1fr)}
.steps{grid-auto-flow:row;gap:0}.steps li{padding:0 0 14px 36px;min-height:38px}
.steps li::before{left:11px;right:auto;top:24px;bottom:0;width:2px;height:auto}.dot{position:absolute;left:0}.steps small{margin-top:2px}
.cal li,.list li,.cmp{grid-template-columns:minmax(0,1fr)}.side{align-items:flex-start}
.cmp.head{display:none}.cmp .label{display:block}}
"""


def e(value):
    return html.escape(str(value), quote=True)


def icon(name, size=16):
    return (
        f'<svg width="{size}" height="{size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" '
        f'stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{ICONS[name]}</svg>'
    )


def pill(label, tone="none", symbol=None):
    word = TONE_WORD[tone]
    spoken = f'<span class="sr">{word}: </span>' if word else ""
    return f'<span class="pill {tone}">{icon(symbol or TONE_ICON[tone], 13)}{spoken}<span>{e(label)}</span></span>'


def hero(data, tags, extra=""):
    tag_row = f'<div class="tags">{"".join(tags)}</div>' if tags else ""
    sub = f"<p>{e(data['sub'])}</p>" if "sub" in data else ""
    return f'<header class="hero">{tag_row}<h1>{e(data["title"])}</h1>{sub}{extra}</header>'


def header_tags(data):
    return [pill(tag["text"], tag.get("tone", "none")) for tag in data.get("tags", [])]


def callout(tone, message, symbol=None):
    return f'<div class="callout {tone}">{icon(symbol or TONE_ICON[tone], 20)}<span>{e(message)}</span></div>'


def note(tone, title, body, symbol=None):
    return (
        f'<section class="note {tone}"><h3>{icon(symbol or TONE_ICON[tone])}{e(title)}</h3>'
        f"<p>{e(body)}</p></section>"
    )


def note_grid(cards):
    return f'<div class="notes">{"".join(cards)}</div>' if cards else ""


def plain_notes(data):
    return note_grid([note(n.get("tone", "info"), n["title"], n["text"]) for n in data.get("notes", [])])


def tile(tone, label, value, symbol, extra=""):
    return (
        f'<div class="tile {tone}"><small>{icon(symbol, 15)}{e(label)}</small>'
        f"<strong>{e(value)}</strong>{extra}</div>"
    )


def lane(title, rows, css_class, symbol):
    body = ""
    for what, value, *tone in rows:
        body += (
            f'<div class="flow"><span>{e(what)}</span>{icon("arrow")}'
            f'{pill(value, (tone[0] if tone else "") or "none")}</div>'
        )
    return f'<section class="lane {css_class}"><h3>{icon(symbol)}{e(title)}</h3>{body}</section>'


def render_decision(d):
    tags = []
    if "no" in d:
        tags.append(pill(d["no"], "info"))
    if "team" in d:
        tags.append(pill(d["team"], "vio"))
    if "live" in d or "tag" in d:
        live = d.get("live")
        default = "Changes the live site" if live else "Nothing live changes"
        tone = "info" if live is None else "bad" if live else "good"
        tags.append(pill(d.get("tag", default), tone))

    advice_tone, advice_icon = {"yes": ("good", "check"), "wait": ("warn", "wait"), "no": ("bad", "x")}[d["advice"]]
    out = hero(d, tags, callout(advice_tone, d["advice_text"], advice_icon))

    level = ("low", "medium", "high").index(d["risk"])
    meter = "".join('<i class="on"></i>' if i <= level else "<i></i>" for i in range(3))
    tiles = [
        tile(("good", "warn", "bad")[level], "Risk", d["risk"].capitalize(), "shield",
             f'<div class="meter" aria-hidden="true">{meter}</div>')
    ]
    for key, tone, label, symbol in (
        ("notice", "info", "You notice", "eye"),
        ("undo_short", "vio", "Going back", "undo"),
        ("checked", "good", "Checked by", "check"),
    ):
        if key in d:
            tiles.append(tile(tone, label, d[key], symbol))
    out += f'<div class="tiles">{"".join(tiles)}</div>'

    if "steps" in d:
        items = ""
        for state, label, body in d["steps"]:
            mark = {"done": icon("check", 13), "now": icon("arrow", 13), "next": ""}[state]
            items += (
                f'<li class="{state}"><span class="dot">{mark}</span><span class="sr">{PLAN_STATE[state][2]}: </span>'
                f"<small>{e(label)}</small><span>{e(body)}</span></li>"
            )
        out += f'<h2>How we got here</h2><ul class="steps">{items}</ul>'

    lanes = ""
    if "before" in d:
        lanes += lane(d.get("before_title", "Today"), d["before"], "before", "clock")
    if "after" in d:
        lanes += lane(d.get("after_title", "After your yes"), d["after"], "after", "check")
    if lanes:
        out += f'<h2>What changes</h2><div class="pair">{lanes}</div>'

    cards = [
        note(tone, title, d[key], symbol)
        for key, tone, title, symbol in (
            ("worst", "bad", "Worst case", "alert"),
            ("undo", "vio", "How we go back", "undo"),
            ("unproven", "warn", "Not proven yet", "help"),
            ("your_part", "info", "Your part", "eye"),
        )
        if key in d
    ]
    return out + note_grid(cards)


def render_plan(d):
    rows = ""
    for item in d["items"]:
        tone, symbol, word = PLAN_STATE[item.get("status", "next")]
        detail = f"<p>{e(item['detail'])}</p>" if "detail" in item else ""
        needs = pill("Needs: " + item["needs"], "vio") if "needs" in item else ""
        rows += (
            f'<li class="{tone}"><time>{e(item["when"])}</time><div><strong>{e(item["title"])}</strong>{detail}</div>'
            f'<div class="side">{pill(word, tone, symbol)}{needs}</div></li>'
        )
    return hero(d, header_tags(d)) + f'<h2>The plan</h2><ul class="cal">{rows}</ul>' + plain_notes(d)


def render_compare(d):
    before, after = d.get("before_title", "Before"), d.get("after_title", "After")
    out = hero(d, header_tags(d))
    out += (
        f'<h2>What changes</h2><div class="cmp head" aria-hidden="true"><div></div>'
        f"<div>{e(before)}</div><div>{e(after)}</div></div>"
    )
    for item in d["rows"]:
        out += (
            f'<div class="cmp"><div><strong>{e(item["what"])}</strong></div>'
            f'<div><span class="label">{e(before)}</span>{pill(item["before"], item.get("before_tone", "none"))}</div>'
            f'<div><span class="label">{e(after)}</span>{pill(item["after"], item.get("after_tone", "none"))}</div></div>'
        )
    return out + plain_notes(d)


def render_status(d):
    summary = callout(d["summary"]["tone"], d["summary"]["text"]) if "summary" in d else ""
    out = hero(d, header_tags(d), summary)
    if "stats" in d:
        tiles = "".join(
            tile(s.get("tone", "none"), s["label"], s["value"], TONE_ICON[s.get("tone", "none")])
            for s in d["stats"]
        )
        out += f'<div class="tiles">{tiles}</div>'
    rows = ""
    for item in d["items"]:
        tone, symbol, word = ITEM_STATE[item["state"]]
        body = f"<p>{e(item['note'])}</p>" if "note" in item else ""
        rows += f'<li class="{tone}">{pill(word, tone, symbol)}<div><strong>{e(item["name"])}</strong>{body}</div></li>'
    return out + f'<h2>Items</h2><ul class="list">{rows}</ul>' + plain_notes(d)


RENDERERS = {
    "decision": render_decision,
    "plan": render_plan,
    "compare": render_compare,
    "status": render_status,
}


def render(template, data):
    record(TEMPLATES[template])(data, "")
    return (
        '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        f"<title>{e(data['title'])}</title><style>{CSS}</style></head>\n"
        f"<body>{RENDERERS[template](data)}</body></html>\n"
    )


# --------------------------------------------------------------- claude.ai zip


def claude_ai_skill(folder):
    """SKILL.md with the T3-only block swapped for the claude.ai one."""
    source = (folder / "SKILL.md").read_text(encoding="utf-8")
    start, end = "<!-- local:start -->", "<!-- local:end -->"
    if source.count(start) != 1 or source.count(end) != 1:
        raise InputError(f"SKILL.md: needs exactly one {start} ... {end} block")
    head, rest = source.split(start)
    _, tail = rest.split(end)
    return head + (folder / "claude-ai.md").read_text(encoding="utf-8").strip() + tail


def build_zip(target):
    folder = Path(__file__).resolve().parent
    members = {
        "SKILL.md": claude_ai_skill(folder),
        # chezmoi source names carry an attribute prefix that a deployed copy does not.
        "render.py": Path(__file__).read_text(encoding="utf-8"),
    }
    target.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, body in members.items():
            archive.writestr(f"{SKILL_NAME}/{name}", body)


# ------------------------------------------------------------------------ cli


def load(path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8-sig"))
    except json.JSONDecodeError as error:
        raise InputError(f"{path}: not valid JSON at line {error.lineno} column {error.colno}: {error.msg}")
    except UnicodeDecodeError:
        raise InputError(f"{path}: not UTF-8 text")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise InputError(f"{message} (see --help)")


def main(argv=None):
    names = ", ".join(TEMPLATES)
    parser = Parser(
        prog="render.py",
        description="Turn a JSON file into one self-contained HTML picture.",
        usage="render.py <template> input.json out.html\n"
        "       render.py --example <template>\n"
        "       render.py --zip visual-explainer.zip",
        epilog=f"Templates: {names}. Exit 0 on success, 2 on bad input.",
    )
    parser.add_argument("args", nargs="*", metavar="template input.json out.html")
    parser.add_argument("--example", metavar="<template>", help="print a valid invented input and exit")
    parser.add_argument("--zip", metavar="PATH", help="build the skill zip for claude.ai and exit")
    try:
        options = parser.parse_args(argv)
        if options.example is not None:
            if options.example not in TEMPLATES:
                raise InputError(f"unknown template '{options.example}', use one of {names}")
            print(json.dumps(EXAMPLES[options.example], indent=2))
        elif options.zip is not None:
            build_zip(Path(options.zip))
            print(f"wrote {options.zip}")
        else:
            if len(options.args) != 3:
                raise InputError("expected: <template> input.json out.html (see --help)")
            template, source, target = options.args
            if template not in TEMPLATES:
                raise InputError(f"unknown template '{template}', use one of {names}")
            Path(target).write_text(render(template, load(source)), encoding="utf-8")
            print(f"wrote {target}")
    except InputError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    except OSError as error:
        print(f"error: {error.filename}: {error.strerror}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
