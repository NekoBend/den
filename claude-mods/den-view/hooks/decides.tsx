import { atom, read, update } from 'claude-code'
import type { EngineInterface, On, RenderElement } from 'claude-code'

import type { Decide } from '../types'

import { CLAUDE_BACKGROUND, CLAUDE_FRAME } from './labels'
import { statusText } from './context'
import { MESSAGES_PANE, MESSAGES_TITLE, inboxUnseen, markInboxSeen, recordInbox } from './messages'
import { HOME_PANE, HOME_TITLE } from './work'
import { ensureSession } from './persist'
import { clockTime, recordTimes, shortDuration, timeOf, turnEndOf } from './times'
import { drawLabel, drawLabeled, ruled } from './draw'

import { LABEL_COLORS, answeredItems, isNeeded, itemsOf, labelParts, spacedLabels, recommendedOf, replyDraft, replyOf, segmentsOf, splitDecide, tagOf, titleOf } from './extract'

export const DECIDES_PANE = 'den-view-decides'
export const DECIDES_TITLE = 'DECIDE'
// Change the tag when Decide's fields change: it declines what an earlier
// version stored, which outlives a reload.
const items = atom({ plugin: 'den-view', key: 'decides' } as const, [], {
  shape: 'decides-2',
})
// The item whose full text the pane shows; the rest show their first line.
const shownDecide = atom({ plugin: 'den-view', key: 'shownDecide' } as const, null)
// The option the person chose for an item (A, B, ...), by its id.
const choices = atom({ plugin: 'den-view', key: 'decideChoices' } as const, [], {
  shape: 'choices-1',
})
// What the person wrote for each item in the pane, by its id.
const answers = atom({ plugin: 'den-view', key: 'decideAnswers' } as const, [], {
  shape: 'answers-1',
})
// Each DECIDE in the transcript the person folded or unfolded, by its id;
// one not here is folded.
const folds = atom({ plugin: 'den-view', key: 'decideFolds' } as const, [], {
  shape: 'folds-1',
})
// What was decided: each item as it closed (sent as an answer, or marked
// Done), with the reply it closed with, newest last.
// isSent: the reply went to Claude in a prompt; false for one marked Done in
// the pane, whose choice and answer were never sent.
export type Decision = { id: string; tag: string; title: string; reply: string; at: number; isSent?: boolean }
const decisions = atom({ plugin: 'den-view', key: 'decisions' } as const, [], {
  shape: 'decisions-1',
})
// Whether the pane shows the history of decisions.
const showHistory = atom({ plugin: 'den-view', key: 'showHistory' } as const, false)
// The most decisions kept, and how many the pane lists.
const KEEP_DECISIONS = 100
const HISTORY_SHOWN = 20
// The most items kept, open and done together.
const KEEP = 100

// The reply an item came from: the row id before its place in it.
function rowOf(id: string): string {
  return id.slice(0, id.lastIndexOf(':'))
}

// Open items grouped by the reply they came from, in order.
export function byReply<T extends { id: string }>(open: T[]): T[][] {
  const groups = new Map<string, T[]>()
  for (const one of open) {
    const row = rowOf(one.id)
    groups.set(row, [...(groups.get(row) ?? []), one])
  }
  return [...groups.values()]
}

// The band's count: "Open DECIDE: 3", "Open DECIDE: 3 · NEEDED: 1", "Open NEEDED: 1".
export function openLine(decides: number, needed: number): string {
  const parts = [decides > 0 ? `DECIDE: ${decides}` : '', needed > 0 ? `NEEDED: ${needed}` : ''].filter(Boolean)
  return `Open ${parts.join(' · ')}`
}

// An item's tag color: the DECIDE label's, or the NEEDED label's.
function tagColorOf(text: string): string | undefined {
  return isNeeded(text) ? LABEL_COLORS.NEEDED : LABEL_COLORS.DECIDE
}

// Records closed items in the history, with the reply each closed with.
async function recordDecisions(
  $: EngineInterface,
  closed: Array<{ item: Decide; reply: string }>,
  isSent: boolean,
): Promise<void> {
  if (closed.length === 0) {
    return
  }
  let at = 0
  try {
    at = await $.clock.now()
  } catch {
    // No clock: the history goes without times.
  }
  const added = closed.map(({ item, reply }) => ({
    id: item.id,
    tag: tagOf(item),
    title: titleOf(item.text).slice(0, 200),
    reply: reply.slice(0, 500),
    at,
    isSent,
  }))
  await update($, decisions, list => [...list.filter(one => !added.some(a => a.id === one.id)), ...added].slice(-KEEP_DECISIONS))
}

