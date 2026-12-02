# Global Claude Instructions

Loads every session, so it stays small; detail goes in skills or dotfiles
`docs/`. Rules every agent shares are imported below; this file holds only
what is specific to Claude Code.

@~/.config/agents/AGENTS.md

## Claude Code

- Subagents default to Sonnet (`CLAUDE_CODE_SUBAGENT_MODEL`): leave `model`
  unset for implementation, research, reports and routine review. Pass
  `model: "haiku"` for search, summarizing and log reading, and
  `model: "opus"` only for a final pre-merge review, a security review, an
  architecture decision, or a bug Sonnet already failed on. Do a small task
  yourself: every subagent starts with about 44K tokens of context before it
  reads anything.
- Claude usage is the scarce resource, and long threads are where it goes:
  each call re-reads the whole conversation, and a thread resumed after an
  hour idle writes it all again. When a thread has grown large (a few hundred
  turns, or past roughly 250K tokens), say so and suggest a fresh one for the
  next piece of work. Near the session limit, hand bulk or mechanical work to
  another provider (routing table: dotfiles `docs/agentic-workflow.md`).
- Long-running loops (`/loop`, `gnhf`) get hard caps: maximum iterations, a
  token budget and an explicit stop condition.
- Skills run with full agent permissions, and popular ones have benchmarked
  worse while costing more. Install one only after reading it
  (`docs/agentic-workflow.md`).
- Ship path: the `/no-mistakes` pipeline (intent → rebase → review →
  test+evidence → docs → lint → push → PR → CI babysit). Rewrite the long body
  it generates to the PR-body rule (`gh pr edit --body-file`). It stops at a
  green PR; carry on through merge and rollout.
- Worktrees: native `EnterWorktree` in agent sessions (branches fresh from
  origin); `superpowers:using-git-worktrees` when one is needed mid-task.
  Concurrent subagents touching git each get `isolation: "worktree"`. Neither
  takes a start point: for a fan-out over an open PR, create the worktrees
  with `git worktree add` from the PR branch instead.
- Agent-facing CLIs: invoke the `axi` skill when building, modifying, or
  reviewing one (`axi-quickref` for a fast check).
- Memory: in a t3-scratch or no-project session, write it under the stream's
  grouping-folder project dir, never the scratch dir.
