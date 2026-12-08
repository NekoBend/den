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
  expect(inboxFrom('<m from-name="Manager" from="bridge:1">', 'peer')).toBe('Manager')
  expect(inboxFrom('<m from="general-purpose">', 'peer-send-message')).toBe('general-purpose')
  expect(inboxFrom('plain', 'task-notification')).toBe('Notification')
  expect(inboxFrom('plain', 'peer')).toBe('Session')
})
