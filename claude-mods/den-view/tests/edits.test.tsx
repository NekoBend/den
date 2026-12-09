import { expect, test } from 'claude-code/testing'
import type { Engine } from 'claude-code/testing'

import { countPatch, countResult, diffSource, editedPath, shownPath } from '../hooks/edits'
import { runTime } from '../hooks/work'
import { DIFF_COLORS } from '../hooks/draw'

test('the counts, the path and the summary line', async () => {
  const patch = [{ oldStart: 1, oldLines: 2, newStart: 1, newLines: 3, lines: [' a', '-b', '+c', '+d'] }]
  expect(countPatch(patch)).toEqual({ added: 2, removed: 1 })
  expect(countPatch(undefined)).toEqual({ added: 0, removed: 0 })
  expect(editedPath('Edit', { file_path: '/w/a.ts' })).toBe('/w/a.ts')
  expect(editedPath('NotebookEdit', { notebook_path: '/w/n.ipynb' })).toBe('/w/n.ipynb')
  expect(editedPath('Read', { file_path: '/w/a.ts' })).toBeUndefined()
  expect(shownPath('/workspace/den/a.ts', '/workspace')).toBe('den/a.ts')
  expect(shownPath('/etc/x', '/workspace')).toBe('/etc/x')
  expect(shownPath('/tmp/claude-1/s/9/scratchpad/d.py', '/workspace')).toBe('…/scratchpad/d.py')
  expect(diffSource([{ oldStart: 3, oldLines: 1, newStart: 3, newLines: 2, lines: ['-a', '+b', '+c'] }])).toBe('@@ -3,1 +3,2 @@\n-a\n+b\n+c')
})

const PANE = {
  plugin: 'den-view',
  component: 'Pane',
  requestId: 'den-view-edits',
  props: {
    title: 'Edited files',
    isFocused: false,
    bodyColumns: 60,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 20 },
    view: {},
  },
} as const


// Focus mode (on from the start) leaves tool rows out of the transcript;
// the tests of how those rows draw switch it off as the Settings pane does.
async function focusOff($: Engine): Promise<void> {
  const home = await $.ui.mount({
    plugin: 'den-view',
    component: 'Pane',
    requestId: 'den-view-settings',
    surface: 'terminal',
    props: { title: 'Settings', isFocused: false, bodyColumns: 80 },
  } as never)
  await home.press({ key: 'settings-focus' })
  await home.unmount()
}

const PATCH = [{ oldStart: 1, oldLines: 1, newStart: 1, newLines: 2, lines: ['-x', '+y', '+z'] }]

test('each edit adds to its file in the pane, and a refused one does not', async ($, on) => {
  on('clock.now', () => ({ value: 1_000 }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.list', () => ({ value: [] }))
  on('command.register', () => ({ value: { command: 'view' } }))
  on('tool.call', (_, e) =>
    (e as { file_path?: string }).file_path === '/workspace/refused.ts'
      ? { deny: 'no' }
      : { result: { filePath: '/workspace/den/a.ts', structuredPatch: PATCH } },
  )
  await $.session.start({ cwd: '/workspace', surface: 'terminal', isInteractive: true })
  await $.tool.call({ tool: 'Edit', file_path: '/workspace/den/a.ts', old_string: 'x', new_string: 'y\nz' } as never)
  await $.tool.call({ tool: 'Edit', file_path: '/workspace/den/a.ts', old_string: 'x', new_string: 'y\nz' } as never)
  await $.tool.call({ tool: 'Edit', file_path: '/workspace/refused.ts', old_string: 'x', new_string: 'y' } as never)
  await $.tool.call({ tool: 'Read', file_path: '/workspace/den/b.ts' } as never)

  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /den\/a\.ts {2}x2 {2}\+4 -2/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /refused|b\.ts/ })).toBeUndefined()
  // Diff opens the file's kept edits, newest first, each a diff drawn line by
  // line with its + and - kept, colored on the text alone.
  expect(await pane.find({ type: 'Text', text: /^\+y$/ })).toBeUndefined()
  await pane.press({ key: 'diff-/workspace/den/a.ts' })
  expect(await pane.find({ type: 'Text', text: /^@@ -1,1 \+1,2 @@$/ })).toMatchObject({ props: { color: DIFF_COLORS.hunk } })
  expect(await pane.find({ type: 'Text', text: /^-x$/ })).toMatchObject({ props: { color: DIFF_COLORS.removed } })
  expect(await pane.find({ type: 'Text', text: /^\+y$/ })).toMatchObject({ props: { color: DIFF_COLORS.added } })
  expect(await pane.find({ type: 'Code' })).toBeUndefined()
  await pane.press({ key: 'diff-/workspace/den/a.ts' })
  expect(await pane.find({ type: 'Text', text: /^\+y$/ })).toBeUndefined()
  await pane.unmount()
})

