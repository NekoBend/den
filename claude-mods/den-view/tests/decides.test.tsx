import { expect, test } from 'claude-code/testing'
import type { Engine } from 'claude-code/testing'

import { LABEL_COLORS, answeredNumbers, extractNeeded, itemsOf, labelParts, spacedLabels, recommendedOf, splitDecide, extractDecides, replyDraft } from '../hooks/extract'
import { openLine } from '../hooks/decides'

test('a DECIDE runs through its ending, or to the next label', async () => {
  const reply = [
    'Some prose.',
    'DECIDE: how long to keep logs.',
    '- A: 7 days.',
    '- B: 30 days.',
    'Recommend: A, cheaper.',
    '',
    'More prose.',
    'DECIDE: which name.',
    'Ask: which do you prefer?',
    'OBSERVED: something else.',
  ].join('\n')
  expect(extractDecides(reply)).toEqual([
    'DECIDE: how long to keep logs.\n- A: 7 days.\n- B: 30 days.\nRecommend: A, cheaper.',
    'DECIDE: which name.\nAsk: which do you prefer?',
  ])
})

test('blank lines, a table or a code block before the ending stay in the DECIDE', async () => {
  const reply = [
    'DECIDE: which plan.',
    '',
    '| plan | cost |',
    '|---|---|',
    '| A | low |',
    '',
    '```python',
    'def f():',
    '',
    '    return 1',
    '```',
    '- A: cheap.',
    '- B: fast.',
    'Ask: how often',
    'does it run?',
    '',
    'Prose after it.',
  ].join('\n')
  expect(extractDecides(reply)).toEqual([
    'DECIDE: which plan.\n\n| plan | cost |\n|---|---|\n| A | low |\n\n```python\ndef f():\n\n    return 1\n```\n- A: cheap.\n- B: fast.\nAsk: how often\ndoes it run?',
  ])
})

test('a DECIDE with no ending stops at its first blank line', async () => {
  const reply = 'DECIDE: no ending\n- A: a\n\nProse after it.\n```\ncode\n```'
  expect(extractDecides(reply)).toEqual(['DECIDE: no ending\n- A: a'])
})

test('a DECIDE inside a code block or mid-line is not one', async () => {
  expect(extractDecides('```\nDECIDE: in code\n```\nsee DECIDE: here')).toEqual([])
})

const BAND = {
  plugin: 'den-view',
  component: 'AbovePrompt',
  props: {
    hasSurvey: false,
    isCollapsed: false,
    isWorking: false,
    maxRows: 3,
    bodyColumns: 80,
    scroll: { offset: 0, bodyRows: 3 },
    view: {},
  },
} as const
const PANE = {
  plugin: 'den-view',
  component: 'Pane',
  requestId: 'den-view-decides',
  props: {
    title: 'DECIDE',
    isFocused: false,
    bodyColumns: 60,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 20 },
    view: {},
  },
} as const

test('a reply with a DECIDE shows in the band and the pane, and Done clears it', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  await $.session.append({
    message: {
      type: 'assistant',
      role: 'assistant',
      content: [{ type: 'text', text: 'DECIDE: merge now?\n- A: yes\n- B: no\nRecommend: A.' }],
    },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'row-1',
  } as never)

  const band = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await band.find({ type: 'Text', text: /Open DECIDE: 1/ })).toBeDefined()
  expect(await band.find({ type: 'Text', text: /merge now\?/ })).toBeDefined()
  await band.unmount()

  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /^D1\. merge now\?$/ })).toBeDefined()
  await pane.press({ key: 'done-row-1:0' })
  expect(await pane.find({ type: 'Text', text: /No open DECIDE\./ })).toBeDefined()
  await pane.unmount()

  // The band says nothing once none is open: the row goes to what is beneath.
  const after = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await after.find({ type: 'Text', text: /Open DECIDE/ })).toBeUndefined()
  await after.unmount()
})

