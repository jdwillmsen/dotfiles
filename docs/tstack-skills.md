# Skills adapted from tstack

`babysit-pr`, `modernize`, `takeover` and `catch-up` started as Theo Browne's
[tstack](https://github.com/t3dotgg/tstack) skills. They are our own copies and
nothing updates them automatically.

Source of truth: `home/private_dot_claude/skills/<name>/SKILL.md`. Codex gets
the same text through `home/private_dot_codex/skills/<name>/SKILL.md.tmpl`.

## What changed

- Merging, attribution, force-pushing and asking before closing or commenting
  follow `delivery.md` and the shared rules instead of the skill granting its
  own permissions. Rebasing this task's own branch and pushing it with
  `--force-with-lease` pinned to the pre-rebase head SHA is allowed there; a
  taken-over or someone else's branch still needs the owner's OK.
- No AI banner on comments, and no `leaving-pr-comments` skill.
- `babysit-pr` drops the `pr-wait` script, whose `ready` mode waits for review
  bots; outside T3 it uses `gh pr checks --watch`.

Not taken: `full-send`, `full-stop` (no R3 stop, and the delivery rules already
merge R0–R2), `file-pr`, `leaving-pr-comments` (AI attribution in PR text),
`council`, `sol-loop` (`no-mistakes` and `task-dispatch` cover review).

## Pulling upstream changes

Last read at commit `b4260d8` (2026-12-13). See what moved since:

```bash
git clone https://github.com/t3dotgg/tstack && cd tstack
git diff b4260d8 -- skills/{babysit-pr,modernize,takeover,catch-up}
```

Read the diff, port what is wanted by hand, and update the commit above.

## Removing

Delete the eight source files, add `.claude/skills/<name>` and
`.codex/skills/<name>` to `home/.chezmoiremove`, and drop the four names from
the `declared` list in `home/run_onchange_33-install-agent-skills.sh.tmpl`;
chezmoi does not delete a deployed file on its own.

## Upstream license

```text
MIT License

Copyright (c) 2026 Theo Browne

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
