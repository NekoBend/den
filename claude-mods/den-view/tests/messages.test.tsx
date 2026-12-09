import { expect, test } from 'claude-code/testing'

import { inboxFrom, inboxText } from '../hooks/messages'

const BAND = {
  plugin: 'den-view',
  component: 'AbovePrompt',
  surface: 'terminal',
  props: { hasSurvey: false, bodyColumns: 100 },
} as const

test("another sender's row is kept for the messages pane, counted in the band until the pane opens", async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('clock.now', () => ({ value: new Date(2026, 11, 9, 1, 37).getTime() }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  await $.session.append({
    message: {
      type: 'user',
      role: 'user',
      content: [{ type: 'text', text: '<cross-session-message from="bridge:x" from-name="Manager">ping from Manager</cross-session-message>' }],
    },
    door: 'delivery',
    origin: { kind: 'peer' },
    uuid: 'm1',
  } as never)
  // The person's own prompt is not a message.
  await $.session.append({
    message: { type: 'user', role: 'user', content: [{ type: 'text', text: 'hello' }] },
    door: 'prompt',
    origin: { kind: 'composer' },
    uuid: 'u1',
  } as never)
  const band = await $.ui.mount(BAND as never)
  expect(await band.find({ type: 'Text', text: /^Messages: 1/ })).toBeDefined()
  await band.press({ key: 'messages' })
  expect(await band.find({ type: 'Text', text: /^Messages:/ })).toBeUndefined()
  await band.unmount()
  const pane = await $.ui.mount({
    plugin: 'den-view',
    component: 'Pane',
    requestId: 'den-view-messages',
    surface: 'terminal',
    props: { title: 'Messages', isFocused: false, bodyColumns: 80 },
  } as never)
  expect(await pane.find({ type: 'Text', text: /\[Manager\]$/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: 'ping from Manager' })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: 'hello' })).toBeUndefined()
  await pane.unmount()
})

test("a row's text and sender as the messages pane shows them", () => {
  expect(inboxText('<task-notification><summary>Agent "x" finished</summary><result>long</result></task-notification>')).toBe('Agent "x" finished')
  expect(inboxText('<a>one</a>\n\n\n\ntwo')).toBe('one\n\ntwo')
  // A delivery keeps its message alone, not the engine's lines around it.
  expect(
    inboxText('Another Claude session sent a message:\n<cross-session-message from="x" from-name="den">\nPing.\n</cross-session-message>\n\nThis came from another Claude session...'),
  ).toBe('Ping.')
  expect(inboxFrom('<cross-session-message from-name="Manager" from="bridge:1">x</cross-session-message>', 'peer')).toBe('Manager')
  expect(inboxFrom('<agent-message from="general-purpose">x</agent-message>', 'peer-send-message')).toBe('general-purpose')
  // Review A-mods-den-view-275-2: the body's own markup and a quoted
  // envelope stay; the sender is the outer envelope's.
  expect(inboxText('<cross-session-message>Use <Widget /> here.</cross-session-message>')).toBe('Use <Widget /> here.')
  expect(
    inboxText('<cross-session-message from-name="den">Before <cross-session-message from-name="x">quoted</cross-session-message> AFTER</cross-session-message>'),
  ).toBe('Before <cross-session-message from-name="x">quoted</cross-session-message> AFTER')
  expect(inboxFrom('<cross-session-message from-name="den">a <cross-session-message from-name="x">q</cross-session-message></cross-session-message>', 'peer')).toBe('den')
  expect(inboxFrom('plain', 'task-notification')).toBe('Notification')
  expect(inboxFrom('plain', 'peer')).toBe('Session')
})

test('a long message shows its first lines until More', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  const long = Array.from({ length: 9 }, (_, i) => `line ${i}`).join('\n')
  await $.session.append({
    message: { type: 'user', role: 'user', content: [{ type: 'text', text: `<cross-session-message from-name="den">${long}</cross-session-message>` }] },
    door: 'delivery',
    origin: { kind: 'peer' },
    uuid: 'm2',
  } as never)
  const pane = await $.ui.mount({
    plugin: 'den-view',
    component: 'Pane',
    requestId: 'den-view-messages',
    surface: 'terminal',
    props: { title: 'Messages', isFocused: false, bodyColumns: 80 },
  } as never)
  expect(await pane.find({ type: 'Text', text: /line 8/ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /3 more lines/ })).toBeDefined()
  await pane.press({ key: 'more-m2' })
  expect(await pane.find({ type: 'Text', text: /line 8/ })).toBeDefined()
  await pane.unmount()
})

test('review A-mods-den-view-275-3: the unseen count goes on past the 200 entries kept', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  const deliver = (i: number) =>
    $.session.append({
      message: { type: 'user', role: 'user', content: [{ type: 'text', text: `<cross-session-message from-name="den">m${i}</cross-session-message>` }] },
      door: 'delivery',
      origin: { kind: 'peer' },
      uuid: `m${i}`,
    } as never)
  for (let i = 0; i < 200; i++) {
    await deliver(i)
  }
  const band = await $.ui.mount(BAND as never)
  await band.press({ key: 'messages' })
  await band.unmount()
  await deliver(200)
  const again = await $.ui.mount(BAND as never)
  expect(await again.find({ type: 'Text', text: /^Messages: 1 / })).toBeDefined()
  await again.unmount()
})