test('a subagent reply or a user row adds nothing', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'DECIDE: x' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'row-2',
    agentId: 'sub-1',
  } as never)
  await $.session.append({
    message: { type: 'user', role: 'user', content: [{ type: 'text', text: 'DECIDE: y' }] },
    door: 'prompt',
    origin: { kind: 'composer' },
    uuid: 'row-3',
  } as never)
  const band = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await band.find({ type: 'Text', text: /Open DECIDE/ })).toBeUndefined()
  await band.unmount()
})

test('the reply draft numbers each open DECIDE and quotes its first line', async () => {
  expect(
    replyDraft([
      { n: 3, text: 'DECIDE: merge now?\n- A: yes' },
      { n: 5, text: 'DECIDE: which name' },
    ]),
  ).toBe('D3: merge now?\n-> \nD5: which name\n-> ')
})

test('Copy and Fill prompt hand over the draft and never send it', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  const copied: string[] = []
  const filled: string[] = []
  const sent: string[] = []
  on('ui.copy', (_, e) => {
    copied.push(e.text)
    return { value: { isCopied: true } }
  })
  on('prompt.fill', (_, e) => {
    filled.push(e.text)
    return { isFilled: true, text: e.text, cursor: e.text.length }
  })
  on('prompt.submit', (_, e, next) => {
    sent.push(e.text)
    return next(e)
  })
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'DECIDE: merge now?\n- A: yes' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'row-9',
  } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  // Nothing chosen or written: no draft to hand over yet.
  expect(await pane.find({ type: 'Text', text: /Choose an option or write an answer/ })).toBeDefined()
  expect(await pane.find({ key: 'copy' })).toBeUndefined()
  await pane.press({ key: 'more-row-9:0' })
  await pane.press({ key: 'choose-row-9:0-A' })
  expect(await pane.find({ type: 'Text', text: /^D1: merge now\? -> A$/ })).toBeDefined()
  await pane.press({ key: 'copy' })
  await pane.press({ key: 'fill' })
  await pane.unmount()
  expect(copied).toEqual(['D1: merge now?\n-> A'])
  expect(filled).toEqual(['D1: merge now?\n-> A'])
  expect(sent).toEqual([])
})


test('each DECIDE gets the next number, kept after Done, never reused', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  const reply = (uuid: string, text: string) =>
    $.session.append({
      message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text }] },
      door: 'model',
      origin: { kind: 'model', model: 'claude' },
      uuid,
    } as never)
  await reply('r1', 'DECIDE: one\n\nDECIDE: two')
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await pane.press({ key: 'done-r1:1' })
  await pane.unmount()
  await reply('r2', 'DECIDE: three')
  // The same row again (a reload re-reading it) adds nothing.
  await reply('r2', 'DECIDE: three')
  const after = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await after.find({ type: 'Text', text: /^D1\. one$/ })).toBeDefined()
  expect(await after.find({ type: 'Text', text: /two/ })).toBeUndefined()
  expect(await after.find({ type: 'Text', text: /^D3\. three$/ })).toBeDefined()
  expect(await after.find({ type: 'Text', text: /D4/ })).toBeUndefined()
  await after.unmount()
  const band = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await band.find({ type: 'Text', text: /Open DECIDE: 2.*D3 three/ })).toBeDefined()
  await band.unmount()
})

test('each item is one line until More; a reply of several gets Done all', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  await $.session.append({
    message: {
      type: 'assistant',
      role: 'assistant',
      content: [{ type: 'text', text: 'DECIDE: first\n- A: a1\n\nDECIDE: second\n- A: a2' }],
    },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'rg',
  } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /^D1\. first$/ })).toBeDefined()
  expect(await pane.find({ type: 'Markdown', text: /^a1$/ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /From one reply: D1-D2/ })).toBeDefined()

  // More shows the full text of that item alone, each option framed without its marker; Less, or More on another, folds it.
  await pane.press({ key: 'more-rg:0' })
  expect(await pane.find({ type: 'Markdown', text: /^a1$/ })).toBeDefined()
  await pane.press({ key: 'more-rg:1' })
  expect(await pane.find({ type: 'Markdown', text: /^a1$/ })).toBeUndefined()
  expect(await pane.find({ type: 'Markdown', text: /^a2$/ })).toBeDefined()
  await pane.press({ key: 'more-rg:1' })
  expect(await pane.find({ type: 'Markdown', text: /^a2$/ })).toBeUndefined()

  // Done all marks the whole reply's items done.
  await pane.press({ key: 'doneall-rg' })
  expect(await pane.find({ type: 'Text', text: /No open DECIDE\./ })).toBeDefined()
  await pane.unmount()
})

