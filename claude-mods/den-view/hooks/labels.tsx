import { ruled } from './draw'
import { OTHER_SENDERS } from './messages'
import { isTurnOnHeading, timeOf } from './times'
import type { On } from 'claude-code'

// The label a row's origin gets, or undefined to leave the row as it is.
// The origin is the engine's own stamp (UserMessage props.origin), never the
// row's text, so a message cannot claim another sender by what it says.
export function labelFor(
  origin: { kind: string; name?: string; server?: string },
  from?: { name: string },
): string | undefined {
  switch (origin.kind) {
    // A prompt sent from the phone over Remote Control can reach the session
    // as typed at the terminal (seen 2026-12-04), so where the person typed
    // is not told: both are You.
    case 'composer':
    case 'bridge':
      return 'You'
    case 'peer':
      return from ? `Session: ${from.name}` : 'Another session'
    // A SendMessage delivery comes from another session or from one of this
    // session's own subagents, and the origin does not tell which (a
    // subagent's report was labeled a session, 2026-12-04): From.
    case 'peer-send-message':
      return from ? `From: ${from.name}` : 'Message'
    case 'task-notification':
      return 'Notification'
    case 'scheduled-trigger':
      return 'Timer'
    case 'plugin':
      return origin.name ? `Mod: ${origin.name}` : 'Mod'
    case 'channel':
      return origin.server ? `Channel: ${origin.server}` : 'Channel'
    default:
      return undefined
  }
}

// The theme colors of the frames round the person's rows and Claude's.
export const USER_FRAME = 'suggestion'
export const CLAUDE_FRAME = 'claude'
// The backgrounds under the person's rows and Claude's replies: dark tints
// off a dark terminal's own ground, blue for the person, red for Claude, so
// the two read apart at a glance. Strong enough that tmux's 256 colors
// (where #1c2633 and #2b1f24 fell onto the ground itself) keep them apart:
// these land on 256-color 17 (dark blue) and 52 (dark red) at the nearest.
export const USER_BACKGROUND = '#00005f'
export const CLAUDE_BACKGROUND = '#5f0000'

// Each sender's tag color on the terminal: the person's and Claude's are their
// frames' theme colors; the rest are plain terminal colors, one per kind, so
// a session's message, a notification and a timer read apart at a glance.
export function tagColor(kind: string): string | undefined {
  switch (kind) {
    case 'composer':
    case 'bridge':
      return USER_FRAME
    case 'peer':
    case 'peer-send-message':
      return 'magenta'
    case 'task-notification':
      return 'gray'
    case 'scheduled-trigger':
      return 'cyan'
    case 'plugin':
      return 'blue'
    case 'channel':
      return 'green'
    default:
      return undefined
  }
}

export function registerLabels(on: On): void {
  // Drawing only: the stored message and what the model reads stay as they
  // were. A label goes in front of the row's text on every surface; on the
  // terminal the person's own rows (typed there or on the phone) are framed.
  on('ui.render', { component: 'UserMessage' }, async ($, e, next) => {
    const label = labelFor(e.props.origin, e.props.from)
    // The label carries the time the message was stored, when the mod saw it.
    const at = label === undefined ? undefined : await timeOf($, e.props.text)
    const head = at === undefined ? label : `${label} ${at}`
    const isPersons = e.props.origin.kind === 'composer' || e.props.origin.kind === 'bridge'
    if (e.surface === 'terminal' && isPersons) {
      // Ruled as Claude's replies are: who and when on the rule over it.
      const { Box, Text } = $.ui.resolve(e)
      return ruled(
        { Box, Text },
        { color: USER_FRAME, head, columns: e.viewport?.columns, background: USER_BACKGROUND },
        await next(e),
      )
    }
    const color = tagColor(e.props.origin.kind)
    // Another sender's row has its own pane (/view messages): the terminal's
    // transcript leaves it out, so the conversation stands alone. The ctrl+o
    // view draws it here, tagged.
    if (e.surface === 'terminal' && OTHER_SENDERS.has(e.props.origin.kind) && !e.props.isExpanded) {
      const { Box } = $.ui.resolve(e)
      return <Box />
    }
    if (e.surface === 'terminal' && head !== undefined && color !== undefined) {
      const { Box, Text } = $.ui.resolve(e)
      // Expanded (the ctrl+o view), the tag heads the engine's row. A folded
      // row never comes here: its sender's rows go to the messages pane.
      return (
        <Box flexDirection="column">
          <Text color={color} bold>
            [{head}]
          </Text>
          {await next(e)}
        </Box>
      )
    }
    // Other surfaces draw the row as the engine does.
    return next(e)
  })

  // A slash command's output row: on the terminal, between dim rules (red
  // when the command failed); the engine draws the output between them. The
  // command's own line stands right above it, so the rules name nothing.
  on('ui.render', { component: 'CommandOutput' }, async ($, e, next) => {
    if (e.surface !== 'terminal') {
      return next(e)
    }
    const { Box, Text } = $.ui.resolve(e)
    const look = { columns: e.viewport?.columns, ...(e.props.isErrored ? { color: 'red' } : {}) }
    return ruled({ Box, Text }, look, await next(e))
  })

  // The engine's line that closes a turn (Cooked for 2s · done 1:36 AM): left
  // out on the terminal where the reply that ended the turn carries its
  // length and end on its heading. A line that waits on agents, the ctrl+o
  // view, and a turn the mod cannot place keep the engine's line.
  on('ui.render', { component: 'TurnDuration' }, async ($, e, next) => {
    if (e.surface !== 'terminal' || e.props.isExpanded || e.props.waitingFor !== undefined) {
      return next(e)
    }
    if (!(await isTurnOnHeading($, e.props.durationMs))) {
      return next(e)
    }
    const { Box } = $.ui.resolve(e)
    return <Box />
  })
}
