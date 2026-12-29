import { expect, mock, test } from 'claude-code/testing'
import { formatElapsed, formatTokens, register, rowBody, safeText, width } from './hooks/register.js'

const NOW = 1_800_000_000_000
const AGENT = {
  id: 'a1',
  type: 'Explore',
  status: 'running',
  description: 'searching for callers',
  label: 'reading files',
  startTime: NOW - 180_000,
  tokenCount: 12_400,
  columns: 120,
}
const plain = (s: string) => s.replace(/\x1b\[[0-9;]*m/g, '')

test('a running agent shows its type, task, tokens and time', () => {
  expect(plain(rowBody(AGENT, NOW))).toBe('⟳ Explore  searching for callers  12k  3m0s')
})

test('a name wins over the type, and the label stands in for a missing description', () => {
  expect(plain(rowBody({ ...AGENT, name: 'scout', description: '' }, NOW))).toBe('⟳ scout  reading files  12k  3m0s')
})

test('each status has its glyph', () => {
  const glyph = (status: string) => plain(rowBody({ ...AGENT, status }, NOW))[0]
  expect(['running', 'completed', 'failed', 'killed', 'pending', 'idle'].map(glyph).join('')).toBe('⟳✓✗✗··')
})

test('only the description is cut to fit the columns', () => {
  const row = plain(rowBody({ ...AGENT, columns: 40, description: 'long description '.repeat(20) }, NOW))
  expect([...row].length).toBe(40)
  expect(row).toContain('…  12k  3m0s')
})

test('a very narrow row drops the description and keeps the rest', () => {
  expect(plain(rowBody({ ...AGENT, columns: 10 }, NOW))).toBe('⟳ Explore  12k  3m0s')
})

test('escape sequences in model text never reach the terminal', () => {
  const row = rowBody({ ...AGENT, name: 'x\x1b]8;;https://evil\x1b\\', description: 'does\rthings\x07\u202e' }, NOW)
  expect(plain(row)).toBe('⟳ x]8;;https://evil\\  does things  12k  3m0s')
  expect(safeText('one\ntwo', 400)).toBe('one two')
})

test('zero and missing numbers are left out', () => {
  expect(formatTokens(0)).toBe('')
  expect(formatTokens(999)).toBe('999')
  expect(formatElapsed(-5)).toBe('')
  expect(formatElapsed(3_720_000)).toBe('1h2m')
})

test('wide characters count as two columns', () => {
  expect(width('日本 ab')).toBe(7)
  expect(width('⏳')).toBe(2)
  const row = plain(rowBody({ ...AGENT, columns: 40, description: '日本語の説明'.repeat(10) }, NOW))
  expect(width(row)).toBeLessThanOrEqual(40)
  expect(row).toContain('…  12k  3m0s')
})

test('a nested row leaves room for its connector', () => {
  const row = plain(rowBody({ ...AGENT, columns: 40, parentId: 'p', description: 'long '.repeat(40) }, NOW))
  expect(width(row)).toBe(38)
})

const PROPS = {
  ...AGENT,
  kind: 'local_agent',
  taskStatus: 'running',
  cwd: '/',
  tokenSamples: [],
  hasRow: true,
  rowIds: ['a1'],
  isHidden: false,
}

async function mountRow($: any, on: any, props: object) {
  const clock = mock.clock(on, { now: NOW })
  const seen: any[] = []
  on('ui.render', { component: 'AgentRow' }, (_: any, e: any, next: any) => {
    seen.push(e.props)
    return next(e)
  })
  const ui = await $.ui.mount({
    plugin: 'subagent-rows',
    surface: 'terminal',
    component: 'AgentRow',
    requestId: 'a1',
    props: { ...PROPS, ...props },
  })
  return { clock, seen, ui }
}

test('the row reaches the engine as its body, with the other props kept', async ($, on) => {
  const { seen, ui } = await mountRow($, on, {})
  expect(plain(seen[0].body)).toBe('⟳ Explore  searching for callers  12k  3m0s')
  expect(seen[0].isHidden).toBe(false)
  await ui.unmount()
})

test("a row the person's own setting drew is left alone", async ($, on) => {
  const { seen, ui } = await mountRow($, on, { body: 'MY OWN ROW' })
  expect(seen[0].body).toBe('MY OWN ROW')
  await ui.unmount()
})

for (const status of ['running', 'waiting']) {
  test(`the elapsed time of a ${status} agent keeps moving`, async ($, on) => {
    const { clock, seen, ui } = await mountRow($, on, { status })
    await clock.advance(5000)
    await ui.keepsBeneath()
    await clock.advance(5000)
    await ui.keepsBeneath()
    expect(plain(seen.at(-1).body)).toContain('3m10s')
    await ui.unmount()
  })
}

// The mocked clock always fires on time, so the timers here are held by hand.
function manualClock() {
  const timers: Array<() => void> = []
  const clock = { now: NOW }
  let hook: any
  register((_: string, __: object, h: any) => {
    hook = h
  })
  const $ = {
    clock: { now: async () => clock.now, after: (_: number, fn: () => void) => timers.push(fn) },
    ui: { invalidate: () => {} },
  }
  const draw = () => hook($, { props: { ...PROPS } }, (e: any) => e)
  return { clock, draw, timers }
}

test('several rows share one timer', async () => {
  const { draw, timers } = manualClock()
  await draw()
  await draw()
  await draw()
  expect(timers.length).toBe(1)
})

test('a timer that never fires is replaced, and does not double up if it fires late', async () => {
  const { clock, draw, timers } = manualClock()
  await draw()
  clock.now += 11_000
  await draw()
  expect(timers.length).toBe(2)
  timers[0]()
  await draw()
  expect(timers.length).toBe(2)
  timers[1]()
  await draw()
  expect(timers.length).toBe(3)
})

test('a finished agent starts no redraws', async ($, on) => {
  const { clock, seen, ui } = await mountRow($, on, { status: 'completed' })
  await clock.advance(30_000)
  await ui.keepsBeneath()
  expect(seen.length).toBe(1)
  await ui.unmount()
})
