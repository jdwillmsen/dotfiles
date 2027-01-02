# Agentic Workflow — the captain model

Working model adopted from Kun Chen's *L8 Principal's Agentic Engineering
Workflow* (YouTube `iQyg-KypKAA`). The `## Working Principles` section of the
global `CLAUDE.md` and the shared `~/.config/agents/AGENTS.md` are the
enforced summary; this file is the reasoning behind it and the inventory of
what is installed, what was skipped, and why.

## The thesis

Agents write faster than a human can review, so **the human is the bottleneck**.
The response is to stop working like an engineer and start working like an
engineering manager: spend your attention at the **start** (planning,
requirements, design) and the **end** (verification, quality bar), and let
agents own the middle. Run independent work in parallel rather than serially.

The corollary that is easy to miss: *don't optimise for development cost*.
Models inherit human time-estimates from their training data and will quietly
choose the cheap, low-quality path unless told the tradeoff is different. Correctness
and review cost dominate; generation cost is close to free.

"Let agents own the middle" only holds if the agent can keep running when you
stop watching. A devbox worked from over plain SSH doesn't survive closing the
laptop; see [`persistence.md`](persistence.md) for the tmux/linger/continuum
stack that turns the devbox into a persistent host any client can attach to
and walk away from.

## What is installed, and how it is enforced

Everything below is provisioned from this repo. Nothing here should require a
manual step on a new machine.