function firstLine(text: string): string {
  return text.split('\n')[0] ?? ''
}

// What a restart keeps of the items, kept small: their texts come back from
// the transcript, so only each one's number and whether it is done are saved,
// with the choices, answers and folds as they stand.
export type DecidesSnapshot = {
  // An open item keeps its text too, so it outlives its row leaving the
  // transcript (compaction, the 2000-message read); a done one does not.
  items: Array<{ id: string; n: number; isDone: boolean; text?: string }>
  choices: Array<{ id: string; text: string }>
  answers: Array<{ id: string; text: string }>
  folds: Array<{ id: string; isFolded: boolean }>
  // What was decided; absent in a snapshot from before the history.
  decisions?: Decision[]
}

// How many items are open, for the home pane.
export async function openCount($: EngineInterface): Promise<number> {
  return (await read($, items)).filter(one => !one.isDone).length
}

// Empties the items, choices, answers, folds and history: the session they
// belonged to has ended in this process (a /clear or a resume).
export async function resetDecides($: EngineInterface): Promise<void> {
  await update($, items, () => [])
  await update($, choices, () => [])
  await update($, answers, () => [])
  await update($, folds, () => [])
  await update($, decisions, () => [])
}

export async function snapshotDecides($: EngineInterface): Promise<DecidesSnapshot> {
  return {
    items: (await read($, items)).map(({ id, n, isDone, text }) => (isDone ? { id, n, isDone } : { id, n, isDone, text })),
    choices: [...(await read($, choices))],
    answers: [...(await read($, answers))],
    folds: [...(await read($, folds))],
    decisions: [...(await read($, decisions))],
  }
}

// After a restart, when the session holds no items yet: the items again from
// the model's replies in the transcript (`replies`, each with its row id),
// with the saved numbers and done marks. With nothing saved, the newest reply
// that has DECIDEs comes back open and the older ones done.
export async function restoreDecides(
  $: EngineInterface,
  replies: ReadonlyArray<{ uuid: string; text: string }>,
  saved: DecidesSnapshot | undefined,
): Promise<number> {
  if ((await read($, items)).length > 0) {
    return 0
  }
  const found = replies.flatMap(({ uuid, text }) =>
    itemsOf(text).map(({ key, body }) => ({ id: `${uuid}:${key}`, row: uuid, body })),
  )
  const newestRow = found.at(-1)?.row
  let number = saved?.items.reduce((top, one) => Math.max(top, one.n), 0) ?? 0
  const back = found
    .map(({ id, row, body }): Decide => {
      const was = saved?.items.find(one => one.id === id)
      return was
        ? { id, n: was.n, text: body, isDone: was.isDone }
        : { id, n: ++number, text: body, isDone: saved ? false : row !== newestRow }
    })
    .slice(-KEEP)
  // Saved open items whose rows the transcript no longer holds come back
  // from their saved text, in number order with the rest.
  const missing = (saved?.items ?? [])
    .filter(one => !one.isDone && typeof one.text === 'string' && !back.some(b => b.id === one.id))
    .map((one): Decide => ({ id: one.id, n: one.n, text: one.text ?? '', isDone: false }))
  const all = [...back, ...missing].sort((a, b) => a.n - b.n).slice(-KEEP)
  const ids = new Set(all.map(one => one.id))
  await update($, items, now => (now.length > 0 ? now : all))
  if (saved) {
    await update($, choices, () => saved.choices.filter(one => ids.has(one.id)))
    await update($, answers, () => saved.answers.filter(one => ids.has(one.id)))
    await update($, folds, () => saved.folds.filter(one => ids.has(one.id)))
    // The history stands apart from the transcript: kept whole.
    if (Array.isArray(saved.decisions) && (await read($, decisions)).length === 0) {
      const back = saved.decisions.filter(one => typeof one?.id === 'string' && typeof one.tag === 'string')
      await update($, decisions, () => back.slice(-KEEP_DECISIONS))
    }
  }
  return all.length
}

