# Delivery — shipping a change

The shared rules (`~/.config/agents/AGENTS.md`) point here. Read this before
you open, review or merge a PR, roll a change out, start from or stop on a
ticket, or hand work to another agent. Policy:
`~/.config/agents/change-risk.toml`; rationale: dotfiles
`docs/autonomous-delivery.md`.

## The path to production

push → PR → green CI → the review its tier requires → merge → release → the
repo's normal rollout (for example a GitOps image-bump PR) → confirm the new
version is live. None of these steps needs extra confirmation, except an R3
change's interview and approval, and the hard-to-reverse cases in the shared
rules. Follow the repo's own rollout rules.

## Git, around a merge

- Re-fetch `origin/main` before rebasing or pushing; another session may have
  pushed.
- Refresh main right after every merge: `git pull --ff-only`. If it fails,
  check `git status` and stash or commit uncommitted changes first, because
  the reset below destroys them. The cause is then commits leaked onto local
  main; rescue them, never push them:
  `git branch fix/rescued-work && git reset --hard origin/main`, then PR them.
- A rebase merge rewrites SHAs, so verify a merge by tree diff
  (`git diff HEAD origin/main --stat` empty), not `git branch --contains`.
- Branch a fan-out from what is landing, not from `origin/main`. If any
  dispatched agent's work depends on an open PR, start every worktree from
  that PR's branch (`git worktree add <path> -b <branch> origin/<pr-branch>`;
  `gwta` takes no start point) and tell each agent its base and what is
  pending in it. A stale base yields claims the open PR falsifies, and each
  diff still reads fine alone.

## Risk tiers in practice

- Put the tier on the PR and ticket as labels (PRs: `risk/R2`, `tag/prd`;
  tickets: `risk-R2`), and the rationale in the PR description.
- Evidence from the model scoreboard can raise what a model may do
  (`lanes.toml`), never what a tier requires.
- Read your own diff before you open a PR. Merge R0–R2 yourself once the gate
  is met, by the repo's rebase merge. Leave R3 for the human, or for the
  captain on a recorded chat approval (below). After merging, run the repo's
  rollout and confirm it live.

## Pull requests

- A PR merges only when its gate is met: all checks green; every review
  thread and bot or security finding fixed or explicitly justified
  (cross-check the code-scanning API `state=open`, not just the comment
  thread); the review its tier requires done by an agent and its findings
  addressed; the rationale and `risk/` label recorded in the description.
- R3 approval is the owner's own review, chat message naming that PR or
  `Approve` on its approval card, never an agent's. A card approves only the
  head it names, so ask again after a push. Ask with one question card per
  PR, the question exactly `Approve owner/repo#N at <full 40-char head sha>?`,
  options `Approve` and `Not yet`, single choice. Never answer such a card
  yourself. The captain merges on it only through
  `merge-captain approve-from-chat`: `--card` for the card, or `--quote` with
  the owner's whole T3 message, exactly
  `approve owner/repo#N <full 40-char head sha>`. Show them that line as the
  fallback, and that a retraction must name owner/repo#N.
- A PR that needs an approving review is opened as the bot. GitHub blocks
  self-approval and these repos have one maintainer, so one opened under the
  human's `gh` auth can only merge by bypass. Before `gh pr create`, check
  the base branch for a required approval or CODEOWNERS gate in both rulesets
  (`gh api repos/<owner>/<repo>/rules/branches/<base>`) and classic protection
  (`.../branches/<base>/protection`); an access error is not a "no". If gated,
  author it as `jdwlabs-agent-bot` (jdwlabs repos; elsewhere, say so first).
  Method: dotfiles `docs/bot-authored-prs.md`. The merge captain approves
  R0–R2 org PRs as `merge-captain-approver` once the tier's review is done.
- Link every PR to the T3 Code thread that owns it (where the
  `link_pull_request` tool exists): right after it is created, including PRs
  a subagent opened — tell subagents to return the PR URL — and before
  finishing, compare `list_thread_pull_requests` with the PRs you touched.
- Title `type(scope): short description`, under 70 chars. The body is for the
  reviewer, about 150 words at most, only sections with content: *Why* (1–3
  sentences); *Needs attention* — risky spots as `file:line` and the feedback
  wanted; *Risk/rollout* only if any; *Verified* — what was actually run, one
  line each. No file-by-file lists, restated diff, pasted prompts, logs or
  unticked checkboxes. Every claim must match the final diff, so rewrite the
  body after the last push.
- In a review loop, fix only what each finding is about. Decline what the
  reviewer marked nit or out of scope with a one-line reason on the thread —
  but not a security finding or one from the tier's required review. File
  out-of-scope work worth doing as a follow-up ticket.
- Before rebasing a stale PR, decide modernize, rework or close, and say
  which on the PR; closing needs the owner's OK. Your own branch, meaning one this
  thread created, may be force-pushed after a rebase with `--force-with-lease`
  pinned to the pre-rebase head SHA, never the default branch. Every other
  force-push needs the owner's
  OK, including a PR from an earlier thread or another agent.

## Tickets

- One ticket, one worktree, one thread. Name the thread and branch after the
  ticket key. Orchestration state lives in the ticket or Epic, not in a long
  thread; start a fresh thread rather than continue one past a few hundred
  turns.
- When stuck, file a ticket and keep going. Stuck means the same fix failed
  twice, a tool or credential is missing, or the next step needs a decision
  only the owner can make. Also file out-of-scope work you find. Use the
  `jira-followup` skill (agents without skills: create a Task in
  `stream key`'s project under its "Agent follow-ups" Epic with the same
  fields): no confirmation, label `agent-filed` (add `needs-human` when only
  the owner can unblock it), duplicate check first, never in `OPS`.
- On stopping, comment on the ticket: what is done, what remains, the branch
  or PR, the next step. A fresh agent must be able to resume from that alone.
- Agents move tickets to In Progress, Blocked and Review. Only a human sets
  Done, except for a ticket whose PR you merged, rolled out and verified live.
- Blocked is for a started ticket that cannot go on until something outside
  your control happens: the owner's answer, a sign-in, another ticket, someone
  else. Comment what blocks it, who can clear it and the next step; add
  `needs-human` when that is the owner, or a `Blocks` link when it is a ticket.
  Waiting for CI, a review or an R3 merge approval is Review, not Blocked.
  Move it back to In Progress when work resumes.

## Handing work to another agent

- Sonnet is the default workhorse. Opus is for planning, a final or R3
  review, security, and what Sonnet failed. Free lanes take bounded work.
- `agent-pace assign --class <class> --risk <tier> --ticket <KEY>` suggests a
  lane within the weekly quota and `agent-eval record` logs how it went; the
  `task-dispatch` skill walks through both. Use them when the choice of lane
  matters; if a lane fails, take the next one on its ladder rather than retry
  the same model.
- Inspect the worktree of every delegated task before trusting its summary.