test('the option buttons come from the DECIDE; choosing again clears the choice', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  const copied: string[] = []
  on('ui.copy', (_, e) => {
    copied.push(e.text)
    return { value: { isCopied: true } }
  })
  await $.session.append({
    message: {
      type: 'assistant',
      role: 'assistant',
      content: [{ type: 'text', text: 'DECIDE: one\n- A: a\n- B: b\n\nDECIDE: two\n- A. x\n- B) y\n- C: z\n\nDECIDE: three, no options' }],
    },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'rc',
  } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  // The options show under More alone, for the item it opened.
  expect(await pane.find({ key: 'choose-rc:0-B' })).toBeUndefined()
  await pane.press({ key: 'more-rc:0' })
  expect(await pane.find({ key: 'choose-rc:0-B' })).toBeDefined()
  expect(await pane.find({ key: 'choose-rc:0-C' })).toBeUndefined()
  await pane.press({ key: 'more-rc:2' })
  expect(await pane.find({ key: 'choose-rc:2-A' })).toBeUndefined()
  await pane.press({ key: 'more-rc:1' })
  expect(await pane.find({ key: 'choose-rc:1-C' })).toBeDefined()
  await pane.press({ key: 'choose-rc:1-C' })
  expect((await pane.find({ key: 'choose-rc:1-C' }))?.props.label).toBe('C*')
  // The row says the choice while the item is folded too.
  await pane.press({ key: 'more-rc:1' })
  expect(await pane.find({ type: 'Text', text: /^D2\. \[C\] two$/ })).toBeDefined()
  await pane.press({ key: 'more-rc:1' })
  await pane.press({ key: 'copy' })
  // Choosing B moves the choice; choosing B again clears it.
  await pane.press({ key: 'choose-rc:1-B' })
  await pane.press({ key: 'copy' })
  await pane.press({ key: 'choose-rc:1-B' })
  expect(await pane.find({ key: 'copy' })).toBeUndefined()
  await pane.unmount()
  expect(copied).toEqual(['D2: two\n-> C', 'D2: two\n-> B'])
})

test('a written answer under More joins the choice in the draft', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  const copied: string[] = []
  on('ui.copy', (_, e) => {
    copied.push(e.text)
    return { value: { isCopied: true } }
  })
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'DECIDE: one\n- A: a\n\nDECIDE: two\n- A: x\n- B: y' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'ra',
  } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  // No field until More opens the item.
  expect(await pane.find({ key: 'answer-ra:1' })).toBeUndefined()
  await pane.press({ key: 'more-ra:1' })
  await pane.input({ key: 'answer-ra:1', text: 'but later' })
  await pane.press({ key: 'copy' })
  await pane.press({ key: 'choose-ra:1-B' })
  await pane.press({ key: 'copy' })
  await pane.unmount()
  expect(copied).toEqual(['D2: two\n-> but later', 'D2: two\n-> B / but later'])
})

test('a DECIDE splits into its question, its options and its ending', () => {
  expect(splitDecide('DECIDE: keep logs?\n- A: 7 days.\n  cheap\n- B) 30 days.\nRecommend: B, because.')).toEqual({
    head: 'DECIDE: keep logs?',
    options: [
      { letter: 'A', text: '7 days.\ncheap' },
      { letter: 'B', text: '30 days.' },
    ],
    tail: 'Recommend: B, because.',
  })
  expect(splitDecide('DECIDE: plain')).toEqual({ head: 'DECIDE: plain', options: [], tail: '' })
})

