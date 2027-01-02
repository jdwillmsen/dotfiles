---
name: visual-explainer
description: Draw a decision, approval, plan, before/after or status as one clear picture. Use for approvals, plans, comparisons and "explain this to me". Not for one-line answers.
---

# Visual explainer

One script turns a small JSON file into one HTML page. Use it when a picture is
faster to read than text: an approval, a plan, a comparison, a status, or
"explain this to me". Do not use it for a one-line answer, a yes or no with no
context, or text the reader will copy.

## Templates

| Template | Use for | Required fields |
|---|---|---|
| `decision` | one yes/no with its risk | `title`, `advice`, `advice_text`, `risk` |
| `plan` | dated steps, a calendar, a timeline | `title`, `items[]` (`when`, `title`) |
| `compare` | before and after | `title`, `rows[]` (`what`, `before`, `after`) |
| `status` | an overview of many things | `title`, `items[]` (`name`, `state`) |

`render.py` sits in the same folder as this file. Write its full path: the
current directory is usually somewhere else. Get a complete, valid input first
and change it:

```bash
dir=$(mktemp -d)
python3 <this skill's folder>/render.py --example decision > "$dir/card.json"
python3 <this skill's folder>/render.py decision "$dir/card.json" "$dir/card.html"
```

If your shell forgets variables between commands, write the folder's full path
instead of `$dir`.

An error names the field, for example `error: items[1].when: missing required
field`. Fix that field and run again.

## Writing the fields

Short, simple English. One idea per field. Say what the reader will notice, not
how it is built. No jargon, no ticket keys unless the reader knows them. Leave
an optional field out rather than writing "none". Character limits:

| Field | Limit |
|---|---|
| `title` (a question for `decision`) | 90 |
| `sub` | 220 |
| `advice_text`, `summary.text` | 160 |
| `worst`, `undo`, `unproven`, `your_part`, `notes[].text` | 260 |
| plan `items[].detail` (180), status `items[].note` (160) | as shown |
| compare `before`, `after` | 90 |
| decision rows `[what, value, tone]` | 70, 32 |
| decision `steps` `[state, label, text]` | 20, 70 |
| `notice`, `undo_short`, `checked`, `notes[].title` | 40 |
| `tag`, `team`, `before_title`, `after_title`, `tags[].text`, `needs` | 32 |
| names and titles of items and rows | 60 |
| plan `items[].when` (24), decision `no` (24) | as shown |
| status `stats[].label` (24), `stats[].value` (16) | as shown |

Lists: `steps` 6, `before`/`after` 6, `rows` 10, `items` 14, `tags`, `stats`
and `notes` 4.

Values: `advice` yes, wait, no. `risk` low, medium, high. Step `state` and plan
`status` done, now, next. Status `state` done, working, waiting, blocked,
failed.

Decision `live`: true if a yes changes something people use now (red tag), false
if it does not (green tag). Always set it. `no` is the card's number, such as
"Card 1". `checked` is who checked the work; leave it out if nobody did.

## Colours

Every colour also has its own icon or word.

| `tone` | Means | Icon |
|---|---|---|
| `good` | safe, done, better | tick |
| `warn` | watch this, not proven, waiting | triangle or pause |
| `bad` | problem, worst case, blocked | cross |
| `info` | plain fact, what you notice | i |
| `vio` | new thing, who or how to undo | star |
| `none` | no judgement | dot |

<!-- local:start -->
## Show it

1. Write the JSON to a scratch folder, not into a repository.
2. Run the script.
3. `html_preview` the file (`path`) at the default width and at `width: 390`.
   Look at it. Fix long or unclear text and run again.
   Cannot see images? Keep to the limits, check that the console is empty at
   both widths, and say in your answer that nobody has looked at the picture.
4. Did another agent give you this task? Stop here. Return the HTML path to it
   and do not ask the question yourself.
5. Otherwise `html_render` it with `path`, a `title` and `height` set to the
   preview's `contentHeight`. Then ask the question in this chat.

No `html_preview` or `html_render` tool? Write the HTML file and give the reader
its absolute path as a link. It opens in any browser.

## Rules

- **R3 approval card:** read `~/.config/agents/delivery.md` first. Copy its
  question and its two option labels exactly. Ask one PR per card and no other
  question on it. Context goes into the option descriptions and the picture,
  never into the question.
- Ask cards in the lead's chat only. Never open an extra thread to ask.
- No secrets in any field. A picture that leaves this machine (posted, attached,
  uploaded) also carries no private data: no names, hosts, paths or ticket keys.
<!-- local:end -->