test('a finished edit draws as one frame, open or folded as the engine has the row; its result row draws nothing', async ($, on) => {
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.list', () => ({ value: [] }))
  on('command.register', () => ({ value: { command: 'view' } }))
  const inputs: unknown[] = []
  on('ui.render', { component: 'ToolUse' }, (_, e, next) => {
    inputs.push(e.props.input)
    return next(e)
  })
  await focusOff($)
  await $.session.start({ cwd: '/workspace', surface: 'terminal', isInteractive: true })
  const row = (tool: string, input: unknown, output: unknown, isExpanded: boolean) => ({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'ToolUse',
    requestId: `t-${tool}`,
    props: { tool_use_id: `t-${tool}`, tool, input, isRunning: output === undefined, isErrored: false, isInterrupted: false, isExpanded, output },
  }) as const
  const open = await $.ui.mount(row('Edit', { file_path: '/workspace/den/a.ts' }, { filePath: '/workspace/den/a.ts', structuredPatch: PATCH }, true) as never)
  expect(await open.find({ type: 'Text', text: /^╰─+╯$/ })).toMatchObject({ props: { color: 'cyan' } })
  expect(JSON.stringify(await open.drawn())).not.toMatch(/borderStyle/)
  expect(await open.find({ type: 'Text', text: /^Edit den\/a\.ts {2}\+2 -1$/ })).toBeDefined()
  expect(await open.find({ type: 'Text', text: /^\+y$/ })).toMatchObject({ props: { color: DIFF_COLORS.added } })
  expect(await open.find({ type: 'Code' })).toBeUndefined()
  expect(await open.find({ type: 'Button' })).toBeUndefined()
  await open.unmount()
  const folded = await $.ui.mount(row('Edit', { file_path: '/workspace/den/a.ts' }, { filePath: '/workspace/den/a.ts', structuredPatch: PATCH }, false) as never)
  expect(await folded.find({ type: 'Text', text: /^\+y$/ })).toBeUndefined()
  await folded.unmount()
  const created = await $.ui.mount(
    row('Write', { file_path: '/tmp/x/scratchpad/n.py' }, { type: 'create', filePath: '/tmp/x/scratchpad/n.py', content: Array.from({ length: 12 }, (_, i) => `l${i}`).join('\n') + '\n', structuredPatch: [] }, true) as never,
  )
  expect(await created.find({ type: 'Text', text: /^Write …\/scratchpad\/n\.py {2}\+12 -0 \(new file\)$/ })).toBeDefined()
  expect(await created.find({ type: 'Text', text: /4 more lines/ })).toBeDefined()
  await created.unmount()
  // Running: the engine's row, the path made short.
  const running = await $.ui.mount(row('Write', { file_path: '/workspace/b.md' }, undefined, true) as never)
  await running.unmount()
  expect(inputs).toEqual([{ file_path: 'b.md' }])
  const result = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'ToolResult',
    requestId: 't-Edit',
    props: { tool_use_id: 't-Edit', tool: 'Edit', output: { filePath: '/workspace/den/a.ts' }, isErrored: false, isExpanded: false },
  } as never)
  expect(await result.find({ type: 'Text' })).toBeUndefined()
  await result.unmount()
})

test('a file a Write created counts its content as added', () => {
  expect(countResult({ type: 'create', content: 'a\nb\nc\n', structuredPatch: [] })).toEqual({ added: 3, removed: 0 })
  expect(countResult({ type: 'update', content: 'a\n', structuredPatch: [] })).toEqual({ added: 0, removed: 0 })
})

test("a folded group of edits keeps the engine's fold", async ($, on) => {
  on('ui.open', () => ({ value: { isPlaced: true } }))
  const seen: boolean[] = []
  on('ui.render', { component: 'ToolGroup' }, (_, e, next) => {
    seen.push(e.props.isExpanded)
    return next(e)
  })
  const call = (tool: string) => ({ tool_use_id: `c-${tool}`, tool, input: {}, isRunning: false, isErrored: false })
  await focusOff($)
  const ui = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'ToolGroup',
    props: { calls: [call('Edit'), call('Write')], isActive: false, isExpanded: false },
  } as never)
  await ui.unmount()
  expect(seen).toEqual([false])
})

test("a command's row is ruled in the shell color; an agent's row, whose result is a row of its own, is the engine's", async ($, on) => {
  on('ui.open', () => ({ value: { isPlaced: true } }))
  const row = (tool: string, input: unknown, output: unknown, isErrored = false) =>
    ({
      plugin: 'den-view',
      surface: 'terminal',
      component: 'ToolUse',
      requestId: `t-${tool}`,
      props: { tool_use_id: `t-${tool}`, tool, input, isRunning: false, isErrored, isInterrupted: false, isExpanded: true, output },
    }) as const
  await focusOff($)
  for (const [isErrored, color] of [[false, 'bashBorder'], [true, 'red']] as const) {
    const bash = await $.ui.mount(row('Bash', { command: 'ls' }, { stdout: '' }, isErrored) as never)
    expect(await bash.find({ type: 'Text', text: /^╰─+╯$/ })).toMatchObject({ props: { color } })
    expect(await bash.keepsBeneath()).toBe(true)
    await bash.unmount()
  }
  for (const tool of ['Agent', 'Read', 'Grep']) {
    const other = await $.ui.mount(row(tool, {}, {}) as never)
    expect(await other.find({ type: 'Text', text: /^╰─+╯$/ })).toBeUndefined()
    expect(await other.keepsBeneath()).toBe(true)
    await other.unmount()
  }
})

