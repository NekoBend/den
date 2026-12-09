import { atom, read, update } from 'claude-code'
import type { EngineInterface, On } from 'claude-code'

import type { EditedFile } from '../types'

import { resetDecides, restoreDecides, snapshotDecides } from './decides'
import { resetInbox } from './messages'
import { resetWork } from './work'
import { refreshRepo } from './repo'
import type { DecidesSnapshot } from './decides'
import { resetFiles, restoreFiles, snapshotFiles } from './edit-view'
import {
  recordTurnEnd,
  resetTimes,
  resetTurnEnds,
  restoreTimes,
  restoreTurnEnds,
  snapshotTimes,
  snapshotTurnEnds,
} from './times'
import type { TurnEnd } from './times'

// What a restart keeps: the session's state lives while the session runs, so
// each session's is saved to the mod's store (a JSON file of its own under
// Claude Code's configuration directory, 4 MiB in all) at the end of each
// turn and when the session ends, and read back when it starts again
// (claude --resume or --continue). The newest KEEP_SESSIONS sessions are kept.
// Which session the state holds: a /clear or a resume goes on in the same
// process under another session id with no session.start (types:
// SessionEndInput), so the state is checked against the id before it is
// added to or saved, and swapped when the id moved.
const loadedSession = atom({ plugin: 'den-view', key: 'loadedSession' } as const, null)
const INDEX = 'sessions'
const KEEP_SESSIONS = 20
const VERSION = 1

type Snapshot = {
  version: number
  savedAt: number
  decides: DecidesSnapshot
  times: Array<{ key: string; at: number }>
  // Absent in a snapshot from before turn ends were kept.
  turnEnds?: TurnEnd[]
  files: EditedFile[]
}

const keyOf = (id: string) => `session:${id}`

function isSnapshot(value: unknown): value is Snapshot {
  const v = value as Partial<Snapshot> | undefined
  return (
    typeof v === 'object' &&
    v !== null &&
    v.version === VERSION &&
    Array.isArray(v.decides?.items) &&
    v.decides.items.every(one => typeof one?.id === 'string' && typeof one.n === 'number') &&
    Array.isArray(v.times) &&
    Array.isArray(v.files)
  )
}

export async function saveSession($: EngineInterface): Promise<void> {
  try {
    const id = await $.session.id()
    // The state belongs to another session (switched, not yet swapped):
    // saving it under this id would overwrite this session's own save.
    if ((await read($, loadedSession)) !== id) {
      return
    }
    const snapshot: Snapshot = {
      version: VERSION,
      savedAt: await $.clock.now(),
      decides: await snapshotDecides($),
      times: await snapshotTimes($),
      turnEnds: await snapshotTurnEnds($),
      files: await snapshotFiles($),
    }
    const index = await $.store.get(INDEX)
    const others = (Array.isArray(index) ? index.filter((one): one is string => typeof one === 'string') : []).filter(
      one => one !== id,
    )
    // Make room before writing: drop the sessions past KEEP_SESSIONS - 1
    // others, so the store's 4 MiB limit is met before the new save, not
    // after it. A save still refused drops the oldest other and tries once
    // more.
    const kept = others.slice(-(KEEP_SESSIONS - 1))
    for (const old of others.slice(0, others.length - kept.length)) {
      await $.store.delete(keyOf(old))
    }
    try {
      await $.store.set(keyOf(id), snapshot)
    } catch {
      const oldest = kept.shift()
      if (oldest === undefined) {
        return
      }
      await $.store.delete(keyOf(oldest))
      await $.store.set(INDEX, [...kept])
      await $.store.set(keyOf(id), snapshot)
    }
    await $.store.set(INDEX, [...kept, id])
  } catch {
    // A save that fails (no session id, a full store) leaves the last one.
  }
}

// At the session's start: what was saved for it, put back where the session
// holds nothing yet (a hot reload keeps its state and is left alone); the
// DECIDE items' texts come from the transcript.
async function restoreSession($: EngineInterface, id: string): Promise<void> {
  try {
    const stored = await $.store.get(keyOf(id))
    const saved = isSnapshot(stored) ? stored : undefined
    // The main thread's messages, newest 2000, each with its row id.
    const read = await $.session.messages({ last: 2000 })
    const replies =
      'deny' in read
        ? []
        : read.flatMap(one =>
            one.role === 'assistant' && one.uuid ? [{ uuid: one.uuid, text: one.text }] : [],
          )
    await restoreDecides($, replies, saved?.decides)
    if (saved) {
      await restoreTimes($, saved.times)
      if (Array.isArray(saved.turnEnds)) {
        await restoreTurnEnds($, saved.turnEnds)
      }
      await restoreFiles($, saved.files)
    }
  } catch {
    // Nothing to restore, or no transcript to read: start empty.
  }
}

// Makes the state the current session's: at the start, and before the state
// is added to, a session id other than the one the state was loaded for
// empties it and restores what was saved for the new id. A hot reload keeps
// the id and the state.
export async function ensureSession($: EngineInterface): Promise<void> {
  let id: string
  try {
    id = await $.session.id()
  } catch {
    return
  }
  if ((await read($, loadedSession)) === id) {
    return
  }
  await resetDecides($)
  await resetTimes($)
  await resetTurnEnds($)
  await resetFiles($)
  await resetInbox($)
  await resetWork($)
  await restoreSession($, id)
  await update($, loadedSession, () => id)
}

export function registerPersist(on: On): void {
  on('turn.complete', async ($, e, next) => {
    const done = await next(e)
    if (e.agentId === undefined) {
      await recordTurnEnd($, e.answer, e.durationMs)
      await saveSession($)
      await refreshRepo($)
    }
    return done
  })
  // The ending session's state is saved under its id. After a /clear or a
  // resume the process goes on under another id, so the state is emptied
  // and marked unloaded; the next row loads the new session's.
  on('session.end', async ($, e, next) => {
    await saveSession($)
    if (e.reason === 'clear' || e.reason === 'resume') {
      await resetDecides($)
      await resetTimes($)
      await resetTurnEnds($)
      await resetFiles($)
      await resetInbox($)
      await resetWork($)
      await update($, loadedSession, () => null)
    }
    return next(e)
  })
}