test('the recommended option is the letter its Recommend: line opens with', () => {
  const options = '- A: one\n- B: two\n'
  expect(recommendedOf(`DECIDE: q\n${options}Recommend: B, because.`)).toBe('B')
  expect(recommendedOf(`DECIDE: q\n${options}Recommend: A。理由。`)).toBe('A')
  expect(recommendedOf(`DECIDE: q\n${options}Recommend: option B since`)).toBe('B')
  // A word, a letter not listed, or no Recommend: line names none.
  expect(recommendedOf(`DECIDE: q\n${options}Recommend: Always A`)).toBeUndefined()
  expect(recommendedOf(`DECIDE: q\n${options}Recommend: C`)).toBeUndefined()
  expect(recommendedOf(`DECIDE: q\n${options}No recommendation: taste.`)).toBeUndefined()
})

test('the recommended option says so in its frame', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text: 'DECIDE: q\n- A: one\n- B: two\nRecommend: B, because.' }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid: 'rr',
  } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await pane.press({ key: 'more-rr:0' })
  // One (recommended) mark, in the frame of B.
  expect(await pane.find({ key: 'option-rr:0-1', text: /\(recommended\)/ })).toBeDefined()
  expect(await pane.find({ key: 'option-rr:0-0', text: /\(recommended\)/ })).toBeUndefined()
  // The option's text is markdown.
  expect(await pane.find({ type: 'Markdown', text: /^two$/ })).toBeDefined()
  await pane.unmount()
})

const REPLY = 'Intro.\n\nDECIDE: one\n- A: a\nRecommend: A.\n\nMiddle.\n\nDECIDE: two\n- A: x\n- B: y\nAsk: which?\n\nOutro.'

async function appendReply($: Engine, uuid: string, text: string) {
  await $.session.append({
    message: { type: 'assistant', role: 'assistant', content: [{ type: 'text', text }] },
    door: 'model',
    origin: { kind: 'model', model: 'claude' },
    uuid,
  } as never)
}

test('a sent reply with Dn: lines marks those items done; another sender does not', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('prompt.submit', (_, e) => ({ text: e.text }))
  await appendReply($, 'rs', REPLY)
  await $.prompt.submit({ text: 'D2: two\n-> B', origin: { kind: 'peer' }, wait: false } as never)
  await $.prompt.submit({ text: 'D1: one\n-> A', origin: { kind: 'composer' }, wait: false } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /^D1\./ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /^D2\./ })).toBeDefined()
  await pane.unmount()
})

test('Accept recommended chooses each recommended option not chosen yet', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  const copied: string[] = []
  on('ui.copy', (_, e) => {
    copied.push(e.text)
    return { value: { isCopied: true } }
  })
  await appendReply($, 'ra', REPLY)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await pane.find({ key: 'accept-recommended' }))?.props.label).toBe('Accept recommended (1)')
  await pane.press({ key: 'accept-recommended' })
  expect(await pane.find({ key: 'accept-recommended' })).toBeUndefined()
  await pane.press({ key: 'copy' })
  await pane.unmount()
  expect(copied).toEqual(['D1: one\n-> A'])
})

test('in the transcript each DECIDE is folded to its number and first line; the prose goes to the engine', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  const seen: Array<{ text: string; isFirst: boolean }> = []
  on('ui.render', { component: 'AssistantMessage' }, (_, e, next) => {
    seen.push({ text: e.props.text, isFirst: e.props.isFirstOfReply })
    return next(e)
  })
  await appendReply($, 'rt', REPLY)
  const row = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'AssistantMessage',
    props: { text: REPLY, isFirstOfReply: true },
  })
  // On the terminal no part opens with the engine's bullet: the frame does.
  expect(seen).toEqual([
    { text: 'Intro.\n', isFirst: false },
    { text: '\nMiddle.\n', isFirst: false },
    { text: '\nOutro.', isFirst: false },
  ])
  // Folded from the start, open or not.
  expect(await row.find({ type: 'Text', text: /^D2 DECIDE: two$/ })).toBeDefined()
  // The folded line's DECIDE: is colored as the label is everywhere.
  expect(await row.find({ type: 'Text', text: /^DECIDE:$/ })).toMatchObject({ props: { color: LABEL_COLORS.DECIDE, bold: true } })
  expect(await row.find({ type: 'Markdown', text: /^two\n- A: x/ })).toBeUndefined()
  await row.press({ key: 'fold-rt:1' })
  expect(await row.find({ type: 'Markdown', text: /^two\n- A: x/ })).toBeDefined()
  expect((await row.find({ key: 'fold-rt:1' }))?.props.label).toBe('Fold')
  await row.press({ key: 'fold-rt:1' })
  expect(await row.find({ type: 'Markdown', text: /^two\n- A: x/ })).toBeUndefined()
  await row.unmount()
})

