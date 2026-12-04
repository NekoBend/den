import { expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'

const PANE = {
  plugin: 'den-view',
  component: 'Pane',
  requestId: 'den-view-decides',
  props: {
    title: 'DECIDE',
    isFocused: false,
    bodyColumns: 60,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 20 },
    view: {},
  },
} as const

// The mod's store, as a test holds it: get, set and delete on a map.
function mockStore(on: On) {
  const kept = new Map<string, unknown>()
  on('store.get', (_, e) => ({ value: kept.get(e.key) }))
  on('store.set', (_, e) => {
    kept.set(e.key, e.value)
    return { value: undefined }
  })
  on('store.delete', (_, e) => {
    kept.delete(e.key)
    return { value: undefined }
  })
  return kept
}

const REPLY = 'DECIDE: one\n- A: a\nRecommend: A.\n\nDECIDE: two\n- A: x\n- B: y\nAsk: which?'

test('the session state is saved to the store when the session ends', async ($, on) => {
  const store = mockStore(on)
  on('session.id', () => ({ value: 's1' }))
  on('clock.now', () => ({ value: 5_000 }))
  on('session.append', (_, e, next) => next(e))
  on('session.end', () => ({ sessionId: 's1' }))

  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: REPLY }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'r1',
  } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await pane.press({ key: 'done-r1:0' })
  await pane.press({ key: 'more-r1:1' })
  await pane.press({ key: 'choose-r1:1-B' })
  await pane.unmount()
  await $.session.end({ reason: 'other' } as never)
  const saved = store.get('session:s1') as { decides: { items: unknown[]; choices: unknown[] } }
  // An open item keeps its text; a done one does not.
  expect(saved.decides.items).toEqual([
    { id: 'r1:0', n: 1, isDone: true },
    { id: 'r1:1', n: 2, isDone: false, text: 'DECIDE: two\n- A: x\n- B: y\nAsk: which?' },
  ])
  expect(saved.decides.choices).toEqual([{ id: 'r1:1', text: 'B' }])
  expect(store.get('sessions')).toEqual(['s1'])
})

test('with nothing saved, the newest reply with DECIDEs comes back open and older ones done', async ($, on) => {
  mockStore(on)
  on('session.id', () => ({ value: 's2' }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.list', () => ({ value: [] }))
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('session.messages', () => ({
    value: [
      { role: 'assistant', text: 'DECIDE: old\nAsk: ?', toolUses: [], uuid: 'o1' },
      { role: 'user', text: 'ok', toolUses: [], uuid: 'u1' },
      { role: 'assistant', text: REPLY, toolUses: [], uuid: 'n1' },
    ],
  }))
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /^D1\./ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /^D2\. one$/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /^D3\. two$/ })).toBeDefined()
  await pane.unmount()
})

test('at a restart the saved numbers, done marks and choices come back over the transcript', async ($, on) => {
  const store = mockStore(on)
  store.set('session:s3', {
    version: 1,
    savedAt: 5_000,
    decides: {
      items: [
        { id: 'r1:0', n: 7, isDone: true },
        { id: 'r1:1', n: 8, isDone: false },
      ],
      choices: [{ id: 'r1:1', text: 'B' }],
      answers: [],
      folds: [],
    },
    times: [],
    files: [],
  })
  on('session.id', () => ({ value: 's3' }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.list', () => ({ value: [] }))
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('session.messages', () => ({ value: [{ role: 'assistant', text: REPLY, toolUses: [], uuid: 'r1' }] }))
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /^D7\./ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /^D8\. \[B\] two$/ })).toBeDefined()
  await pane.unmount()
})

test('review A-mods-den-view-1: an open item whose row left the transcript comes back from its saved text, its answer too', async ($, on) => {
  const store = mockStore(on)
  store.set('session:s4', {
    version: 1,
    savedAt: 5_000,
    decides: {
      items: [{ id: 'gone:0', n: 4, isDone: false, text: 'DECIDE: kept\nAsk: ?' }],
      choices: [],
      answers: [{ id: 'gone:0', text: 'use staging first' }],
      folds: [],
    },
    times: [],
    files: [],
  })
  on('session.id', () => ({ value: 's4' }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.list', () => ({ value: [] }))
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('session.messages', () => ({ value: [{ role: 'assistant', text: 'A summary after compaction.', toolUses: [], uuid: 's1' }] }))
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /^D4\. kept$/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /use staging first/ })).toBeDefined()
  await pane.unmount()
})

test('review A-mods-den-view-5: old sessions are dropped before the new save, so a full store still takes it', async ($, on) => {
  const kept = new Map<string, unknown>()
  let LIMIT = Number.POSITIVE_INFINITY
  const size = () => JSON.stringify([...kept.entries()]).length
  on('store.get', (_, e) => ({ value: kept.get(e.key) }))
  on('store.set', (_, e) => {
    const before = kept.get(e.key)
    kept.set(e.key, e.value)
    if (size() > LIMIT) {
      if (before === undefined) kept.delete(e.key)
      else kept.set(e.key, before)
      throw new Error('store full')
    }
    return { value: undefined }
  })
  on('store.delete', (_, e) => {
    kept.delete(e.key)
    return { value: undefined }
  })
  const ids = Array.from({ length: 20 }, (_, i) => `old${i}`)
  for (const id of ids) kept.set(`session:${id}`, { pad: 'x'.repeat(100) })
  kept.set('sessions', ids)
  // The store is all but full: the new save fits only once an old one goes.
  LIMIT = size() + 40
  on('session.id', () => ({ value: 'new' }))
  on('clock.now', () => ({ value: 1 }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.list', () => ({ value: [] }))
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('session.messages', () => ({ value: [] }))
  on('session.end', () => ({ sessionId: 'new' }))
  // The session loads its (empty) state first; only a loaded session saves.
  const room = LIMIT
  LIMIT = Number.POSITIVE_INFINITY
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })
  LIMIT = room
  await $.session.end({ reason: 'other' } as never)
  expect(kept.has('session:new')).toBe(true)
  expect(kept.has('session:old0')).toBe(false)
  expect((kept.get('sessions') as string[]).at(-1)).toBe('new')
  expect((kept.get('sessions') as string[]).length).toBeLessThanOrEqual(20)
})

test("Fable review 1: a /clear saves the ending session's state, empties it, and the next session starts clean", async ($, on) => {
  const store = mockStore(on)
  let id = 'c1'
  on('session.id', () => ({ value: id }))
  on('clock.now', () => ({ value: 1 }))
  on('session.append', (_, e, next) => next(e))
  on('session.messages', () => ({ value: [] }))
  on('session.end', () => ({ sessionId: id }))
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'DECIDE: old one\nAsk: ?' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'o1',
  } as never)
  await $.session.end({ reason: 'clear', sessionId: 'c1' } as never)
  const saved = store.get('session:c1') as { decides: { items: Array<{ id: string }> } }
  expect(saved.decides.items.map(one => one.id)).toEqual(['o1:0'])
  // The process goes on under another id, with no session.start.
  id = 'c2'
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'DECIDE: new one\nAsk: ?' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'n1',
  } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /old one/ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /^D1\. new one$/ })).toBeDefined()
  await pane.unmount()
  // The first session's save is left as it was.
  expect((store.get('session:c1') as { decides: { items: unknown[] } }).decides.items).toHaveLength(1)
})
