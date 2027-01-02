#!/usr/bin/env bash
# visual-explainer: every deployed copy is the same skill, the script renders
# and rejects input as documented, the pages stay self-contained and readable,
# and the claude.ai zip has the layout an upload needs.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091  # dynamic path resolved at runtime; harness lives at tests/lib.sh
. "$here/tests/lib.sh"
fail() { echo "FAIL: $1"; exit 1; }

cfg="$(chez_init personal)"
dest="$(chez_sandbox)"
# Claude Code and Grok read the first, Codex, Pi, Muse, OpenCode and Cursor the
# second, Antigravity the third.
roots=(.claude/skills .agents/skills .gemini/config/skills)
targets=()
for root in "${roots[@]}"; do
    mkdir -p "$dest/$root/neighbour" "$dest/elsewhere/$root"
    echo mine >"$dest/$root/neighbour/SKILL.md"
    echo linked >"$dest/elsewhere/$root/SKILL.md"
    ln -s "$dest/elsewhere/$root" "$dest/$root/neighbour-link"
    targets+=("$dest/$root")
done
# A link already holding the skill's name, and a private Antigravity folder.
ln -s "$dest/elsewhere/.agents/skills" "$dest/.agents/skills/visual-explainer"
chmod 700 "$dest/.gemini"
# Whole skill roots, not just the skill, so that anything which would clear a
# root (an exact_ folder) shows up here.
HOME="$dest" chezmoi apply --source "$CHEZ_SRC" --config "$cfg" \
    --destination "$dest" --force --parent-dirs "${targets[@]}"

for root in "${roots[@]}"; do
    [ "$(cat "$dest/$root/neighbour/SKILL.md" 2>/dev/null)" = mine ] ||
        fail "$root: another skill did not survive the apply"
    [ -L "$dest/$root/neighbour-link" ] && [ "$(cat "$dest/$root/neighbour-link/SKILL.md")" = linked ] ||
        fail "$root: a linked skill did not survive the apply"
done
[ ! -L "$dest/.agents/skills/visual-explainer" ] || fail "an old link still stands in for the skill"
[ "$(cat "$dest/elsewhere/.agents/skills/SKILL.md")" = linked ] ||
    fail "the apply wrote through an old link into its target"
echo "ok: other skills and links survive, and an old link is replaced"
[ "$(stat -c %a "$dest/.gemini")" = 700 ] || fail ".gemini was opened up to $(stat -c %a "$dest/.gemini")"
echo "ok: the Antigravity folder stays private"

for root in "${roots[@]}"; do
    for file in SKILL.md claude-ai.md render.py; do
        source_name="$file"
        [ "$file" = render.py ] && source_name=executable_render.py
        cmp -s "$here/home/private_dot_claude/skills/visual-explainer/$source_name" \
            "$dest/$root/visual-explainer/$file" ||
            fail "$root/visual-explainer/$file differs from the source skill"
    done
done
echo "ok: every tool's copy matches the source skill"

gaming="$(chez_init gaming)"
ignored="$(HOME="$dest" chezmoi managed --source "$CHEZ_SRC" --config "$gaming" --destination "$dest")"
case "$ignored" in
    *.agents* | *.gemini*) fail "a gaming PC should only get the Claude copy" ;;
esac
echo "ok: a gaming PC gets only the Claude copy"

PYTHONDONTWRITEBYTECODE=1 python3 - "$dest/.agents/skills/visual-explainer" "$(chez_sandbox)" <<'PY'
import copy
import json
import re
import subprocess
import sys
import zipfile
from pathlib import Path

skill, work = Path(sys.argv[1]), Path(sys.argv[2])
script = skill / "render.py"
TEMPLATES = ("decision", "plan", "compare", "status")
HOSTILE = "<script>\"'&"
# Fields with a fixed vocabulary cannot carry free text.
ENUMS = {"advice", "risk", "tone", "status", "state", "before_tone", "after_tone"}


def check(condition, message):
    if not condition:
        raise SystemExit(f"FAIL: {message}")


def run(*args):
    return subprocess.run([sys.executable, str(script), *args], capture_output=True, text=True, cwd=work)


def render(template, data):
    (work / "in.json").write_text(data if isinstance(data, str) else json.dumps(data))
    (work / "out.html").unlink(missing_ok=True)
    result = run(template, "in.json", "out.html")
    page = (work / "out.html").read_text() if result.returncode == 0 else ""
    return result, page


def self_contained(template, page):
    for pattern in (r"https?:", r"<script", r"<link", r"<img", r"<iframe", r"url\(", r"@import", r"\ssrc=", r"href="):
        check(not re.search(pattern, page, re.I), f"{template}: page is not self-contained ({pattern})")


