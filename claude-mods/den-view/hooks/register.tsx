import type { EngineInterface, Register } from 'claude-code'

import { DECIDES_PANE, DECIDES_TITLE, registerDecides } from './decides'
import { CONTEXT_PANE, CONTEXT_TITLE, registerContext } from './context'
import { ensureSession, registerPersist } from './persist'
import { loadTimes } from './times'
import { refreshRepo, setRepoFolder } from './repo'
import { EDITS_PANE, EDITS_TITLE, registerEdits } from './edit-view'
import { MESSAGES_PANE, MESSAGES_TITLE, markInboxSeen, registerMessages } from './messages'
import { SETTINGS_PANE, SETTINGS_TITLE, WORK_PANE, WORK_TITLE, openAll, registerCloseAll, registerWork } from './work'
import { registerLabels } from './labels'

const PLUGIN = 'den-view'
export const COMMAND = 'view'

// The panes /view opens, by the word after it.
const PANES: Record<string, { id: string; title: string }> = {
  decides: { id: DECIDES_PANE, title: DECIDES_TITLE },
  edits: { id: EDITS_PANE, title: EDITS_TITLE },
  context: { id: CONTEXT_PANE, title: CONTEXT_TITLE },
  messages: { id: MESSAGES_PANE, title: MESSAGES_TITLE },
  work: { id: WORK_PANE, title: WORK_TITLE },
  settings: { id: SETTINGS_PANE, title: SETTINGS_TITLE },
}
export const USAGE = `/${COMMAND} decides: the open DECIDE: items; /${COMMAND} edits: the files this session edited; /${COMMAND} context: how full the context window is; /${COMMAND} messages: what other sessions, notifications and timers sent; /${COMMAND} work: the tool calls; /${COMMAND} settings: the focus switch; /${COMMAND} alone: every pane at once.`

// Registers /NAME unless a command of that name comes from elsewhere (a
// built-in, a skill, another plugin): then it says so and leaves it alone.
async function registerOwn($: EngineInterface, name: string): Promise<void> {
  const taken = (await $.command.list()).find(one => one.name === name && one.plugin !== PLUGIN)
  if (taken !== undefined) {
    $.ui.toast(`/${name} is already ${taken.plugin ?? taken.source}'s; ${PLUGIN} did not register it.`)
    return
  }
  await $.command.register({
    name,
    description: 'Open den-view: every pane, or one of decides, edits, context, messages, work, settings',
    argumentHint: '[decides | edits | context | messages | work | settings]',
  })
}

export const register: Register = on => {
  // The session's directory, for relative paths; session.start runs again on
  // every reload, so a module variable is enough.
  let cwd: string | undefined

  on('session.start', async ($, e, next) => {
    cwd = e.cwd
    await registerOwn($, COMMAND)
    await ensureSession($)
    // The status line an earlier version pinned: the band carries it now.
    $.ui.status(undefined)
    // After a reload the module's copy of the times starts empty.
    await loadTimes($)
    setRepoFolder(e.cwd)
    await refreshRepo($)

    return next(e)
  })

  on('command.run', { command: COMMAND }, async ($, e) => {
    // Alone, as the band's Home button: every pane at once, as tabs.
    if (e.args.trim() === '') {
      await openAll($)
      return { text: 'den-view panes opened.' }
    }
    const pane = PANES[e.args.trim().toLowerCase()]
    if (pane === undefined) {
      return { text: USAGE }
    }
    if (pane.id === MESSAGES_PANE) {
      await markInboxSeen($)
    }
    await $.ui.open(pane)

    return { text: `${pane.title} pane opened.` }
  })

  registerLabels(on)
  registerDecides(on)
  registerEdits(on, () => cwd)
  registerContext(on)
  registerMessages(on)
  registerWork(on)
  registerCloseAll(on)
  registerPersist(on)
}
