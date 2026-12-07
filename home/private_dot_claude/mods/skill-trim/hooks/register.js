// Skills stay registered, so the Skill tool still runs them by name; only the
// listing Claude reads each session drops them.
export const HIDDEN_SKILLS = [
  'atlassian:capture-tasks-from-meeting-notes',
  'atlassian:generate-status-report',
  'atlassian:jira-sprint-dashboard',
  'atlassian:search-company-knowledge',
  'atlassian:spec-to-backlog',
  'atlassian:triage-issue',
  'superpowers:diagnosing-superpowers',
  'superpowers:writing-skills',
  // Desktop-app-only tools that never exist on a Linux devbox.
  'anthropic-skills:built-in-browser',
  'anthropic-skills:chrome-browser',
  'anthropic-skills:computer-use',
  // Never invoked across this box's session history.
  'anthropic-skills:docs',
  'anthropic-skills:docx',
  'anthropic-skills:import-memory',
  'anthropic-skills:morning',
  'anthropic-skills:pdf',
  'anthropic-skills:pptx',
  'anthropic-skills:skill-creator',
  'anthropic-skills:xlsx',
]

// superpowers opens every session with a bootstrap telling Claude to check
// the skill list before each task. The Skill tool already says that, and in
// 30 days the bootstrap bought 16 superpowers invocations across 182 sessions,
// so it is dropped whatever the rest of it says; the skills stay listed and
// callable. The marker counts only as the first words of an entry, after the
// tag the bootstrap wraps itself in, so another plugin's context that merely
// quotes the phrase is kept.
export const SUPERPOWERS_MARKER = 'You have superpowers.'
const OPENS_WITH_MARKER = new RegExp(
  '^\\s*(?:<[^>\\n]+>\\s*)?' + SUPERPOWERS_MARKER.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'),
)

// A description can span several lines and paragraphs, so a hidden entry is
// skipped until the next "- name:" bullet rather than the next blank line.
export function trimListing(text, hidden = HIDDEN_SKILLS) {
  const drop = new Set(hidden)
  const out = []
  let skipping = false
  for (const line of text.split('\n')) {
    const bullet = /^- (\S+?):(?: |$)/.exec(line)
    if (bullet) skipping = drop.has(bullet[1])
    if (!skipping) out.push(line)
  }
  return out.join('\n')
}

export function dropBootstrap(contexts) {
  return contexts.filter((c) => !OPENS_WITH_MARKER.test(c))
}

export function register(on) {
  on('prompt.attachment', { type: 'skill_listing' }, async ($, e, next) =>
    next({ ...e, text: trimListing(e.text) }),
  )

  on('classic.SessionStart', async ($, e, next) => {
    const result = await next(e)
    if (!result?.additionalContext) return result
    return { ...result, additionalContext: dropBootstrap(result.additionalContext) }
  })
}