test('a done DECIDE says so in its folded line', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  await appendReply($, 'rd', REPLY)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await pane.press({ key: 'done-rd:0' })
  await pane.unmount()
  const row = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'AssistantMessage',
    props: { text: REPLY, isFirstOfReply: true },
  })
  expect(await row.find({ type: 'Text', text: /^D1 \(done\) DECIDE: one$/ })).toBeDefined()
  await row.unmount()
})

test('a reply block with no label is passed on whole; one never kept is drawn with its label colored', async ($, on) => {
  const seen: string[] = []
  on('ui.render', { component: 'AssistantMessage' }, (_, e, next) => {
    seen.push(e.props.text)
    return next(e)
  })
  for (const text of ['Just prose.', 'DECIDE: not kept\nAsk: ?']) {
    const row = await $.ui.mount({
      plugin: 'den-view',
      surface: 'terminal',
      component: 'AssistantMessage',
      props: { text, isFirstOfReply: true },
    })
    await row.unmount()
  }
  // A DECIDE never kept is not the mod's item: no number, no fold; its label
  // is colored as any label is, the rest drawn as markdown.
  expect(seen).toEqual(['Just prose.'])
})

test("a sent reply's Dn: numbers, each once, only with an answer and outside code or quotes", () => {
  expect(answeredNumbers('D3: x\n-> A\n  D12: y\n\n  -> later\nnot D4: here\nD3: again\n-> B')).toEqual([3, 12])
  // Review A-mods-den-view-2: an example or a number with no answer closes nothing.
  expect(answeredNumbers('Please explain this example:\n```\nD3: choose A\n-> A\n```')).toEqual([])
  expect(answeredNumbers('> D3: quoted\n> -> A\n    D4: code\n    -> B\nD5: none\n-> ')).toEqual([])
})

test('review A-mods-den-view-3, 6, 7: code examples are never options, endings or items; NEEDED keeps its spacing', () => {
  expect(recommendedOf('DECIDE: q\n- A: a\n- B: b\n```\nRecommend: A\n```\nRecommend: B, because.')).toBe('B')
  expect(splitDecide('DECIDE: q\n```\n- A: in code\n```\n- A: real\nAsk: ?').options).toEqual([{ letter: 'A', text: 'real' }])
  expect(extractDecides('Example:\n\n    DECIDE: sample\n    Ask: sample?')).toEqual([])
  expect(extractDecides('~~~\nDECIDE: in tildes\nAsk: ?\n~~~')).toEqual([])
  expect(extractNeeded('UNCERTAIN: deployment path\nKNOWN:\n- local works\n\nNEEDED:\n\n- production path\n\nProse.')).toEqual([
    'UNCERTAIN: deployment path\nKNOWN:\n- local works\nNEEDED:\n- production path',
  ])
})