examples = {}
for template in TEMPLATES:
    result = run("--example", template)
    check(result.returncode == 0, f"--example {template}: {result.stderr}")
    examples[template] = json.loads(result.stdout)
    result, page = render(template, examples[template])
    check(result.returncode == 0, f"{template}: example does not render: {result.stderr}")
    check(examples[template]["title"] in page, f"{template}: title missing from the page")
    self_contained(template, page)
print("ok: each template renders its own example without external references")


def poison(value, key=""):
    if isinstance(value, dict):
        return {k: poison(v, k) for k, v in value.items()}
    if isinstance(value, list):
        # decision rows are positional: [state, label, text] and [what, value, tone]
        if key == "steps[]":
            return [value[0]] + [HOSTILE] * 2
        if key in ("before[]", "after[]"):
            return [HOSTILE, HOSTILE] + value[2:]
        return [poison(v, key + "[]") for v in value]
    if isinstance(value, str) and key not in ENUMS:
        return HOSTILE
    return value


check({"before_title", "after_title"} <= set(examples["decision"]), "the escaping check misses the lane titles")
for template in TEMPLATES:
    result, page = render(template, poison(examples[template]))
    check(result.returncode == 0, f"{template}: hostile text rejected: {result.stderr}")
    check("<script" not in page and "\"'&" not in page, f"{template}: input reached the page unescaped")
    check("&lt;script&gt;&quot;&#x27;&amp;" in page, f"{template}: escaped text missing")
    self_contained(template, page)
print("ok: every field is escaped")


def tag_tone(**fields):
    result, page = render("decision", changed("decision", lambda d: (d.pop("live"), d.update(fields))))
    check(result.returncode == 0, f"tag {fields}: {result.stderr}")
    found = re.search(r'<span class="pill (\w+)">(?:(?!<span class="pill ).)*?' + re.escape(fields["tag"]), page)
    check(found, f"tag {fields}: pill not found")
    return found.group(1)


def changed(template, edit):
    data = copy.deepcopy(examples[template])
    edit(data)
    return data


def rejects(template, data, expected):
    result, _ = render(template, data)
    line = result.stderr.strip()
    check(result.returncode == 2, f"{expected}: exit {result.returncode}, wanted 2")
    check("\n" not in line and line.startswith("error: "), f"{expected}: not a one-line error: {line!r}")
    check(expected in line, f"error {line!r} does not say {expected!r}")
    check(not (work / "out.html").exists(), f"{expected}: wrote a page from bad input")


rejects("decision", changed("decision", lambda d: d.pop("risk")), "risk: missing required field")
rejects("plan", changed("plan", lambda d: d["items"][1].pop("when")), "items[1].when: missing required field")
rejects("compare", changed("compare", lambda d: d["rows"][0].pop("after")), "rows[0].after: missing required field")
rejects("status", changed("status", lambda d: d["items"][2].update(state="stuck")), "items[2].state: must be one of")
rejects("decision", changed("decision", lambda d: d.update(advise="yes")), "did you mean 'advice'")
rejects("decision", changed("decision", lambda d: d.update(before=[["only one"]])), "before[0]: must be a list [what, value, tone]")
rejects("decision", changed("decision", lambda d: d.update(live="no")), "live: must be true or false")
rejects("plan", changed("plan", lambda d: d.update(title="x" * 91)), "title: 91 characters, the limit is 90")
rejects("plan", changed("plan", lambda d: d.update(items=[])), "items: must be a non-empty list")
rejects("plan", changed("plan", lambda d: d.update(title="broken \ud83d")), "title: contains a broken character")
rejects("plan", "[1]", "input: must be an object")
rejects("plan", "{", "not valid JSON at line 1")
rejects("poster", examples["plan"], "unknown template 'poster'")
result = run("plan", "absent.json", "out.html")
check(result.returncode == 2 and result.stderr.startswith("error: absent.json: "), f"missing file: {result.stderr!r}")
result = run("--help")
check(result.returncode == 0 and "decision, plan, compare, status" in result.stdout, "--help lists the templates")
print("ok: bad input is a one-line error naming the field")

check("live" in examples["decision"], "--example decision does not show the live field")
check(tag_tone(tag="Live production") != "good", "a tag without live is shown as safe")
check(tag_tone(tag="Live production", live=True) == "bad", "live: true is not shown as a problem")
check(tag_tone(tag="Test copy", live=False) == "good", "live: false is not shown as safe")
print("ok: a change is only marked safe when live is false")

