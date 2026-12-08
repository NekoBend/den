import { atom, read, update } from 'claude-code'
import type { EngineInterface, On, SessionAppendInput } from 'claude-code'

import { tagColor } from './labels'
import { clockTime } from './times'

export const MESSAGES_PANE = 'den-view-messages'
export const MESSAGES_TITLE = 'Messages'

// Rows from senders other than the person (another session, a SendMessage
// delivery, a task's notification, a timer, a mod, a channel): kept here and
// listed in their own pane, so the transcript holds the conversation alone.
export const OTHER_SENDERS = new Set([
  'peer',
  'peer-send-message',
  'task-notification',
  'scheduled-trigger',
  'plugin',
  'channel',
])

export type InboxEntry = { id: string; kind: string; from: string; text: string; at: number }

const inbox = atom({ plugin: 'den-view', key: 'inbox' } as const, [], { shape: 'inbox-1' })
// How many entries the person has seen: those there when the pane last opened.
const inboxSeen = atom({ plugin: 'den-view', key: 'inboxSeen' } as const, 0)
const KEEP = 200
const MAX_TEXT = 4000
// The lines of an entry the pane shows until More opens it.
const SHOWN_LINES = 6
// The entries the person opened with More, by id.
const openMessages = atom({ plugin: 'den-view', key: 'openMessages' } as const, [], {
  shape: 'open-messages-1',
})

// A row's text as the pane shows it: a notification's summary when it has
// one, the engine's markup taken out, blank runs folded.
export function inboxText(raw: string): string {
  // The message itself: what a delivery's envelope (<cross-session-message>,
  // <agent-message>, any <...-message>) holds, without the engine's lines
  // around it (who sent it, how to treat it); else a notification's summary;
  // else the whole row.
  const enveloped = /<([a-z-]+-message)\b[^>]*>([\s\S]*?)<\/\1>/.exec(raw)?.[2]
  const summary = /<summary>([\s\S]*?)<\/summary>/.exec(raw)?.[1]
  const body = (enveloped ?? summary ?? raw).replace(/<\/?[a-zA-Z][^>]*>/g, '')
  return body.replace(/\n{3,}/g, '\n\n').trim().slice(0, MAX_TEXT)
}

// The sender's name where the row's own markup gives one (from-name, or a
// from attribute), else the kind of sender.
export function inboxFrom(raw: string, kind: string): string {
  const named = /from-name="([^"]+)"/.exec(raw)?.[1] ?? /\bfrom="([^"]+)"/.exec(raw)?.[1]
  if (named) {
    return named
  }
  const kinds: Record<string, string> = {
    'task-notification': 'Notification',
    'scheduled-trigger': 'Timer',
    plugin: 'Mod',
    channel: 'Channel',
  }
  return kinds[kind] ?? 'Session'
}

// Records a stored row from another sender. Called from the mod's one
// session.append hook (decides.tsx).
export async function recordInbox($: EngineInterface, e: SessionAppendInput): Promise<void> {
  if (e.agentId || e.message.type !== 'user' || !OTHER_SENDERS.has(e.origin.kind)) {
    return
  }
  const content = e.message.content
  const raw = (Array.isArray(content) ? content : [])
    .flatMap(block => (block.type === 'text' && typeof block.text === 'string' ? [block.text] : []))
    .join('\n')
  if (raw.trim() === '') {
    return
  }
  let at = 0
  try {
    at = await $.clock.now()
  } catch {
    // No clock: the entry goes without a time.
  }
  const entry: InboxEntry = { id: e.uuid, kind: e.origin.kind, from: inboxFrom(raw, e.origin.kind), text: inboxText(raw), at }
  await update($, inbox, list => [...list.filter(one => one.id !== entry.id), entry].slice(-KEEP))
}

// How many entries came since the pane last opened.
export async function inboxUnseen($: EngineInterface): Promise<number> {
  return Math.max(0, (await read($, inbox)).length - (await read($, inboxSeen)))
}

// Marks every entry seen: when the pane opens.
export async function markInboxSeen($: EngineInterface): Promise<void> {
  const count = (await read($, inbox)).length
  await update($, inboxSeen, () => count)
}

export async function resetInbox($: EngineInterface): Promise<void> {
  await update($, inbox, () => [])
  await update($, inboxSeen, () => 0)
}

export function registerMessages(on: On): void {
  // The pane: the newest first, each with its time, its sender's tag in the
  // sender's color and its text.
  on('ui.render', { component: 'Pane', requestId: MESSAGES_PANE }, async ($, e) => {
    const { Box, Button, Text } = $.ui.resolve(e)
    const list = [...(await read($, inbox))].reverse()
    const opened = await read($, openMessages)
    if (list.length === 0) {
      return <Text dimColor>No messages from other senders yet.</Text>
    }
    return (
      <Box flexDirection="column">
        {list.map(one => (
          <Box key={`msg-${one.id}`} flexDirection="column" marginBottom={1}>
            <Text wrap="truncate-end">
              {one.at > 0 && <Text dimColor>{clockTime(one.at).slice(5)} </Text>}
              <Text color={tagColor(one.kind) ?? 'gray'} bold>
                [{one.from}]
              </Text>
            </Text>
            {(() => {
              // Long ones show their first lines until More opens them.
              const lines = one.text.split('\n')
              const isOpen = opened.includes(one.id)
              const isLong = lines.length > SHOWN_LINES
              return (
                <Box flexDirection="column">
                  <Text>{isLong && !isOpen ? lines.slice(0, SHOWN_LINES).join('\n') : one.text}</Text>
                  {isLong && (
                    <Box flexDirection="row">
                      <Text dimColor>{isOpen ? '' : `… ${lines.length - SHOWN_LINES} more lines `}</Text>
                      <Button
                        key={`more-${one.id}`}
                        label={isOpen ? 'Less' : 'More'}
                        onPress={() =>
                          update($, openMessages, now =>
                            now.includes(one.id) ? now.filter(id => id !== one.id) : [...now, one.id].slice(-KEEP),
                          )
                        }
                      />
                    </Box>
                  )}
                </Box>
              )
            })()}
          </Box>
        ))}
      </Box>
    )
  })
}