// Open DECIDE: items: kept from the model's replies, shown in the band above
// the prompt and in their pane, cleared by hand.
export function registerDecides(on: On): void {
  // Each reply block of the model's, once, as the session keeps it: its
  // DECIDE: paragraphs become items, keyed by the row and their place in it.
  on('session.append', async ($, e, next) => {
    const kept = await next(e)
    // After a /clear or a resume the state may be another session's.
    await ensureSession($)
    await recordTimes($, e)
    await recordInbox($, e)
    if (e.message.type !== 'assistant' || e.origin.kind !== 'model' || e.agentId) {
      return kept
    }
    const blocks = Array.isArray(e.message.content) ? e.message.content : []
    const text = blocks
      .map(block => (block.type === 'text' && typeof block.text === 'string' ? block.text : ''))
      .join('\n')
    const found = itemsOf(text)
    if (found.length > 0) {
      let added: Decide[] = []
      await update($, items, list => {
        const known = new Set(list.map(one => one.id))
        let number = list.reduce((top, one) => Math.max(top, one.n), 0)
        added = found
          .map(({ key, body }) => ({ id: `${e.uuid}:${key}`, body }))
          .filter(one => !known.has(one.id))
          .map(({ id, body }): Decide => ({ id, n: ++number, text: body, isDone: false }))
        return [...list, ...added].slice(-KEEP)
      })
      // A reply that leaves the person something to decide or answer raises
      // one notification through their own channel, so a wait is seen from
      // elsewhere. A failed or refused one changes nothing.
      const first = added[0]
      if (first !== undefined) {
        const tags = added.map(one => tagOf(one)).join(', ')
        // Not awaited: the person's Notification hooks run first, and a slow
        // one must not hold this row's append and those queued behind it.
        void $.ui
          .notify(`${tags}: ${titleOf(first.text)}`, { title: 'Waiting for you' })
          .catch(() => undefined)
      }
    }

    return kept
  })

  // A reply the person sends (typed in the terminal or on the phone) that
  // answers items by their numbers, a line "Dn: ..." each, marks those items
  // done and drops their choices and answers. The text goes on as typed.
  on('prompt.submit', async ($, e, next) => {
    const entered = await next(e)
    const isPersons = e.origin.kind === 'composer' || e.origin.kind === 'bridge'
    if (('drop' in entered && entered.drop) || !isPersons || e.command || e.isMeta) {
      return entered
    }
    const sent = answeredItems(e.text)
    if (sent.length === 0) {
      return entered
    }
    const list = await read($, items)
    const closing = list.filter(one => !one.isDone && sent.some(s => s.n === one.n))
    const ids = closing.map(one => one.id)
    if (ids.length > 0) {
      await recordDecisions(
        $,
        closing.map(item => ({ item, reply: sent.find(s => s.n === item.n)?.answer ?? '' })),
        true,
      )
      await update($, items, now => now.map(one => (ids.includes(one.id) ? { ...one, isDone: true } : one)))
      await update($, choices, now => now.filter(one => !ids.includes(one.id)))
      await update($, answers, now => now.filter(one => !ids.includes(one.id)))
    }
    return entered
  })

  // A reply block in the transcript: each DECIDE in it is folded to one line,
  // its number and first line, with an Unfold button. The prose around it draws as the
  // engine draws it. The stored message is left alone (ctrl+o shows it).
  // On the terminal each block is framed, Claude's frame color, so a reply
  // stands apart from the person's rows and the engine's lines.
  on('ui.render', { component: 'AssistantMessage' }, async ($, e, next) => {
    // Other surfaces (the phone, the desktop app) have no pane to hold the
    // items: their rows are the engine's.
    if (e.surface !== 'terminal') {
      return next(e)
    }
    const { Box, Button, Markdown, Text } = $.ui.resolve(e)
    // A reply's first block says who and when: Claude and the time it was
    // stored, when the mod saw it.
    const at = e.props.isFirstOfReply ? await timeOf($, e.props.text) : undefined
    // The reply that ended its turn carries the turn's length and end, in
    // place of the engine's line for it.
    const ended = e.props.isFirstOfReply ? await turnEndOf($, e.props.text) : undefined
    const endText = ended === undefined ? '' : ` ── ${shortDuration(ended.durationMs)} · done ${clockTime(ended.at).slice(11)}`
    // Between rules, no side lines, so a copied reply carries no border; the
    // first block's rule says who and when.
    const head = e.props.isFirstOfReply ? `Claude${at === undefined ? '' : ` ${at}`}${endText}` : undefined
    const frame = (inner: RenderElement): RenderElement =>
      ruled(
        { Box, Text },
        { color: CLAUDE_FRAME, columns: e.viewport?.columns, background: CLAUDE_BACKGROUND, ...(head ? { head } : {}) },
        inner,
      )
    // The frame and its Claude header open a reply, so the engine's bullet
    // goes: it marked only replies whose first paragraph the engine drew, not
    // one opening with a label or a DECIDE the mod drew.
    const bullet = false
    const parts = segmentsOf(e.props.text)
    if (!parts.some(part => part.kind === 'decide') && !labelParts(e.props.text).some(part => part.label)) {
      return frame(await next({ ...e, props: { ...e.props, isFirstOfReply: bullet } }))
    }
    const list = await read($, items)
    const folded = await read($, folds)
    const drawn = []
    let isFirst = bullet
    for (const [i, part] of parts.entries()) {
      // A DECIDE is matched by its text: rows carry no id. When several kept
      // items share the text (a DECIDE repeated in a later reply), the row
      // cannot tell which it is, so it takes no number rather than a wrong one.
      const matches = part.kind === 'decide' ? list.filter(one => one.text === part.item) : []
      const item = matches.length === 1 ? matches[0] : undefined
      if (part.kind === 'prose' || item === undefined) {
        // Prose goes to the engine as it is drawn there; its labeled
        // paragraphs the mod draws, the label colored, indented as the
        // engine indents a reply.
        for (const [j, sub] of labelParts(part.text).entries()) {
          if (sub.label !== undefined) {
            drawn.push(
              <Box key={`part-${i}-${j}`} paddingLeft={2}>
                {drawLabel({ Box, Markdown, Text }, sub.label, sub.first, sub.rest, `label-${i}-${j}`)}
              </Box>,
            )
            isFirst = false
          } else if (sub.rest.trim() !== '') {
            drawn.push(
              <Box key={`part-${i}-${j}`}>
                {await next({ ...e, props: { ...e.props, text: sub.rest, isFirstOfReply: isFirst } })}
              </Box>,
            )
            isFirst = false
          }
        }
        continue
      }
      // Folded from the start, open or done: the pane holds the items.
      const isFolded = folded.find(one => one.id === item.id)?.isFolded ?? true
      // Indented as the engine indents a reply, as the labeled paragraphs are.
      drawn.push(
        <Box key={`part-${i}`} flexDirection="column" paddingLeft={2}>
          <Box flexDirection="row">
            <Box flexGrow={1} flexShrink={1}>
              <Text wrap="truncate-end">
                <Text color={LABEL_COLORS.DECIDE} bold>
                  D{item.n}
                </Text>
                {item.isDone ? ' (done)' : ''}
                {isFolded && (
                  <Text>
                    {' '}
                    <Text color={LABEL_COLORS.DECIDE} bold>
                      DECIDE:
                    </Text>{' '}
                    {titleOf(item.text)}
                  </Text>
                )}
              </Text>
            </Box>
            <Button
              key={`fold-${item.id}`}
              label={isFolded ? 'Unfold' : 'Fold'}
              onPress={() =>
                update($, folds, now => [
                  ...now.filter(one => one.id !== item.id).slice(-(KEEP - 1)),
                  { id: item.id, isFolded: !isFolded },
                ])
              }
            />
          </Box>
          {!isFolded && <Box flexDirection="column">{drawLabeled({ Box, Markdown, Text }, part.text, `decide-${i}`)}</Box>}
        </Box>,
      )
    }
    return frame(<Box flexDirection="column">{drawn}</Box>)
  })

  // The band above the prompt: how many are open, and the newest one's first
  // line; nothing while none is open.
  // The band above the prompt. On the terminal it is always there: the
  // model, effort and context fill, the open items and the messages not yet
  // seen on the left; on the right a Home button (every pane and the focus
  // switch) and the List and Messages buttons when they have something.
  // Elsewhere it shows only when there are items or messages.
  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const open = (await read($, items)).filter(one => !one.isDone)
    const unseen = await inboxUnseen($)
    const status = e.surface === 'terminal' ? await statusText($) : undefined
    const isTerminal = e.surface === 'terminal'
    // A survey asked above the prompt keeps the row to itself.
    if ((!isTerminal && open.length === 0 && unseen === 0) || e.props.hasSurvey) {
      return next(e)
    }
    const { Box, Button, Text } = $.ui.resolve(e)
    const newest = open[open.length - 1]
    const title = newest ? titleOf(newest.text) : ''
    const needed = open.filter(one => isNeeded(one.text)).length
    const buttons = [
      ...(unseen > 0
        ? [
            <Button
              key="messages"
              label="Messages"
              onPress={async () => {
                await markInboxSeen($)
                await $.ui.open({ id: MESSAGES_PANE, title: MESSAGES_TITLE })
              }}
            />,
          ]
        : []),
      ...(open.length > 0
        ? [<Button key="open" label="List" onPress={() => $.ui.open({ id: DECIDES_PANE, title: DECIDES_TITLE })} />]
        : []),
      ...(isTerminal
        ? [<Button key="home" label="Home" onPress={() => $.ui.open({ id: HOME_PANE, title: HOME_TITLE })} />]
        : []),
    ]

    // Two lines, each cut with an ellipsis by the surface (which counts wide
    // characters as two cells): the status and the buttons, then the open
    // items and the messages, when there are any.
    const hasNews = unseen > 0 || open.length > 0
    return (
      <Box flexDirection="column">
        <Box flexDirection="row">
          <Box flexGrow={1} flexShrink={1}>
            <Text dimColor wrap="truncate-end">
              {status ?? ''}
            </Text>
          </Box>
          {buttons.flatMap((button, i) => (i === 0 ? [button] : [<Text key={`gap-${i}`}> </Text>, button]))}
        </Box>
        {hasNews && (
          <Text wrap="truncate-end">
            {unseen > 0 && <Text color="magenta">Messages: {unseen} </Text>}
            {open.length > 0 && <Text color="yellow">{openLine(open.length - needed, needed)}</Text>}
            {newest && (
              <Text>
                {' '}
                <Text color={tagColorOf(newest.text)} bold>
                  {tagOf(newest)}
                </Text>{' '}
                {title}
              </Text>
            )}
          </Text>
        )}
      </Box>
    )
  })

  // The pane: the open items grouped by the reply they came from, each on one
  // line (its number, its choice, its first line) with More, which shows its
  // full text with each option (- A:, - B:, ...) framed behind its button, and a
  // field for a written answer, and Done; a group of several gets Done all. Then the
  // reply draft: the items with a choice or an answer, to copy or to put in
  // the prompt box. The mod never sends it: the person does, with Enter.
  on('ui.render', { component: 'Pane', requestId: DECIDES_PANE }, async ($, e) => {
    const { Box, Button, Input, Markdown, Text } = $.ui.resolve(e)
    const open = (await read($, items)).filter(one => !one.isDone)
    const shown = await read($, shownDecide)
    const isOpen = (id: string) => open.some(one => one.id === id)
    const chosen = (await read($, choices)).filter(one => isOpen(one.id))
    const written = (await read($, answers)).filter(one => isOpen(one.id))
    const history = await read($, decisions)
    const isHistoryShown = await read($, showHistory)
    const replies = open
      .map(one => ({
        id: one.id,
        text: replyOf(
          chosen.find(c => c.id === one.id)?.text,
          written.find(a => a.id === one.id)?.text,
        ),
      }))
      .filter(one => one.text !== '')
    const toAnswer = open.filter(one => replies.some(r => r.id === one.id))
    const toRecommend = open.filter(
      one => recommendedOf(one.text) !== undefined && !chosen.some(c => c.id === one.id),
    )
    const draft = replyDraft(toAnswer, replies)
    // A value kept by its item (an empty one dropped), with those of items no
    // longer open dropped too. One function per value: the engine reads which
    // state each write names.
    const kept = (list: ReadonlyArray<{ id: string; text: string }>, id: string, value: string) => [
      ...list.filter(one => one.id !== id && isOpen(one.id)),
      ...(value === '' ? [] : [{ id, text: value }]),
    ]
    const keepChoice = (id: string, value: string) =>
      update($, choices, list => kept(list, id, value))
    const keepAnswer = (id: string, value: string) =>
      update($, answers, list => kept(list, id, value))
    const markDone = async (ids: string[]) => {
      await recordDecisions(
        $,
        open.filter(one => ids.includes(one.id)).map(item => ({ item, reply: replies.find(r => r.id === item.id)?.text ?? '' })),
        false,
      )
      await markItemsDone(ids)
    }
    const markItemsDone = (ids: string[]) =>
      update($, items, list =>
        list.map(item => (ids.includes(item.id) ? { ...item, isDone: true } : item)),
      )

    return (
      <Box flexDirection="column">
        {open.length === 0 && <Text dimColor>No open DECIDE.</Text>}
        {byReply(open).map(group => (
          <Box key={`group-${group[0]?.id ?? ''}`} flexDirection="column" marginBottom={1}>
            {group.length > 1 && (
              <Box flexDirection="row">
                <Box flexGrow={1} flexShrink={1}>
                  <Text dimColor wrap="truncate-end">
                    From one reply: D{group[0]?.n}-D{group[group.length - 1]?.n}
                  </Text>
                </Box>
                <Button
                  key={`doneall-${rowOf(group[0]?.id ?? '')}`}
                  label="Done all"
                  onPress={() => markDone(group.map(one => one.id))}
                />
              </Box>
            )}
            {group.map(one => {
              const choice = chosen.find(c => c.id === one.id)?.text
              return (
                <Box key={`item-${one.id}`} flexDirection="column">
                  <Box flexDirection="row">
                    <Box flexGrow={1} flexShrink={1}>
                      <Text wrap="truncate-end">
                        <Text color={tagColorOf(one.text)} bold>
                          {tagOf(one)}.
                        </Text>
                        {choice && <Text color="yellow" bold>{` [${choice}]`}</Text>} {titleOf(one.text)}
                      </Text>
                    </Box>
                    <Button
                      key={`more-${one.id}`}
                      label={shown === one.id ? 'Less' : 'More'}
                      onPress={() =>
                        update($, shownDecide, now => (now === one.id ? null : one.id))
                      }
                    />
                    <Text> </Text>
                    <Button
                      key={`done-${one.id}`}
                      label="Done"
                      onPress={() => markDone([one.id])}
                    />
                  </Box>
                  {/* The opened item sits in a dim frame, set apart from the rows
                      below it. */}
                  {shown === one.id && (
                    <Box
                      flexDirection="column"
                      borderStyle="round"
                      borderDimColor
                      paddingX={1}
                      marginLeft={2}
                    >
                      {/* Drawn as markdown, as the reply drew it (tables, code).
                          The question, then each option in its own frame with
                          its button in front (the chosen one framed in the theme's
                          warning color, the recommended one in success),
                          then the ending. A letter listed twice gets one button. */}
                      <Box flexDirection="column">{drawLabeled({ Box, Markdown, Text }, splitDecide(one.text).head, `head-${one.id}`)}</Box>
                      {splitDecide(one.text).options.map((option, i, all) => {
                        const isFirst = all.findIndex(o => o.letter === option.letter) === i
                        const isChosen = isFirst && choice === option.letter
                        const isRecommended = isFirst && recommendedOf(one.text) === option.letter
                        // Theme colors: the chosen frame in warning, the
                        // recommended one in success; the choice wins.
                        const frame = isChosen ? 'warning' : isRecommended ? 'success' : undefined
                        return (
                          <Box
                            key={`option-${one.id}-${i}`}
                            flexDirection="row"
                            borderStyle="round"
                            borderDimColor={frame === undefined}
                            {...(frame ? { borderColor: frame } : {})}
                            paddingX={1}
                          >
                            {isFirst ? (
                              <Button
                                key={`choose-${one.id}-${option.letter}`}
                                label={isChosen ? `${option.letter}*` : option.letter}
                                onPress={() => keepChoice(one.id, isChosen ? '' : option.letter)}
                              />
                            ) : (
                              <Text>{option.letter}</Text>
                            )}
                            <Text> </Text>
                            <Box flexDirection="column" flexGrow={1} flexShrink={1}>
                              {isRecommended && <Text color="success">(recommended)</Text>}
                              <Markdown text={option.text} />
                            </Box>
                          </Box>
                        )
                      })}
                      {splitDecide(one.text).tail !== '' && <Box flexDirection="column">{drawLabeled({ Box, Markdown, Text }, splitDecide(one.text).tail, `tail-${one.id}`)}</Box>}
                      <Input
                        key={`answer-${one.id}`}
                        label="Answer"
                        placeholder={isNeeded(one.text) ? 'what the item needs from you' : 'a written answer, with or without a choice'}
                        value={written.find(a => a.id === one.id)?.text ?? ''}
                        submitLabel="keep"
                        onInput={value => keepAnswer(one.id, value)}
                        onSubmit={value => keepAnswer(one.id, value)}
                      />
                    </Box>
                  )}
                </Box>
              )
            })}
          </Box>
        ))}
        {open.length > 0 && (
          <Box key="reply" flexDirection="column">
            {/* Choose each recommended option not chosen yet, at once. */}
            {toRecommend.length > 0 && (
              <Box>
                <Button
                  key="accept-recommended"
                  label={`Accept recommended (${toRecommend.length})`}
                  onPress={() =>
                    // Decided against the list as it stands when the write
                    // lands, so two presses before a redraw add nothing twice.
                    update($, choices, list => [
                      ...list.filter(one => isOpen(one.id)),
                      ...toRecommend
                        .filter(one => !list.some(c => c.id === one.id))
                        .map(one => ({ id: one.id, text: recommendedOf(one.text) ?? '' })),
                    ])
                  }
                />
              </Box>
            )}
            <Text bold>Reply draft</Text>
            {toAnswer.length === 0 && (
              <Text dimColor>Choose an option or write an answer under More to make a reply.</Text>
            )}
            {/* One line per answered item, cut at the edge; Copy and Fill prompt
                hand over the draft whole. */}
            {toAnswer.map(one => (
              <Text key={`draft-${one.id}`} wrap="truncate-end">
                <Text color={tagColorOf(one.text)} bold>
                  {tagOf(one)}:
                </Text>
                <Text dimColor> {titleOf(one.text)} </Text>
                <Text color="yellow" bold>
                  {'-> '}
                  {replies.find(r => r.id === one.id)?.text ?? ''}
                </Text>
              </Text>
            ))}
            {toAnswer.length > 0 && (
              <Box>
                <Button
                  key="copy"
                  label="Copy"
                  onPress={async press => {
                    const copied = await $.ui.copy({ text: draft, surface: press.surface })
                    $.ui.toast(
                      copied.isCopied ? 'Reply draft copied.' : 'Could not copy the reply draft.',
                    )
                  }}
                />
                <Text> </Text>
                <Button
                  key="fill"
                  label="Fill prompt"
                  onPress={async () => {
                    const filled = await $.prompt.fill({ text: draft, mode: 'replace' })
                    if (!filled.isFilled) {
                      $.ui.toast('Could not put the reply draft in the prompt box.')
                    }
                  }}
                />
              </Box>
            )}
          </Box>
        )}
        {/* What was decided: the newest HISTORY_SHOWN closed items with the
            reply each closed with, behind a toggle. */}
        {history.length > 0 && (
          <Box key="history" flexDirection="column" marginTop={1}>
            <Box>
              <Button
                key="history"
                label={isHistoryShown ? 'Hide history' : `History (${history.length})`}
                onPress={() => update($, showHistory, now => !now)}
              />
            </Box>
            {isHistoryShown &&
              [...history]
                .reverse()
                .slice(0, HISTORY_SHOWN)
                .map(one => (
                  <Text key={`done-${one.id}`} wrap="truncate-end">
                    {one.at > 0 && <Text dimColor>{clockTime(one.at).slice(5)} </Text>}
                    <Text color={one.tag.startsWith('N') ? LABEL_COLORS.NEEDED : LABEL_COLORS.DECIDE} bold>
                      {one.tag}
                    </Text>
                    <Text dimColor> {one.title} </Text>
                    <Text color="yellow" bold>
                      {one.reply === '' ? '(closed)' : `-> ${one.reply}`}
                    </Text>
                    <Text dimColor>
                      {one.reply !== '' && one.isSent === false ? ' (not sent)' : ''}
                    </Text>
                  </Text>
                ))}
          </Box>
        )}
      </Box>
    )
  })
}
