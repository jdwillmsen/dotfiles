const RESET = '\x1b[0m'
const BOLD = '\x1b[1m'
// Fixed 256-colour grey, not bright-black: some terminal themes render that at
// an unreadable contrast on a dark background.
const GRAY = '\x1b[38;5;247m'
const RED = '\x1b[91m'
const GREEN = '\x1b[92m'
const CYAN = '\x1b[96m'

const REDRAW_MS = 5000

const GLYPHS = {
  running: CYAN + '⟳',
  completed: GREEN + '✓',
  failed: RED + '✗',
  killed: RED + '✗',
}

// Names, descriptions and labels are model-written text, so control characters
// are dropped before they can reach the terminal as escape sequences.
export function safeText(text, max) {
  const clean = String(text ?? '')
    .replace(/\s+/g, ' ')
    .replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/gu, '')
  return [...clean].slice(0, max).join('')
}

// Terminals draw these in two columns; counting them as one would push the
// tokens and time off the edge of the row.
const WIDE =
  /[\u1100-\u115f\u2e80-\ua4cf\uac00-\ud7a3\uf900-\ufaff\ufe30-\ufe6f\uff00-\uff60\uffe0-\uffe6\u{20000}-\u{3fffd}\p{Emoji_Presentation}]/u

export function width(text) {
  let n = 0
  for (const c of text) n += WIDE.test(c) ? 2 : 1
  return n
}

function fit(text, room) {
  if (width(text) <= room) return text
  let out = ''
  let used = 1
  for (const c of text) {
    used += width(c)
    if (used > room) break
    out += c
  }
  return out + '…'
}

export function formatTokens(n) {
  if (!(n > 0)) return ''
  return n < 1000 ? String(n) : Math.floor(n / 1000) + 'k'
}

export function formatElapsed(ms) {
  if (!(ms > 0)) return ''
  const s = Math.floor(ms / 1000)
  const m = Math.floor(s / 60)
  const h = Math.floor(m / 60)
  if (h > 0) return `${h}h${m % 60}m`
  if (m > 0) return `${m}m${s % 60}s`
  return `${s}s`
}

// The description absorbs all truncation, so status, tokens and time survive a
// narrow terminal.
export function rowBody(agent, now) {
  // The width given is a top-level row's; a nested row's connector takes two.
  const columns = (agent.columns > 0 ? agent.columns : 80) - (agent.parentId ? 2 : 0)
  const name = safeText(agent.name || agent.type, 64)
  const facts = [
    formatTokens(agent.tokenCount),
    agent.startTime > 0 ? formatElapsed(now - agent.startTime) : '',
  ].filter(Boolean)
  const tail = facts.map((f) => '  ' + GRAY + f + RESET).join('')
  const head = (GLYPHS[agent.status] ?? GRAY + '·') + RESET + ' ' + BOLD + name + RESET

  const text = safeText(agent.description || agent.label, 400)
  const used = 2 + width(name) + facts.reduce((n, f) => n + 2 + f.length, 0)
  const room = columns - used - 2
  if (text.length === 0 || room < 1) return head + tail
  return head + '  ' + GRAY + fit(text, room) + RESET + tail
}

export function register(on) {
  let rearmAt = 0

  on('ui.render', { component: 'AgentRow' }, async ($, e, next) => {
    // Already set means the person's own subagentStatusLine drew this row.
    if (e.props.body !== undefined) return next(e)

    const now = await $.clock.now()
    // A row is asked again only when its props change, which would freeze the
    // elapsed time while an agent sits in one long tool call. The deadline is a
    // time, not a flag, so a timer that never fires cannot stop later ones; one
    // that fires after being replaced does nothing, or both would keep going.
    const isLive = e.props.status === 'running' || e.props.status === 'waiting'
    if (isLive && now >= rearmAt) {
      const deadline = now + 2 * REDRAW_MS
      rearmAt = deadline
      $.clock.after(REDRAW_MS, () => {
        if (rearmAt !== deadline) return
        rearmAt = 0
        $.ui.invalidate('ui.render')
      })
    }
    return next({ ...e, props: { ...e.props, body: rowBody(e.props, now) } })
  })
}