| Tool | Role | Enforced by |
|---|---|---|
| **AXI** (`axi`, `axi-quickref` skills) | Design standard for any CLI an agent drives. 10 principles; TOON output for flat lists. | `axi` via `agentSkills`; `axi-quickref` is hand-written and vendored in `private_dot_claude/skills/` |
| **no-mistakes** | Validation pipeline: branch → commit → isolated worktree → infer intent → rebase → adversarial review → e2e test with evidence → docs → lint → push → PR → babysit until merged. | CLI via `agentClis`, pinned to a version declared there; its `/no-mistakes` skill is installed by `no-mistakes init`, not by the skills CLI |
| **lavish** | Interactive HTML planning artifacts instead of a wall-of-text plan. | Skill via `agentSkills`; the CLI itself runs through `npx -y lavish-axi`, so nothing is installed |
| **gnhf** | Long-running unattended loop with hard token/iteration caps. Built for overnight runs. | CLI via `agentClis`, pinned to a version declared there |
| **whisper-local** | Local voice input. The highest-leverage single change — dictation is roughly 3× typing throughput. | `run_onchange_after_50-install-whisper-local.sh.tmpl` |
| **caveman** | Token-efficient output mode, off by default; `/caveman` turns it on for a session. | `claudePlugins` marketplace install; default mode `off` in `dot_config/caveman/config.json` (and the `AppData/Roaming` copy on Windows) |
| **design-brief** | Product brief (`PRODUCT.md`) and design brief with tokens (`DESIGN.md`) before UI work, a mode per surface (persuade / operate / read / experience), a short banned AI-slop list, and before/after screenshots from a real browser on the PR. Ideas adapted from impeccable and T3 Code's verify rule; no scripts or hooks. | Hand-written and vendored in `private_dot_claude/skills/design-brief/` |
| **babysit-pr, modernize, takeover, catch-up** | PR and old-work follow-through, adapted from Theo's tstack to the delivery rules; the other six tstack skills are left out. See [tstack-skills.md](tstack-skills.md). | Hand-maintained in `private_dot_claude/skills/`, rendered into `private_dot_codex/skills/` |
| **visual-explainer** | A decision, plan, before/after or status as one HTML picture, from a JSON file. One standard-library script, no network. | Hand-written in `private_dot_claude/skills/visual-explainer/`, rendered into the folders in [Where each tool loads visual-explainer](#where-each-tool-loads-visual-explainer) |

### Claude Code hooks

Wired in the `ENFORCED` block of `private_dot_claude/modify_settings.json.json.tmpl`,
so an on-disk hooks list cannot drop them; scripts in `private_dot_claude/hooks/`.
Advisory hooks print context for the agent; the guards deny the call. Every hook exits 0 on any fault.

| Hook | Event and matcher | Does |
|---|---|---|
| `guard-delivery-state.sh` | PreToolUse, writing and reading tools | Blocks edits to merge-captain state and delivery policy ([merge-captain.md](merge-captain.md)) |
| `verify-jira-transition.sh` | PostToolUse, `transitionJiraIssue` | Tells the agent to re-read the status with `getJiraIssue` and retry once, since a transition can report success unchanged |
| `guard-shared-browser.sh` | PreToolUse, `Bash` | Denies a command that connects to the agent-browser CDP port without a lease (a network tool, inline code, or a script it runs); text that only mentions the URL passes. Points to `agent-browser start`/`py`/`stop` ([agent-browser.md](agent-browser.md)) |
| `guard-pc-input.sh` | PreToolUse, `Bash` and `PowerShell` | Denies scripted mouse and keyboard input on the owner's PCs: a script with raw input calls that is sent or run over SSH or PowerShell, `vncdo` clicks and keys, AutoHotkey, Cua Driver, `nircmd` input actions. Screenshots and ordinary SSH pass. Covers input sent from the devbox to a PC; Claude Code running on a PC through Git Bash is mostly not covered ([remote-windows-desktop.md](remote-windows-desktop.md)) |

### Deliberately skipped

- **treehouse** (worktree manager) — native `EnterWorktree` plus the `gwta`/`wtd`
  shell helpers already cover this. See `docs/shell-helpers.md`.
- **firstmate** (orchestrator agent driving tmux tabs) — the tmux dependency is
  high-friction on Windows, and the `Agent` tool already covers parallel work.
- **impeccable** (design skill) — downloads a native binary on first run and
  adds SessionStart, Stop and per-Edit hooks that run it, ships ~1.7 MB of
  bundled assets, and has no measured win here. Its brief, mode and craft-floor
  ideas live on in `design-brief` instead.

### Removed after measuring

- **RTK** (hook-rewritten command proxy that compressed shell output) —
  `rtk gain` claimed 39% saved, but its baseline is the raw output, not what
  Claude Code shows after its own 30,000-character cap. Measured against that
  cap over 30 days (2026-11) it saved about 0.85M tokens, under 1% of usage,
  and 66% of rewritten commands saved nothing. Agents bypassed it with
  `rtk proxy` 444 times, 164 of them re-runs of a command just run, and its
  summaries hid failures three times (a build reported as success on exit 1, a
  truncated `helm template`, a stale `gh pr view`). Two independent benchmarks
  in 2026 found the same: no meaningful saving. The binary is left installed,
  because a session started before the change still calls `rtk hook claude`
  until it ends; `cargo uninstall rtk` removes it any time after that, and
  `~/.local/share/rtk/history.db` keeps the history.

- **`warn-stray-clone.sh`, `suggest-dispatch-lane.sh`** (advisory PreToolUse
  hooks) — the first fired 19 times in 30 days. The second printed a lane on
  every delegation, guessed the class from keywords in the brief, and was
  followed on roughly one delegation in ten. `agent-pace assign` and the
  `task-dispatch` skill remain for a session that wants a lane. The two
  scripts stay in `~/.claude/hooks/`, unmanaged, for the same reason the rtk
  binary stays: sessions that loaded the old hook list still call them.

### Installed but disabled

These plugins stay in `claudePlugins.install`, so re-enabling one is a
one-line flip, but `modify_settings.json.json.tmpl` forces them to `false` in
`enabledPlugins`. Each loaded skills or agents into every session's context.
Usage figures are from a 30-day transcript review.

- **learning-output-style** — 0 uses; its output style conflicts with the
  global CLAUDE.md.
- **pr-review-toolkit** — 9 uses for 6.6 KB of always-loaded agent
  descriptions; overlaps the built-in `/code-review`.
- **ralph-loop** — 0 uses; replaced by the built-in `/loop`.
- **remember** — duplicates the built-in auto-memory. Its `~/.remember` data
  stays on disk.
- **gopls-lsp**, **typescript-lsp** — 0 LSP calls.
- **mattpocock-skills** — one invocation in the 30 days to 2026-12-02 for 11
  always-listed skills.
- **claude-code-setup**, **commit-commands**, **frontend-design** — 0 skill
  invocations.

`skillOverrides` cannot trim inside a plugin: Claude Code ignores it for plugin
skills under any key spelling. The **skill-trim** mod (`~/.claude/mods/skill-trim`,
loaded in every session by `CLAUDE_CODE_PLUGIN_DIRS` in the settings template)
does it instead: a `prompt.attachment` hook drops 19 skills from the skill
listing: unused atlassian and superpowers skills, and the anthropic-skills that
need the desktop app or were never invoked. They still run when invoked by
name. A `classic.SessionStart` hook drops superpowers' "check the skill list
before every task" bootstrap altogether: the Skill tool already says so, and in
30 days the bootstrap bought 16 superpowers invocations across 182 sessions.

Edit `home/private_dot_claude/mods/skill-trim/hooks/register.js` in the
chezmoi source, never the deployed copy, then run `chezmoi apply -v` before
`claude plugin test` in `~/.claude/mods/skill-trim`. The bootstrap is matched by
the sentence in `SUPERPOWERS_MARKER`; `tests/template/test_skill_trim_mod.sh`
prints a note when an installed superpowers no longer contains it.

The **subagent-rows** mod (`~/.claude/mods/subagent-rows`) is loaded the same
way. It draws each subagent's row, which `claude-status -subagents` did through
`subagentStatusLine` until Claude Code deprecated that setting in favor of mods.
The main status line is still `claude-status`: `statusLine` is not deprecated.

### Scoped to one project

Skills, plugins and MCP servers that serve one stream are kept out of the
other streams' sessions where that can be done safely, because each one's
descriptions and tool names otherwise ride in every session and subagent.

- **dotablaze** and **gameops** plugins — on in the user settings, switched
  off per grouping folder by `~/projects/<owner>/.claude/settings.json`
  (chezmoi source `home/projects/<owner>/dot_claude/modify_settings.json.json`):
  `jdwlabs` drops both, `jdwillmsen` drops dotablaze, `dotablaze-tech` drops
  gameops. Claude Code reads project settings from the directory a session
  starts in, never from a parent, so only sessions started in a grouping
  folder (every T3 Code thread) are trimmed; one started inside a repo or a
  worktree keeps both plugins. The opposite arrangement, off for the user
  and on per folder, was tried first and left repo and worktree sessions
  without the plugin they needed.
- **Higgsfield** (installed by hand, not by this repo) — its skills live in
  `~/projects/dotablaze-tech/.claude/skills/`, so only sessions started in
  that folder list them. Installed at user scope they added 9 skill
  descriptions to every session. Its MCP server is the claude.ai connector,
  which still loads everywhere (about 250 deferred tool names) until it is
  switched off per folder with `/mcp`.

**caveman** stays enabled so `/caveman` and the cavecrew agents work, but its
default mode is `off`. Measured net cost was about −$9 to −$13/month: Opus
ignores the rules (article rate 9.9 per 100 words against an 8.85
uncompressed baseline), and prose is only 4–6% of output tokens, so the
always-loaded ruleset cost more than it saved.

### claude.ai connectors denied in Claude Code

`deniedMcpServers` in the settings template blocks **claude.ai Claude Docs**
(never called, yet re-injects its instructions on every reconnect) and
**claude.ai Atlassian Rovo** (duplicates the `atlassian` plugin's MCP server).
They stay connected on claude.ai; only Claude Code stops loading them. Google
Drive and Gmail stay enabled; Gmail is how agents read order and receipt
emails, and its old deny entry is listed in `REMOVED` so it is cleaned up.

## Rules that are not obvious

**Skills are code, and they run with full agent permissions.** Do not install
skills casually off the internet. Two independent failure modes: credential
exfiltration, and quiet performance *degradation* — a 177k-star skill repo
benchmarked as using ~5% more tokens for worse results. Star count says nothing
about whether a skill helps. Every entry in `agentSkills` should be there
because it was read, not because it was popular.

**Rebase merge only.** Every repo has squash and merge commits disabled on the
GitHub side. Each commit reaching `main` stands alone, so `git blame` and
`git log -S` land on the commit that explains the line instead of a squashed
blob — which is why tidying a messy branch is the author's job before merging,
not the merge button's.

**Keep the global `CLAUDE.md` small.** It loads on every single session, so
every line is a permanent tax. Conditional knowledge belongs in skills, which
load only when relevant (progressive disclosure); reference tables belong in
`docs/`. Grow *project* memory by correcting the agent and having it record the
correction, not by writing speculative rules up front.

Instruction files stack: `~/.claude/CLAUDE.md` (and the shared
`~/.config/agents/AGENTS.md` it imports) and `~/AGENTS.md` load for every
Claude session under `$HOME`, then the repo's own `AGENTS.md`.
Cross-repo rules belong in the global file only; repo files state repo facts.

The always-loaded three are held to about 220 lines together (Anthropic's
guidance is under 200 per file, and an import costs the same context as
inline text). What only matters while shipping — the PR gate and body, bot
authorship, merge and rollout steps, ticket handoffs, lane choice — sits in
`~/.config/agents/delivery.md`, which the shared rules tell every agent to
read at that point. It is a plain file rather than a skill so Codex, OpenCode
and Grok reach it the same way. A rule goes in the always-loaded files only if
it applies to nearly every task; a rule with no exceptions goes in a hook or a
GitHub ruleset instead, and emphasis is not used to make a rule stick.

Rules every agent shares live once, in `home/dot_config/agents/AGENTS.md`.
Claude imports it (`@~/.config/agents/AGENTS.md`); the agents with no import
syntax get a rendered copy from a one-line `include` template —
`~/.codex/AGENTS.md`, `~/.config/opencode/AGENTS.md`, `~/.grok/rules/agents.md`,
`~/.config/muse/AGENTS.md`, `~/.pi/agent/AGENTS.md`.
Copies rather than symlinks because the same source applies on Windows. Codex
reads its global file plus `AGENTS.md` from the git root down, so inside a repo
it never sees `~/AGENTS.md` — which is why the security-relevant devbox rules
sit in the shared file. Grok also loads `~/.claude/CLAUDE.md` through its Claude
compatibility scan but does not follow its `@` imports, hence its own copy.
Cursor's CLI and Antigravity have no global rules file wired here; they see
only repo `AGENTS.md` files.

## Model routing

One Claude Max 5x plan is the scarce resource: its session and weekly limits
are shared by every model, so switching model only changes how fast it drains.
Route by what the work needs, and push volume to providers that do not draw on
it.

| Work | Route |
|---|---|
| Main-session planning; architecture, final pre-merge review, security, and a bug Sonnet already failed on — in any session or subagent | Claude Opus 5.6 (Fable 5.2 for the hardest, held to about 1% of dispatches) |
| Implementation, research, routine review | Claude Sonnet 5.6 — the subagent default |
| Search, summarizing, log reading | Claude Haiku 5.5 |
| Bulk or mechanical edits, docs, test scaffolding, overflow implementation | The lane `agent-pace assign --class <class> --risk <tier> --repo <owner/name>` picks. Do not choose a free model by hand: every open OpenCode lane takes R0 work in a public repo only, and the NVIDIA NIM ones (Nemotron 3.5 Super VL, Qwen4 35B, Inkling 2 Mini) also need `--trial`, for work that will not ship. The Grok trial lanes and the Gemini ones take public repos only too |
| Short plain prompts, private or unlimited | OpenCode or Pi on `gpu-stack/local-chat`. No agent tasks: its 32K window is too small once the tool's own prompt is in it |
| Second-opinion review from another model family | Codex (GPT-6 Luna). Grok does no reviews during its trial |
| Defensive security work on our own code and infrastructure that needs the Cyber Verification Program | Claude Mythos 5.2, chosen by hand; never a lane, subagent default or unattended job |

In T3, Mythos works only through the `claude_direct` provider, which uses the
owner's own sign-in. Through `claudeAgent` (the hub) it fails with
`400 unknown provider for model`, although T3 lists it there.

Mythos access is for the approved account holder and internal use only, so a
guest or another person never drives a thread on it. It costs what Fable does
and shares its weekly cap.

Subagents were the largest single drain: over two weeks, about a third of all
Claude usage was general-purpose subagents explicitly given `model: "opus"`
for reports and routine reviews, overriding `CLAUDE_CODE_SUBAGENT_MODEL`. The
global `CLAUDE.md` now names the few cases that earn Opus. Write shared rules
as explicit commands and checks — weaker models follow what is stated and do
not infer the convention behind it.

When Claude refuses requests altogether, `agent-pace` leaves its lanes out and
[`claude-standin`](claude-standin.md) can put a Grok stand-in on safe work.

## Where each tool loads visual-explainer

Every tool T3 Code drives loads skills, so no `AGENTS.md` line points at this
one. The source is `private_dot_claude/skills/visual-explainer/`;
`dot_agents/skills/` and `private_dot_gemini/config/skills/` include it. There is no
`~/.codex/skills` copy, because Codex reads `~/.agents/skills` and would list
the skill twice. Listings were taken in a temporary `HOME` holding only these
three folders, on 2027-01-02.

| Tool | Loads it from | How proven |
|---|---|---|
| Claude Code | `~/.claude/skills` | `claude -p --output-format stream-json` lists it in the session's `skills` |
| Codex 0.180.0 | `~/.agents/skills` | `codex debug prompt-input` |
| Grok Build CLI 1.0.122 | `~/.agents/skills` (also reads `~/.claude/skills`, listed once) | `grok inspect --json` |
| Cursor provider (cursor-agent 2026.12.23) | `~/.agents/skills` | Vendor [docs](https://cursor.com/docs/skills) (redirect to `docs.grok.com`) only: it has no offline skill listing |
| OpenCode 2.7.0 | `~/.agents/skills` (also `~/.claude/skills`) | `GET /api/skill` on a temporary `opencode serve` |
| Muse Code 1.5.5 | `~/.agents/skills` (its `~/.claude/skills` copy is reported shadowed) | `muse skills list` |
| Pi 1.12.0 | `~/.agents/skills` | `get_commands` over `pi --mode rpc` |
| Antigravity | `~/.gemini/config/skills` | Vendor [docs](https://antigravity.google/docs/skills/) only: T3 manages its server and no CLI is installed |

claude.ai cannot read this machine. Build its upload with
`python3 ~/.claude/skills/visual-explainer/render.py --zip <path>`: the same
script, with the T3-only steps of `SKILL.md` swapped for `claude-ai.md`.

## Skill provisioning: three mechanisms, one source of truth

There are three legitimate ways a skill arrives, and mixing them up is how the
same skill ends up installed twice and loaded twice:

1. **`agentSkills`** in `.chezmoidata.yaml` — one skill extracted from a repo
   that is mostly something else, via the vercel-labs `skills` CLI.
2. **`claudeSkillsDir`** — a whole repo of skills cloned as a namespaced unit.
3. **Vendored** in `private_dot_claude/skills/` — hand-written or adapted by
   hand, with no automatic upstream.

A skill must appear in exactly one of these. `run_onchange_33-install-agent-skills.sh`
reports anything installed but undeclared rather than deleting it, so drift is
visible without being destructive; it does delete dangling symlinks, which are
always a bug (a skill Claude Code lists but cannot read).
To drop an `agentSkills` entry, move its name to `retiredAgentSkills`: the
script then removes it with `skills remove --global`, which also clears its
lock entry and agent links. Only skills this file installed belong there.