test('an UNCERTAIN with a NEEDED list is an item; one without, or KNOWN alone, is not', () => {
  const reply = [
    'UNCERTAIN: whether prod overrides it.',
    'KNOWN:',
    '- the default is 3',
    'NEEDED:',
    '- the deploy env file',
    '',
    'UNCERTAIN: nothing to ask.',
    'KNOWN:',
    '- all of it',
    '',
    'UNCERTAIN: inline.',
    'NEEDED: your answer',
    'OBSERVED: after it.',
  ].join('\n')
  expect(extractNeeded(reply)).toEqual([
    'UNCERTAIN: whether prod overrides it.\nKNOWN:\n- the default is 3\nNEEDED:\n- the deploy env file',
    'UNCERTAIN: inline.\nNEEDED: your answer',
  ])
  expect(itemsOf(`DECIDE: d\nAsk: ?\n\n${reply}`).map(one => one.key)).toEqual(['0', 'n0', 'n1'])
  expect(openLine(3, 1)).toBe('Open DECIDE: 3 · NEEDED: 1')
  expect(openLine(0, 2)).toBe('Open NEEDED: 2')
})

test('a NEEDED item is tagged N in the pane and the draft, and a sent Nn: line closes it', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('prompt.submit', (_, e) => ({ text: e.text }))
  const copied: string[] = []
  on('ui.copy', (_, e) => {
    copied.push(e.text)
    return { value: { isCopied: true } }
  })
  await appendReply($, 'rn', 'DECIDE: one\n- A: a\nAsk: ?\n\nUNCERTAIN: the env.\nNEEDED:\n- the file')
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await pane.find({ type: 'Text', text: /^N2\. the env\.$/ })).toBeDefined()
  await pane.press({ key: 'more-rn:n0' })
  await pane.input({ key: 'answer-rn:n0', text: 'it is at /etc/x' })
  await pane.press({ key: 'copy' })
  await $.prompt.submit({ text: 'N2: the env.\n-> it is at /etc/x', origin: { kind: 'composer' }, wait: false } as never)
  expect(await pane.find({ type: 'Text', text: /^N2\./ })).toBeUndefined()
  expect(await pane.find({ type: 'Text', text: /^D1\./ })).toBeDefined()
  await pane.unmount()
  expect(copied).toEqual(['N2: the env.\n-> it is at /etc/x'])
})

test('a label line after a list entry gets a blank line before it, outside code', () => {
  expect(spacedLabels('UNCERTAIN: u\nKNOWN:\n- a\nNEEDED:\n- b')).toBe('UNCERTAIN: u\n\nKNOWN:\n- a\n\nNEEDED:\n- b')
  expect(spacedLabels('```\n- a\nNEEDED:\n```')).toBe('```\n- a\nNEEDED:\n```')
})

test('labeled paragraphs in a reply are drawn with the label colored, the prose around them by the engine', async ($, on) => {
  const seen: string[] = []
  on('ui.render', { component: 'AssistantMessage' }, (_, e, next) => {
    seen.push(e.props.text)
    return next(e)
  })
  const text = 'Intro.\n\nOBSERVED: it is 3 (a.py:4).\nUNCERTAIN: prod.\nKNOWN:\n- x\nNEEDED:\n- y\n\nOutro.'
  const row = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'AssistantMessage',
    props: { text, isFirstOfReply: true },
  })
  expect(await row.find({ type: 'Text', text: 'OBSERVED:' })).toMatchObject({ props: { color: LABEL_COLORS.OBSERVED, bold: true } })
  expect(await row.find({ type: 'Text', text: 'NEEDED:' })).toMatchObject({ props: { color: LABEL_COLORS.NEEDED } })
  // Each label its own hue, given as a value tmux keeps apart.
  const hues = Object.values(LABEL_COLORS)
  expect(new Set(hues).size).toBe(hues.length)
  // Each one a color of the xterm 256-color cube (channels 0, 95, 135, 175,
  // 215, 255), so a 256-color terminal draws it unchanged.
  const cube = new Set(['00', '5f', '87', 'af', 'd7', 'ff'])
  expect(hues.every(hue => /^#([0-9a-f]{2}){3}$/.test(hue) && [1, 3, 5].every(i => cube.has(hue.slice(i, i + 2))))).toBe(true)
  expect(await row.find({ type: 'Markdown', text: 'it is 3 (a.py:4).' })).toBeDefined()
  expect(await row.find({ type: 'Markdown', text: '- y' })).toBeDefined()
  await row.unmount()
  expect(seen).toEqual(['Intro.\n', '\nOutro.'])
})