# WCAG contrast of every text colour on the darkest tint stack it can sit on.
css = script.read_text().split('CSS = """')[1].split('"""')[0]
palette = {
    name: (light, dark)
    for name, light, dark in re.findall(r"--(\w+):(?:var\(--[\w-]+,)?light-dark\((#\w{6}),(#\w{6})\)", css)
}
tones = ("good", "warn", "bad", "info", "vio")
check(set(palette) >= {"fg", *tones}, f"palette not found in the stylesheet: {sorted(palette)}")
tints = [int(n) for n in re.findall(r"background:color-mix\(in srgb,var\(--c\) (\d+)%", css)]
hero = [int(n) for n in re.findall(r"color-mix\(in srgb,var\(--(?:info|vio)\) (\d+)%", css)]
muted = int(re.search(r"--mut:color-mix\(in srgb,var\(--fg\) (\d+)%", css).group(1))
pill_tint = int(re.search(r"\.pill\{[^}]*var\(--c\) (\d+)%", css).group(1))


def rgb(colour):
    return [int(colour[i : i + 2], 16) for i in (1, 3, 5)]


def mix(top, bottom, percent):
    return [t * percent / 100 + b * (1 - percent / 100) for t, b in zip(top, bottom)]


def ratio(a, b):
    def luminance(colour):
        linear = [c / 255 / 12.92 if c / 255 <= 0.04045 else ((c / 255 + 0.055) / 1.055) ** 2.4 for c in colour]
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]

    high, low = sorted((luminance(a), luminance(b)), reverse=True)
    return (high + 0.05) / (low + 0.05)


for mode, pages in enumerate((("#ffffff", "#f6f7f9"), ("#0a0a0a", "#1e2129"))):
    colour = {name: rgb(pair[mode]) for name, pair in palette.items()}
    for page in map(rgb, pages):
        surfaces = [page] + [mix(colour[t], page, max(tints)) for t in tones]
        surfaces += [mix(colour[t], page, max(hero)) for t in ("info", "vio")]
        for surface in surfaces:
            for name in ("fg", "muted"):
                ink = mix(colour["fg"], surface, muted) if name == "muted" else colour["fg"]
                check(ratio(ink, surface) >= 4.5, f"{name} contrast {ratio(ink, surface):.2f} in mode {mode}")
        for tone in tones:
            for surface in surfaces:
                got = ratio(colour[tone], mix(colour[tone], surface, pill_tint))
                check(got >= 4.5, f"{tone} pill contrast {got:.2f} in mode {mode}")
print("ok: text contrast is at least 4.5:1 in light and dark")

result = run("--zip", str(work / "out" / "skill.zip"))
check(result.returncode == 0, f"--zip: {result.stderr}")
with zipfile.ZipFile(work / "out" / "skill.zip") as archive:
    names = sorted(archive.namelist())
    check(names == ["visual-explainer/SKILL.md", "visual-explainer/render.py"], f"zip layout: {names}")
    check(sum(i.file_size for i in archive.infolist()) < 30_000_000, "zip is over the upload limit")
    archive.extractall(work / "unzipped")
zipped = (work / "unzipped/visual-explainer/SKILL.md").read_text()
for label, body in (("SKILL.md", (skill / "SKILL.md").read_text()), ("zip SKILL.md", zipped)):
    check(body.startswith("---\n"), f"{label}: no frontmatter")
    meta = dict(line.split(": ", 1) for line in body.split("\n---\n")[0].splitlines()[1:])
    check(set(meta) == {"name", "description"}, f"{label}: frontmatter keys {sorted(meta)}")
    check(meta["name"] == "visual-explainer", f"{label}: name must match the folder")
    check(0 < len(meta["description"]) <= 200, f"{label}: description is {len(meta['description'])} characters")
    check("<" not in meta["description"] and ": " not in meta["description"], f"{label}: description breaks YAML or XML rules")
    check(len(body.splitlines()) <= 120, f"{label}: over 120 lines")
check("Artifact" in zipped, "zip: output should be an Artifact")
for local_only in ("html_render", "html_preview", "delivery.md", "local:start"):
    check(local_only not in zipped, f"zip: still mentions {local_only}")
(work / "plan.json").write_text(json.dumps(examples["plan"]))
result = subprocess.run(
    [sys.executable, str(work / "unzipped/visual-explainer/render.py"), "plan", "plan.json", "zipped.html"],
    capture_output=True, text=True, cwd=work,
)
check(result.returncode == 0, f"the zipped script does not run: {result.stderr}")
print("ok: the claude.ai zip has the upload layout and its own instructions")
PY
echo "PASS"
