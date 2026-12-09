import { expect, test } from 'claude-code/testing'

import { labelFor, tagColor } from '../hooks/labels'
import { clockTime, shortDuration } from '../hooks/times'

test('each origin gets its label', async () => {
  expect(labelFor({ kind: 'composer' })).toBe('You')
  expect(labelFor({ kind: 'bridge' })).toBe('You')
  expect(labelFor({ kind: 'peer' }, { name: 'Manager' })).toBe('Session: Manager')
  expect(labelFor({ kind: 'peer-send-message' })).toBe('Message')
  expect(labelFor({ kind: 'peer-send-message' }, { name: 'general-purpose' })).toBe('From: general-purpose')
  expect(labelFor({ kind: 'task-notification' })).toBe('Notification')
  expect(labelFor({ kind: 'scheduled-trigger' })).toBe('Timer')
  expect(labelFor({ kind: 'plugin', name: 'notes' })).toBe('Mod: notes')
  expect(labelFor({ kind: 'unclassified' })).toBeUndefined()
})

test('on another surface a row is passed on as the engine has it', async ($, on) => {
  // Hooks the test registers sit beneath the plugin: this one sees the props
  // the mod hands to next(e).
  const seen: string[] = []
  on('ui.render', { component: 'UserMessage' }, (_, e, next) => {
    seen.push(e.props.text)
    return next(e)
  })
  for (const origin of [{ kind: 'bridge' }, { kind: 'unclassified' }] as const) {
    // Fable review 5: the phone and the desktop draw the engine's row.
    const ui = await $.ui.mount({
      plugin: 'den-view',
      surface: 'mobile',
      component: 'UserMessage',
      props: { text: 'ok', origin, isExpanded: true },
    })
    expect(await ui.keepsBeneath()).toBe(true)
    await ui.unmount()
  }
  expect(seen).toEqual(['ok', 'ok'])
})

test("the person's rows are ruled on the terminal, with no side lines; another sender's row and the phone's drawing are not", async ($, on) => {
  on('ui.render', { component: 'UserMessage' }, (_, e, next) => next(e))
  const drawn = async (surface: 'terminal' | 'mobile', kind: 'composer' | 'peer') => {
    const ui = await $.ui.mount({
      plugin: 'den-view',
      surface,
      component: 'UserMessage',
      props: { text: 'ok', origin: { kind }, isExpanded: true },
    } as never)
    const tree = await ui.drawn()
    await ui.unmount()
    return tree
  }
  // A rule over and under the row (Text lines of ─), and no Box border, so
  // copied text carries no side lines.
  const ruledRow = (tree: unknown) => JSON.stringify(tree)
  const you = ruledRow(await drawn('terminal', 'composer'))
  expect(you).toMatch(/"╭","── You ","─+","╮"/)
  expect(you).not.toMatch(/borderStyle/)
  // No background under it: under tmux one hid the labels.
  expect(you).not.toMatch(/backgroundColor/)
  expect(ruledRow(await drawn('terminal', 'peer'))).not.toMatch(/╭/)
  expect(ruledRow(await drawn('mobile', 'composer'))).not.toMatch(/╭/)
})

test("a row's label carries the time its message was stored; Claude's first block says who and when", async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('clock.now', () => ({ value: Date.UTC(2026, 11, 4, 1, 2) }))
  const seen: string[] = []
  on('ui.render', { component: 'UserMessage' }, (_, e, next) => {
    seen.push(e.props.text)
    return next(e)
  })
  await $.session.append({
    message: { type: 'user', role: 'user', content: [{ type: 'text', text: 'hello' }] },
    door: 'prompt',
    origin: { kind: 'human' },
    uuid: 'u1',
  } as never)
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'Hi there.' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'a1',
  } as never)
  const at = clockTime(Date.UTC(2026, 11, 4, 1, 2))
  const heads: Array<string | undefined> = []
  for (const text of ['hello', 'never stored']) {
    const ui = await $.ui.mount({
      plugin: 'den-view',
      surface: 'terminal',
      component: 'UserMessage',
      props: { text, origin: { kind: 'composer' }, isExpanded: true },
    })
    heads.push((await ui.find({ type: 'Text', text: /^╭── You/ }))?.text?.replace(/ ─+╮$/, ''))
    await ui.unmount()
  }
  // The terminal frames the person's row: who and when at its top, the text as it was.
  expect(heads).toEqual([`╭── You ${at}`, '╭── You'])
  expect(seen).toEqual(['hello', 'never stored'])
  const row = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'AssistantMessage',
    props: { text: 'Hi there.', isFirstOfReply: true },
  })
  expect(await row.find({ type: 'Text', text: new RegExp(`^╭── Claude ${at} ─+╮$`) })).toBeDefined()
  await row.unmount()
})

test('a row time reads as a local date and minute', () => {
  expect(clockTime(new Date(2026, 11, 4, 9, 5, 59).getTime())).toBe('2026-12-04 09:05')
})