test('every finished call goes to the work pane with its run time; focus leaves tool rows out of the transcript', async ($, on) => {
  let now = 1_000
  on('clock.now', () => ({ value: (now += 1_200) }))
  on('tool.call', () => ({ result: { stdout: '' } }))
  await $.tool.call({ tool: 'Bash', tool_use_id: 'b1', command: 'sleep 1' } as never)
  const pane = await $.ui.mount({
    plugin: 'den-view',
    component: 'Pane',
    requestId: 'den-view-work',
    surface: 'terminal',
    props: { title: 'Work', isFocused: false, bodyColumns: 80 },
  } as never)
  expect(await pane.find({ type: 'Text', text: /^ {3}1\.2s $/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /^sleep 1$/ })).toBeDefined()
  await pane.unmount()
  // Focus is on from the start: a finished tool row draws nothing.
  const row = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'ToolUse',
    requestId: 't-b1',
    props: { tool_use_id: 'b1', tool: 'Bash', input: { command: 'sleep 1' }, isRunning: false, isErrored: false, isInterrupted: false, isExpanded: true, output: { stdout: '' } },
  } as never)
  expect(await row.find({ type: 'Text' })).toBeUndefined()
  await row.unmount()
  expect([runTime(120), runTime(3_400), runTime(125_000)]).toEqual(['120ms', '3.4s', '2m 5s'])
})

test("the work pane lines its columns up and folds each command to a line until it shows them whole", async ($, on) => {
  on('tool.call', () => ({ result: { stdout: '' } }))
  const command = `cd /workspace/private && grep -nE 'a|b' ${'x'.repeat(300)}\nsecond line`
  await $.tool.call({ tool: 'Bash', tool_use_id: 'b2', command } as never)
  await $.tool.call({ tool: 'Write', tool_use_id: 'w2', file_path: '/tmp/n.md', content: 'x' } as never)
  const pane = await $.ui.mount({
    plugin: 'den-view',
    component: 'Pane',
    requestId: 'den-view-work',
    surface: 'terminal',
    props: { title: 'Work', isFocused: false, bodyColumns: 80 },
  } as never)
  // The tool column is as wide as the longest name: Bash pads to Write's 5.
  expect(await pane.find({ type: 'Text', text: /^Bash $/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /^Write$/ })).toBeDefined()
  // The fixed columns never shrink beside a long command.
  const drawn = JSON.stringify(await pane.drawn())
  expect(drawn).toMatch(/"flexShrink":0\},"children":\[\{"type":"Text","props":\{"color":"bashBorder"/)
  // Folded: the first line, marked as having more.
  expect(await pane.find({ type: 'Text', text: /second line/ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /x{300} …$/ })).toMatchObject({ props: { wrap: 'truncate-end' } })
  await pane.press({ key: 'work-whole' })
  const whole = await pane.find({ type: 'Text', text: /second line$/ })
  expect(whole?.text).toContain('x'.repeat(300))
  expect(whole?.props.wrap).toBeUndefined()
  await pane.unmount()
})

test('review A-mods-den-view-275-1: focus keeps a failed or interrupted row, an errored result, and a group that is not calls alone', async ($, on) => {
  const row = (id: string, extra: Record<string, unknown>) =>
    ({
      plugin: 'den-view',
      surface: 'terminal',
      component: 'ToolUse',
      requestId: id,
      props: { tool_use_id: id, tool: 'Bash', input: { command: 'false' }, isRunning: false, isErrored: false, isInterrupted: false, isExpanded: true, output: { stdout: '' }, ...extra },
    }) as const
  for (const extra of [{ isErrored: true }, { isInterrupted: true }]) {
    const ui = await $.ui.mount(row(`r-${Object.keys(extra)[0]}`, extra) as never)
    expect(await ui.keepsBeneath()).toBe(true)
    await ui.unmount()
  }
  const result = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'ToolResult',
    requestId: 'r-res',
    props: { tool_use_id: 'r-res', tool: 'Bash', output: { stdout: '' }, isErrored: true, isExpanded: false },
  } as never)
  expect(await result.keepsBeneath()).toBe(true)
  await result.unmount()
  const call = { tool_use_id: 'c1', tool: 'Read', input: {}, isRunning: false, isErrored: false }
  for (const [isCallsOnly, isKept] of [[true, false], [false, true]] as const) {
    const group = await $.ui.mount({
      plugin: 'den-view',
      surface: 'terminal',
      component: 'ToolGroup',
      props: { calls: [call], isActive: false, isExpanded: false, isCallsOnly },
    } as never)
    expect(await group.keepsBeneath()).toBe(isKept)
    await group.unmount()
  }
})
