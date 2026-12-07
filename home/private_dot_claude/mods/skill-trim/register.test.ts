import { expect, test } from 'claude-code/testing'
import { HIDDEN_SKILLS, dropBootstrap, trimListing } from './hooks/register.js'

const LISTING = [
  'The following skills are available for use with the Skill tool:',
  '',
  '- axi: Agent eXperience Interface.',
  '- superpowers:writing-skills: First paragraph.',
  '',
  'Second paragraph of a hidden description.',
  '',
  '- anthropic-skills:docx: Word documents.',
  '- claude-api: Reference for the Claude API.',
  'TRIGGER — read BEFORE opening the target file.',
  '- atlassian:triage-issue: Triage bug reports.',
  'A continuation line of a hidden skill.',
  '- superpowers:brainstorming: You MUST use this before any creative work.',
].join('\n')

const LONG_BOOTSTRAP = '<EXTREMELY_IMPORTANT>\nYou have superpowers.\n\nIF A SKILL APPLIES YOU MUST USE IT.\n</EXTREMELY_IMPORTANT>'

test('drops hidden namespaced skills with their continuation lines', () => {
  const out = trimListing(LISTING)
  expect(out).not.toContain('anthropic-skills:docx')
  expect(out).not.toContain('atlassian:triage-issue')
  expect(out).not.toContain('continuation line of a hidden skill')
  expect(out).not.toContain('Second paragraph of a hidden description')
})

test('keeps visible skills and their continuation lines', () => {
  const out = trimListing(LISTING)
  expect(out).toContain('- axi: Agent eXperience Interface.')
  expect(out).toContain('TRIGGER — read BEFORE opening the target file.')
  expect(out).toContain('- superpowers:brainstorming:')
  expect(out).toContain('The following skills are available')
})

test('hides exactly the nineteen agreed skills', () => {
  expect(HIDDEN_SKILLS.length).toBe(19)
})

test('hides un-namespaced skills too', () => {
  const out = trimListing('- plain-skill: An un-namespaced skill.\n- axi: Agent eXperience Interface.', ['plain-skill'])
  expect(out).not.toContain('plain-skill')
  expect(out).toContain('- axi:')
})

test('the skill listing reaching Claude is trimmed', async ($, on) => {
  on('prompt.attachment', ($, e) => ({ text: e.text }))
  const r = await $.prompt.attachment({ type: 'skill_listing', text: LISTING, origin: { kind: 'engine' } })
  expect(r.text).not.toContain('anthropic-skills:docx')
  expect(r.text).toContain('superpowers:brainstorming')
})

test('other attachments pass through untouched', async ($, on) => {
  on('prompt.attachment', ($, e) => ({ text: e.text }))
  const r = await $.prompt.attachment({ type: 'date', text: LISTING, origin: { kind: 'engine' } })
  expect(r.text).toBe(LISTING)
})

test('the bootstrap is dropped whatever its wording, and other contexts stay', () => {
  const revised = LONG_BOOTSTRAP + '\nNew upstream routing rule.'
  expect(dropBootstrap([LONG_BOOTSTRAP, 'remember: notes loaded', revised])).toEqual(['remember: notes loaded'])
})

test('a context that only quotes the marker is kept', () => {
  const quoting = 'The superpowers plugin opens with "You have superpowers."'
  const untagged = '  You have superpowers.\nUse them.'
  expect(dropBootstrap([quoting, 'x You have superpowers. y', LONG_BOOTSTRAP, untagged])).toEqual([
    quoting,
    'x You have superpowers. y',
  ])
})

test('a session start reaches Claude without the bootstrap', async ($, on) => {
  on('classic.SessionStart', () => ({ additionalContext: [LONG_BOOTSTRAP, 'remember: notes loaded'] }))
  const r = await $.classic.SessionStart({ source: 'startup' })
  expect(r.additionalContext).toEqual(['remember: notes loaded'])
})

test('a SessionStart with no context is left alone', async ($, on) => {
  on('classic.SessionStart', () => ({}))
  const r = await $.classic.SessionStart({ source: 'clear' })
  expect(r.additionalContext).toBeUndefined()
})
