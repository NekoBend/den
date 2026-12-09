import { atom, read, update } from 'claude-code'
import type { EngineInterface, On } from 'claude-code'

import { DECIDES_PANE, DECIDES_TITLE } from './decides'
import { CONTEXT_PANE, CONTEXT_TITLE } from './context'
import { EDITS_PANE, EDITS_TITLE } from './edit-view'
import { MESSAGES_PANE, MESSAGES_TITLE, markInboxSeen } from './messages'
import { clockTime } from './times'

export const WORK_PANE = 'den-view-work'
export const WORK_TITLE = 'Work'
export const SETTINGS_PANE = 'den-view-settings'
export const SETTINGS_TITLE = 'Settings'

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
// Whether the work pane shows each call's whole command, wrapped, or each
// folded to its first line.
const workWhole = atom({ plugin: 'den-view', key: 'workWhole' } as const, false)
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
  // The work pane: newest first, in columns (time, tool, run time, then
  // what it was called on), so rows line up whatever the tool; the last
  // column folds to its first line, or wraps whole, as the switch says.
  on('ui.render', { component: 'Pane', requestId: WORK_PANE }, async ($, e) => {
    const { Box, Button, Text } = $.ui.resolve(e)
    const list = [...(await read($, work))].reverse()
    const isWhole = await read($, workWhole)
    if (list.length === 0) {
      return <Text dimColor>No tool calls yet.</Text>
    }
    const toolWidth = Math.min(12, Math.max(...list.map(one => one.tool.length)))
    return (
      <Box flexDirection="column">
        <Box marginBottom={1}>
          <Button
            key="work-whole"
            label={isWhole ? 'Fold to one line' : 'Show whole commands'}
            onPress={() => update($, workWhole, now => !now)}
          />
        </Box>
        {list.map((one, i) => {
          const what = `${one.isAgent ? '(agent) ' : ''}${one.what}`
          return (
            <Box key={`work-${i}-${one.id}`} flexDirection="row">
              {/* The first three columns never shrink: a long command once
                  squeezed them, dropping their spaces and wrapping them. */}
              <Box flexShrink={0}>
                <Text dimColor>{one.at > 0 ? clockTime(one.at).slice(11) : '     '} </Text>
              </Box>
              <Box flexShrink={0}>
                <Text color={one.isError ? 'red' : one.tool === 'Bash' ? 'bashBorder' : 'cyan'} bold>
                  {one.tool.slice(0, toolWidth).padEnd(toolWidth)}
                </Text>
              </Box>
              <Box flexShrink={0}>
                <Text dimColor>{(one.ms === undefined ? '' : runTime(one.ms)).padStart(7)} </Text>
              </Box>
              <Box flexGrow={1} flexShrink={1}>
                {isWhole ? (
                  <Text>{what}</Text>
                ) : (
                  <Text wrap="truncate-end">{(what.split('\n')[0] ?? '') + (what.includes('\n') ? ' …' : '')}</Text>
                )}
              </Box>
            </Box>
          )
        })}
      </Box>
    )
  })

  // The settings pane: the focus switch.
  on('ui.render', { component: 'Pane', requestId: SETTINGS_PANE }, async ($, e) => {
    const { Box, Button, Text } = $.ui.resolve(e)
    const isOn = await read($, focus)
    return (
      <Box flexDirection="column">
        <Box>
          <Button
            key="settings-focus"
            label={isOn ? 'Focus: on (tool rows in Work)' : 'Focus: off (tool rows in the transcript)'}
            onPress={() => update($, focus, now => !now)}
          />
        </Box>
        <Text dimColor>ctrl+o shows every row either way.</Text>
      </Box>
    )
  })
}

// Home: every pane at once, as tabs (DECIDE, Messages, Work, Edited files,
// Context, Settings), DECIDE in front; opening Messages counts its
// messages seen.
export async function openAll($: EngineInterface): Promise<void> {
  await markInboxSeen($)
  const panes = allPanes()
  for (const pane of panes) {
    await $.ui.open(pane)
  }
  await $.ui.open(panes[0] ?? { id: DECIDES_PANE, title: DECIDES_TITLE })
}

// The mod's panes, in the order Home opens them.
function allPanes(): Array<{ id: string; title: string }> {
  return [
    { id: DECIDES_PANE, title: DECIDES_TITLE },
    { id: MESSAGES_PANE, title: MESSAGES_TITLE },
    { id: WORK_PANE, title: WORK_TITLE },
    { id: EDITS_PANE, title: EDITS_TITLE },
    { id: CONTEXT_PANE, title: CONTEXT_TITLE },
    { id: SETTINGS_PANE, title: SETTINGS_TITLE },
  ]
}

// The × on one of the mod's tabs closes them all, as Home opened them all.
// Only the person's close does it: the mod's own closes come back here as
// origin plugin and stop, and an unload is the engine's.
export function othersToClose(origin: string, id: string): string[] {
  const ids = allPanes().map(one => one.id)
  return origin === 'person' && ids.includes(id) ? ids.filter(other => other !== id) : []
}

export function registerCloseAll(on: On): void {
  on('ui.close', async ($, e, next) => {
    const done = await next(e)
    for (const id of othersToClose(e.origin.kind, e.id)) {
      await $.ui.close({ id }).catch(() => undefined)
    }
    return done
    // Whatever goes wrong here, the close the person asked for goes through:
    // passed on if it was not yet, replayed if it was.
  }).catch(($, e, next) => next(e))
}