test('a text cuts into labeled paragraphs and the rest, code blocks whole', () => {
  expect(labelParts('a\nASSUMED: b\nc\n\nd\n```\nOBSERVED: in code\n```')).toEqual([
    { first: '', rest: 'a' },
    { label: 'ASSUMED', first: 'b', rest: 'c' },
    { first: '', rest: '\nd\n```\nOBSERVED: in code\n```' },
  ])
})

test('review A-mods-den-view-4: a DECIDE repeated in a later reply takes no number in the transcript', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  await appendReply($, 'q1', 'DECIDE: same\nAsk: ?')
  await appendReply($, 'q2', 'DECIDE: same\nAsk: ?')
  const row = await $.ui.mount({
    plugin: 'den-view',
    surface: 'terminal',
    component: 'AssistantMessage',
    props: { text: 'DECIDE: same\nAsk: ?', isFirstOfReply: true },
  })
  expect(await row.find({ type: 'Text', text: /^D\d/ })).toBeUndefined()
  expect(await row.find({ type: 'Text', text: 'DECIDE:' })).toBeDefined()
  await row.unmount()
})

test('a reply with new items raises one notification naming them', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  const sent: Array<{ text: string; title?: string }> = []
  on('ui.notify', (_, e) => {
    sent.push({ text: e.text, title: e.title })
    return { value: { isSent: true, channel: 'terminal_bell' } }
  })
  await appendReply($, 'rz', 'DECIDE: one\nAsk: ?\n\nUNCERTAIN: two\nNEEDED:\n- x')
  await appendReply($, 'rz', 'DECIDE: one\nAsk: ?')
  await appendReply($, 'ry', 'Just prose.')
  expect(sent).toEqual([{ text: 'D1, N2: one', title: 'Waiting for you' }])
})

test('closing items records what was decided; the pane lists it behind History', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('prompt.submit', (_, e) => ({ text: e.text }))
  on('clock.now', () => ({ value: new Date(2026, 11, 4, 9, 5).getTime() }))
  await appendReply($, 'rh', 'DECIDE: one\n- A: a\n- B: b\nAsk: ?\n\nDECIDE: two\nAsk: ?')
  await $.prompt.submit({ text: 'D1: one\n-> B', origin: { kind: 'composer' }, wait: false } as never)
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await pane.press({ key: 'done-rh:1' })
  await pane.press({ key: 'history' })
  expect(await pane.find({ type: 'Text', text: /^12-04 09:05 D1 one -> B$/ })).toBeDefined()
  expect(await pane.find({ type: 'Text', text: /^12-04 09:05 D2 two \(closed\)$/ })).toBeDefined()
  await pane.unmount()
})

test('Fable review 8, 10: Done keeps an unsent choice marked as not sent; Accept recommended twice adds once', async ($, on) => {
  on('session.append', (_, e, next) => next(e))
  on('clock.now', () => ({ value: new Date(2026, 11, 4, 9, 5).getTime() }))
  const copied: string[] = []
  on('ui.copy', (_, e) => {
    copied.push(e.text)
    return { value: { isCopied: true } }
  })
  await appendReply($, 'rk', 'DECIDE: one\n- A: a\n- B: b\nRecommend: B.\n\nDECIDE: two\n- A: x\nRecommend: A.')
  const pane = await $.ui.mount({ ...PANE, surface: 'terminal' })
  await pane.press({ key: 'accept-recommended' })
  await pane.press({ key: 'copy' })
  expect(copied).toEqual(['D1: one\n-> B\nD2: two\n-> A'])
  await pane.press({ key: 'done-rk:0' })
  await pane.press({ key: 'history' })
  expect(await pane.find({ type: 'Text', text: /^12-04 09:05 D1 one -> B \(not sent\)$/ })).toBeDefined()
  await pane.unmount()
})
