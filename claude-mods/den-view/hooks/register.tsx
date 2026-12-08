import type { EngineInterface, Register } from 'claude-code'

import { DECIDES_PANE, DECIDES_TITLE, registerDecides } from './decides'
import { CONTEXT_PANE, CONTEXT_TITLE, registerContext } from './context'
import { ensureSession, registerPersist } from './persist'
import { loadTimes } from './times'
import { EDITS_PANE, EDITS_TITLE, registerEdits } from './edit-view'
import { MESSAGES_PANE, MESSAGES_TITLE, markInboxSeen, registerMessages } from './messages'
import { registerLabels } from './labels'

const PLUGIN = 'den-view'
export const COMMAND = 'view'

// The panes /view opens, by the word after it.
const PANES: Record<string, { id: string; title: string }> = {
  decides: { id: DECIDES_PANE, title: DECIDES_TITLE },
  edits: { id: EDITS_PANE, title: EDITS_TITLE },
  context: { id: CONTEXT_PANE, title: CONTEXT_TITLE },
  messages: { id: MESSAGES_PANE, title: MESSAGES_TITLE },
}
export const USAGE = `/${COMMAND} decides: the open DECIDE: items; /${COMMAND} edits: the files this session edited; /${COMMAND} context: how full the context window is; /${COMMAND} messages: what other sessions, notifications and timers sent.`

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
    description: 'Open a den-view pane: decides, edits, context or messages',
    argumentHint: 'decides | edits | context | messages',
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
    // After a reload the module's copy of the times starts empty.
    await loadTimes($)

    return next(e)
  })

  on('command.run', { command: COMMAND }, async ($, e) => {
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
  registerPersist(on)
}
