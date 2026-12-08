import { expect, test } from 'claude-code/testing'

import { contextLine, shortTokens, statusLine } from '../hooks/context'

test('tokens and the status line read short', () => {
  expect([shortTokens(840), shortTokens(84_400), shortTokens(1_234_567)]).toEqual(['840', '84k', '1.2M'])
  expect(contextLine({ tokens: 84_400, window: 200_000, percent: 42 })).toBe('Context 42% (84k / 200k)')
  expect(contextLine({ window: 200_000 })).toBeUndefined()
})

const BAND = {
  plugin: 'den-view',
  component: 'AbovePrompt',
  surface: 'terminal',
  props: { hasSurvey: false, bodyColumns: 120 },
} as const

test('each context measurement shows in the band; the status line is no longer pinned', async ($, on) => {
  const lines: Array<string | undefined> = []
  on('ui.status', (_, e) => {
    lines.push(e.text)
    return { value: undefined }
  })
  on('session.measure', (_, e) => ({ changed: e.changed }))
  await $.session.measure({ context: { tokens: 84_400, window: 200_000, percent: 42 }, rateLimits: [], changed: ['context'] })
  await $.session.measure({ context: { window: 200_000 }, rateLimits: [], changed: ['cost'] })
  const band = await $.ui.mount(BAND as never)
  expect(await band.find({ type: 'Text', text: /^Context 42% \(84k \/ 200k\) {2}/ })).toBeDefined()
  expect(await band.find({ key: 'home' })).toBeDefined()
  await band.unmount()
  expect(lines).toEqual([])
})

test('the pane draws the fill and each category in use', async ($, on) => {
  on('session.usage', () => ({
    value: {
      startedAt: 0,
      rateLimits: [],
      context: {
        window: 200_000,
        tokens: 50_000,
        percent: 25,
        breakdown: {
          categories: [
            { name: 'System prompt', tokens: 20_000, color: 'promptBorder', isDeferred: false, kind: 'used' },
            { name: 'Messages', tokens: 30_000, color: 'claude', isDeferred: false, kind: 'used' },
            { name: 'MCP tools', tokens: 9_000, color: 'inactive', isDeferred: true, kind: 'deferred' },
            { name: 'Free space', tokens: 150_000, color: 'inactive', isDeferred: false, kind: 'free' },
          ],
          totalTokens: 50_000,
          maxTokens: 200_000,
          rawMaxTokens: 200_000,
          autocompactSource: 'model-default',
          percentage: 25,
          gridRows: [],
          model: 'claude-test',
          memoryFiles: [{ path: '/x/CLAUDE.md', tokens: 4_000, type: 'User' }],
          mcpTools: [],
          agents: [],
          isAutoCompactEnabled: true,
          apiUsage: null,
        },
      },
    },
  }))
  const pane = await $.ui.mount({
    plugin: 'den-view',
    component: 'Pane',
    requestId: 'den-view-context',
    surface: 'terminal',
    props: { title: 'Context', isFocused: false, bodyColumns: 60 },
  } as never)
  expect(await pane.find({ type: 'Text', text: /Messages/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /MCP tools/ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /^\s*30k\s+15%$/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /CLAUDE\.md/ })).toBeDefined()
  await pane.unmount()
})

test('the band carries the model and the effort of the last turn, then the context fill', async ($, on) => {
  on('session.measure', (_, e) => ({ changed: e.changed }))
  on('session.model', () => ({ value: 'Opus 5.5' }))
  on('classic.Stop', () => ({}))
  await $.session.measure({ context: { tokens: 57_000, window: 1_000_000, percent: 6 }, rateLimits: [], changed: ['context'] })
  await $.classic.Stop({ stop_hook_active: false, effort: { level: 'high' } } as never)
  // A subagent's turn end changes nothing.
  await $.classic.Stop({ stop_hook_active: false, agent_id: 'a1', effort: { level: 'low' } } as never)
  const band = await $.ui.mount(BAND as never)
  expect(await band.find({ type: 'Text', text: /^Opus 5\.5 · high · Context 6% \(57k \/ 1\.0M\) {2}/ })).toBeDefined()
  await band.unmount()
  expect(statusLine('Opus 5.5', undefined, null)).toBe('Opus 5.5')
  expect(statusLine(undefined, undefined, null)).toBeUndefined()
})
