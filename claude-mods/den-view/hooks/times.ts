import { atom, read, update } from 'claude-code'
import type { EngineInterface, SessionAppendInput } from 'claude-code'

// When each message of the main thread was stored, by a hash of its text:
// the transcript's rows carry no time or id, so a row finds its time by its
// text. Rows of a text stored more than once go without a time.
const times = atom({ plugin: 'den-view', key: 'rowTimes' } as const, [], {
  shape: 'row-times-1',
})
// Enough that a repeated text's first copy rarely leaves before its last.
const KEEP = 1500

// A short hash of a text (FNV-1a, 32 bits), its ends' blank space ignored.
export function textKey(text: string): string {
  let h = 0x811c9dc5
  for (const ch of text.trim()) {
    h ^= ch.codePointAt(0) ?? 0
    h = Math.imul(h, 0x01000193) >>> 0
  }
  return h.toString(36)
}

// A date and time as the rows show them, the session's local time:
// 2026-12-04 09:05.
export function clockTime(at: number): string {
  const d = new Date(at)
  const two = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())} ${two(d.getHours())}:${two(d.getMinutes())}`
}

// The time a row's text was stored, or undefined when it never was (a row
// drawn before its message is stored, or one this mod did not see).
// A row drawing its time reads it here first: a read of the state while
// drawing would subscribe the row, and every stored message writes the
// state, so every row would redraw on every message (the Fable review).
// Only a row with no time yet reads the state, to be drawn again when it
// comes. The copy is filled by each record and restore, and from the state
// at session.start (after a reload).
const known = new Map<string, number[]>()

function remember(key: string, at: number): void {
  known.set(key, [...(known.get(key) ?? []), at])
}

// Fills the copy from the state, outside any drawing.
export async function loadTimes($: EngineInterface): Promise<void> {
  known.clear()
  for (const one of await read($, times)) {
    remember(one.key, one.at)
  }
}

export async function timeOf($: EngineInterface, text: string): Promise<string | undefined> {
  // Rows carry no id, so a row finds its time by its text. When several
  // stored messages share the text ("ok", "continue"), the row cannot tell
  // which it is, and takes no time rather than another one's.
  const key = textKey(text)
  const seen = known.get(key)
  if (seen !== undefined) {
    return seen.length === 1 && seen[0] !== undefined ? clockTime(seen[0]) : undefined
  }
  const found = (await read($, times)).filter(one => one.key === key)
  return found.length === 1 && found[0] ? clockTime(found[0].at) : undefined
}

// Records the texts of a stored message of the main thread with the time.
// Called from the mod's one session.append hook (decides.tsx): a plugin has
// one hook per event without a matcher.
export async function recordTimes($: EngineInterface, e: SessionAppendInput): Promise<void> {
  if (e.agentId || (e.message.type !== 'user' && e.message.type !== 'assistant')) {
    return
  }
  const content = e.message.content
  const texts =
    typeof content === 'string'
      ? [content]
      : (Array.isArray(content) ? content : []).flatMap(block =>
          block.type === 'text' && typeof block.text === 'string' ? [block.text] : [],
        )
  const fresh = texts.filter(text => text.trim() !== '')
  if (fresh.length === 0) {
    return
  }
  try {
    const at = await $.clock.now()
    for (const text of fresh) {
      remember(textKey(text), at)
    }
    await update($, times, list => [...list, ...fresh.map(text => ({ key: textKey(text), at }))].slice(-KEEP))
  } catch {
    // No clock (a host without one): the rows go without a time, and the
    // rest of the hook that called this goes on.
  }
}

export async function snapshotTimes($: EngineInterface): Promise<Array<{ key: string; at: number }>> {
  return [...(await read($, times))]
}

export async function resetTimes($: EngineInterface): Promise<void> {
  known.clear()
  await update($, times, () => [])
}

// After a restart, when the session holds no times yet.
export async function restoreTimes($: EngineInterface, saved: Array<{ key: string; at: number }>): Promise<void> {
  if ((await read($, times)).length === 0) {
    await update($, times, () => saved.slice(-KEEP))
    await loadTimes($)
  }
}

// How each main-loop turn ended: a hash of its final visible text (the last
// reply's), how long it ran and when it ended. The reply whose text it is
// carries the length and the end on its heading, and the engine's own line
// for the turn (Cooked for 2s · done 1:36 AM) is then not drawn.
const turnEnds = atom({ plugin: 'den-view', key: 'turnEnds' } as const, [], {
  shape: 'turn-ends-1',
})
const KEEP_TURNS = 300

export type TurnEnd = { key: string; durationMs: number; at: number }

// Records a main-loop turn's end. Called from the mod's one turn.complete
// hook (persist.ts).
export async function recordTurnEnd($: EngineInterface, answer: string, durationMs: number): Promise<void> {
  if (answer.trim() === '') {
    return
  }
  try {
    const at = await $.clock.now()
    await update($, turnEnds, list => [...list, { key: textKey(answer), durationMs, at }].slice(-KEEP_TURNS))
  } catch {
    // No clock: the turn goes without its end on the heading.
  }
}

// A turn's length as the engine's line writes it: 3s, 1m 4s, 2h 5m.
export function shortDuration(ms: number): string {
  const s = Math.max(0, Math.round(ms / 1000))
  if (s < 60) {
    return `${s}s`
  }
  if (s < 3600) {
    return `${Math.floor(s / 60)}m ${s % 60}s`
  }
  return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`
}

// The end of the turn whose final text this is: when exactly one recorded
// turn ended with it (a text that ended several turns cannot tell which).
export async function turnEndOf($: EngineInterface, text: string): Promise<TurnEnd | undefined> {
  const key = textKey(text)
  const found = (await read($, turnEnds)).filter(one => one.key === key)
  return found.length === 1 ? found[0] : undefined
}

// Whether a turn of this length is on its reply's heading, so the engine's
// line for it can be left out: one
// recorded turn ran this long, and its final text is told apart from every
// other turn's, so its reply's heading carries it.
export async function isTurnOnHeading($: EngineInterface, durationMs: number): Promise<boolean> {
  const list = await read($, turnEnds)
  const same = list.filter(one => one.durationMs === durationMs)
  const only = same.length === 1 ? same[0] : undefined
  if (only === undefined || list.filter(one => one.key === only.key).length !== 1) {
    return false
  }
  // The turn's final text was stored as a reply block of its own, once (a
  // heading finds its turn by that block's text); a turn whose final text no
  // block holds keeps the engine's line.
  const blocks = (await read($, times)).filter(one => one.key === only.key)
  return blocks.length === 1
}

export async function snapshotTurnEnds($: EngineInterface): Promise<TurnEnd[]> {
  return [...(await read($, turnEnds))]
}

export async function resetTurnEnds($: EngineInterface): Promise<void> {
  await update($, turnEnds, () => [])
}

export async function restoreTurnEnds($: EngineInterface, saved: TurnEnd[]): Promise<void> {
  if ((await read($, turnEnds)).length === 0) {
    await update($, turnEnds, () => saved.slice(-KEEP_TURNS))
  }
}
