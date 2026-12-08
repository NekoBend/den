import { othersToClose } from '../hooks/work'
import { expect, test } from 'claude-code/testing'
import type { CommandInfo } from 'claude-code'

import { USAGE } from '../hooks/register'

test('/view decides and /view edits open their panes; anything else shows the usage', async ($, on) => {
  const opened: string[] = []
  on('command.list', () => ({ value: [] }))
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('ui.open', (_, e) => {
    opened.push(e.id)
    return { value: { isPlaced: true } }
  })
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  const run = (args: string) => $.command.run({ command: 'view', args } as never)
  expect((await run('decides')).text).toBe('DECIDE pane opened.')
  expect((await run(' Edits ')).text).toBe('Edited files pane opened.')
  expect((await run('')).text).toBe('den-view panes opened.')
  expect((await run('other')).text).toBe(USAGE)
  expect(opened).toEqual([
    'den-view-decides',
    'den-view-edits',
    // Alone: every pane, DECIDE again in front.
    'den-view-decides',
    'den-view-messages',
    'den-view-work',
    'den-view-edits',
    'den-view-context',
    'den-view-settings',
    'den-view-decides',
  ])
})

test('/view is registered unless another source has the name', async ($, on) => {
  const registered: string[] = []
  const toasts: string[] = []
  let listed: CommandInfo[] = [{ name: 'view', description: '', source: 'plugin', plugin: 'den-view' }]
  on('command.list', () => ({ value: listed }))
  on('command.register', (_, e) => {
    registered.push(e.name)
    return { value: { command: e.name } }
  })
  on('ui.toast', (_, e) => {
    toasts.push(e.text)
    return { value: undefined }
  })
  on('session.start', (_, e) => ({ cwd: e.cwd }))

  // Free, or this plugin's own from an earlier load: registered.
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  expect(registered).toEqual(['view'])

  // A skill's or another plugin's: left alone, and the person is told.
  listed = [{ name: 'view', description: '', source: 'user' }]
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  expect(registered).toEqual(['view'])
  expect(toasts).toEqual(["/view is already user's; den-view did not register it."])
})

test("the person's × on one of den-view's tabs closes the rest; the mod's own close and another pane do not", () => {
  expect(othersToClose('person', 'den-view-work')).toEqual([
    'den-view-decides',
    'den-view-messages',
    'den-view-edits',
    'den-view-context',
    'den-view-settings',
  ])
  expect(othersToClose('plugin', 'den-view-work')).toEqual([])
  expect(othersToClose('unload', 'den-view-work')).toEqual([])
  expect(othersToClose('person', 'someone-else')).toEqual([])
})
