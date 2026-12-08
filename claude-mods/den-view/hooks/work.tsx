import { atom, read, update } from 'claude-code'
import type { EngineInterface, On } from 'claude-code'

import { DECIDES_PANE, DECIDES_TITLE, openCount } from './decides'
import { CONTEXT_PANE, CONTEXT_TITLE } from './context'
import { EDITS_PANE, EDITS_TITLE, editedCount } from './edit-view'
import { MESSAGES_PANE, MESSAGES_TITLE, inboxUnseen, markInboxSeen } from './messages'
import { clockTime } from './times'

export const WORK_PANE = 'den-view-work'
export const WORK_TITLE = 'Work'
export const HOME_PANE = 'den-view-home'
export const HOME_TITLE = 'den-view'

// Focus: the terminal's transcript holds the conversation (the person's
// rows and Claude's replies); tool rows, their groups and results are left
// out and listed in the work pane. On from the start; the home pane flips it.
const focus = atom({ plugin: 'den-view', key: 'focus' } as const, true)

// The session's tool calls, newest last: the tool, what it was called on,
// whether it failed, and when.
export type WorkEntry = {
  id: string
  tool: string
  what: string
  isError: boolean
  at: number
  isAgent: boolean
  // How long the call ran, in milliseconds; absent with no clock.
  ms?: number
}
const work = atom({ plugin: 'den-view', key: 'work' } as const, [], { shape: 'work-1' })
const KEEP = 300

export async function isFocus($: EngineInterface): Promise<boolean> {
  return read($, focus)
}

// What a call was made on: a command, a path, a pattern, a description, a
// URL or a prompt, whichever its arguments hold first, whole (its lines
// kept) up to WHAT_CHARS characters, so the pane can show all of it.
const WHAT_CHARS = 2000

export function workSummary(args: Record<string, unknown>): string {
  for (const key of ['command', 'file_path', 'notebook_path', 'path', 'pattern', 'description', 'url', 'query', 'prompt']) {
    const value = args[key]
    if (typeof value === 'string' && value.trim() !== '') {
      const text = value.trim()
      return text.length > WHAT_CHARS ? `${text.slice(0, WHAT_CHARS)}…` : text
    }
  }
  return ''
}

// Records one finished call. Called from the mod's one tool.call hook
// (edit-view.tsx).
export async function recordWork(
  $: EngineInterface,
  call: { tool: string; id: string; args: Record<string, unknown>; isError: boolean; isAgent: boolean; startedAt?: number },
): Promise<void> {
  let at = 0
  try {
    at = await $.clock.now()
  } catch {
    // No clock: the entry goes without a time.
  }
  const entry: WorkEntry = {
    id: call.id,
    tool: call.tool,
    what: workSummary(call.args),
    isError: call.isError,
    at,
    isAgent: call.isAgent,
    ...(call.startedAt !== undefined && at > 0 ? { ms: Math.max(0, at - call.startedAt) } : {}),
  }
  await update($, work, list => [...list, entry].slice(-KEEP))
}

// A call's run time as the work pane writes it: 120ms, 3.4s, 2m 5s.
export function runTime(ms: number): string {
  if (ms < 1000) {
    return `${ms}ms`
  }
  if (ms < 60_000) {
    return `${(ms / 1000).toFixed(1)}s`
  }
  return `${Math.floor(ms / 60_000)}m ${Math.round((ms % 60_000) / 1000)}s`
}

export async function resetWork($: EngineInterface): Promise<void> {
  await update($, work, () => [])
}

export function registerWork(on: On): void {
  on('ui.render', { component: 'Pane', requestId: WORK_PANE }, async ($, e) => {
    const { Box, Text } = $.ui.resolve(e)
    const list = [...(await read($, work))].reverse()
    if (list.length === 0) {
      return <Text dimColor>No tool calls yet.</Text>
    }
    return (
      <Box flexDirection="column">
        {/* Each call's whole command (or path, pattern, ...), wrapped at the
            pane's edge rather than cut. */}
        {list.map((one, i) => (
          <Text key={`work-${i}-${one.id}`}>
            {one.at > 0 && <Text dimColor>{clockTime(one.at).slice(11)} </Text>}
            <Text color={one.isError ? 'red' : one.tool === 'Bash' ? 'bashBorder' : 'cyan'} bold>
              {one.tool}
            </Text>
            {one.ms !== undefined && <Text dimColor> {runTime(one.ms)}</Text>}
            {one.isAgent && <Text dimColor> (agent)</Text>} {one.what}
          </Text>
        ))}
      </Box>
    )
  })

  // The home pane (/view): every pane one press away, with its count, and
  // the focus switch.
  on('ui.render', { component: 'Pane', requestId: HOME_PANE }, async ($, e) => {
    const { Box, Button, Text } = $.ui.resolve(e)
    const isOn = await read($, focus)
    const opens = [
      { key: 'decides', label: `DECIDE (${await openCount($)} open)`, pane: { id: DECIDES_PANE, title: DECIDES_TITLE } },
      { key: 'messages', label: `Messages (${await inboxUnseen($)} new)`, pane: { id: MESSAGES_PANE, title: MESSAGES_TITLE } },
      { key: 'work', label: `Work (${(await read($, work)).length} calls)`, pane: { id: WORK_PANE, title: WORK_TITLE } },
      { key: 'edits', label: `Edits (${await editedCount($)} files)`, pane: { id: EDITS_PANE, title: EDITS_TITLE } },
      { key: 'context', label: 'Context', pane: { id: CONTEXT_PANE, title: CONTEXT_TITLE } },
    ]
    return (
      <Box flexDirection="column">
        {opens.map(one => (
          <Box key={`row-${one.key}`}>
            <Button
              key={`home-${one.key}`}
              label={one.label}
              onPress={async () => {
                if (one.pane.id === MESSAGES_PANE) {
                  await markInboxSeen($)
                }
                await $.ui.open(one.pane)
              }}
            />
          </Box>
        ))}
        <Box marginTop={1} flexDirection="column">
          <Box>
            <Button
              key="home-focus"
              label={isOn ? 'Focus: on (tool rows in Work)' : 'Focus: off (tool rows in the transcript)'}
              onPress={() => update($, focus, now => !now)}
            />
          </Box>
          <Text dimColor>ctrl+o shows every row either way.</Text>
        </Box>
      </Box>
    )
  })
}
