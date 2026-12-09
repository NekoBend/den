import { expect, test } from 'claude-code/testing'

import { limitLine } from '../hooks/context'
import { repoLine } from '../hooks/repo'

const BAND = {
  plugin: 'den-view',
  component: 'AbovePrompt',
  surface: 'terminal',
  props: { hasSurvey: false, bodyColumns: 140 },
} as const

test('the band shows the branch, unpushed revisions, changed files and conflicts, and the usage windows', async ($, on) => {
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.list', () => ({ value: [] }))
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('vcs.detect', () => ({ vcs: 'git', root: '/w', mainRoot: null, revision: 'abcdef123', branch: 'main', defaultBranch: 'main', remote: null }))
  on('vcs.status', () => ({
    changes: [
      { path: 'a', state: 'modified' },
      { path: 'b', state: 'untracked' },
      { path: 'c', state: 'conflict' },
    ],
    unpublished: 2,
  }))
  on('session.measure', (_, e) => ({ changed: e.changed }))
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })
  await $.session.measure({
    context: { window: 200_000 },
    rateLimits: [
      { kind: 'five_hour', percentUsed: 42.4 },
      { kind: 'seven_day', percentUsed: 10 },
    ],
    changed: ['rateLimits'],
  } as never)
  const band = await $.ui.mount(BAND as never)
  expect(await band.find({ type: 'Text', text: /^main ↑2 ±3 !1 {2}5h 42% · 7d 10%$/ })).toBeDefined()
  await band.unmount()
})

test('outside a working copy the band has no repo part', async ($, on) => {
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('ui.status', () => ({ value: undefined }))
  on('command.list', () => ({ value: [] }))
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('vcs.detect', () => null)
  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true })
  const band = await $.ui.mount(BAND as never)
  expect(await band.find({ type: 'Text', text: /main/ })).toBeUndefined()
  await band.unmount()
})

test('the repo and usage parts read short', () => {
  expect(repoLine(null)).toBeUndefined()
  expect(repoLine({ branch: 'main', changes: 0, conflicts: 0, unpublished: 0 })).toBe('main')
  expect(limitLine([])).toBeUndefined()
  expect(limitLine([{ kind: 'spend_limit', percentUsed: 3 }])).toBe('spend_limit 3%')
})