test("another sender's row: tagged in the sender's color in the ctrl+o view, left out of the transcript otherwise", async ($, on) => {
  const seen: string[] = []
  on('ui.render', { component: 'UserMessage' }, (_, e, next) => {
    seen.push(e.props.text)
    return next(e)
  })
  const ui = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'UserMessage',
    props: { text: 'ping', origin: { kind: 'peer' }, from: { name: 'den' }, isExpanded: true },
  } as never)
  expect(await ui.find({ type: 'Text', text: '[Session: den]' })).toMatchObject({ props: { color: 'magenta' } })
  await ui.unmount()
  expect(seen).toEqual(['ping'])

  // Folded, the row is left out of the transcript: it is in /view messages.
  const folded = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'UserMessage',
    props: { text: '\nping\nmore', origin: { kind: 'peer' }, from: { name: 'den' }, isExpanded: false },
  } as never)
  expect(await folded.find({ type: 'Text' })).toBeUndefined()
  await folded.unmount()
  expect(seen).toEqual(['ping'])
  expect([tagColor('task-notification'), tagColor('scheduled-trigger'), tagColor('unclassified')]).toEqual(['gray', 'cyan', undefined])
})

test("a command's output is ruled on the terminal, dim, red when it failed", async ($, on) => {
  on('ui.render', { component: 'CommandOutput' }, (_, e, next) => next(e))
  for (const isErrored of [false, true]) {
    const ui = await $.ui.mount({
      plugin: 'den-view',
      surface: 'terminal',
      component: 'CommandOutput',
      props: { command: 'context', args: 'all', text: 'Context usage', isErrored },
    } as never)
    // Ruled, no side lines: dim rules, red ones when the command failed.
    const rule = await ui.find({ type: 'Text', text: /^╰─+╯$/ })
    expect(rule).toMatchObject(isErrored ? { props: { color: 'red' } } : { props: { dimColor: true } })
    expect(JSON.stringify(await ui.drawn())).not.toMatch(/borderStyle/)
    expect(await ui.keepsBeneath()).toBe(true)
    await ui.unmount()
  }
})

test('review A-mods-den-view-9: a text stored more than once gives its rows no time', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('clock.now', () => ({ value: Date.UTC(2026, 11, 4, 1, 2) }))
  for (const uuid of ['u1', 'u2']) {
    await $.session.append({
      message: { type: 'user', role: 'user', content: [{ type: 'text', text: 'ok' }] },
      door: 'prompt',
      origin: { kind: 'human' },
      uuid,
    } as never)
  }
  const ui = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'UserMessage',
    props: { text: 'ok', origin: { kind: 'composer' }, isExpanded: true },
  })
  expect(await ui.find({ type: 'Text', text: /^╭── You ─+╮$/ })).toBeDefined()
  await ui.unmount()
})

test("the reply that ended a turn carries the turn's length and end; the engine's line for that turn is left out", async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('turn.complete', (_, e) => ({ text: e.answer }))
  on('clock.now', () => ({ value: new Date(2026, 11, 9, 1, 36, 30).getTime() }))
  const lines: string[] = []
  on('ui.render', { component: 'TurnDuration' }, (_, e, next) => {
    lines.push(`${e.props.word} ${e.props.durationMs}`)
    return next(e)
  })
  // The turn's final text, stored as a reply block, then the turn's end.
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'All done.' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'a9',
  } as never)
  await $.turn.complete({ answer: 'All done.', durationMs: 2_000, isAborted: false, turnId: 't1', reason: 'answer' } as never)
  // Review A-mods-den-view-275-4: a turn whose final text no block holds
  // keeps the engine's line.
  await $.turn.complete({ answer: 'Never stored.', durationMs: 7_000, isAborted: false, turnId: 't2', reason: 'answer' } as never)
  const reply = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'AssistantMessage',
    props: { text: 'All done.', isFirstOfReply: true },
  })
  expect(await reply.find({ type: 'Text', text: /^╭── Claude 2026-\d\d-\d\d \d\d:\d\d ── 2s · done 01:36 ─+╮$|^╭── Claude ── 2s · done 01:36 ─+╮$/ })).toBeDefined()
  await reply.unmount()
  const line = (durationMs: number, extra = {}) =>
    $.ui.mount({
      plugin: 'den-view',
      surface: 'terminal',
      component: 'TurnDuration',
      props: { word: 'Cooked', durationMs, ...extra },
    } as never)
  for (const props of [[2_000, {}], [9_000, {}], [7_000, {}], [2_000, { waitingFor: { agents: 1, workflows: 0 } }]] as const) {
    const ui = await line(props[0], props[1])
    await ui.unmount()
  }
  // Placed on the heading: left out. Another turn's line, or one waiting on
  // agents: the engine's.
  expect(lines).toEqual(['Cooked 9000', 'Cooked 7000', 'Cooked 2000'])
  expect(shortDuration(64_000)).toBe('1m 4s')
})
