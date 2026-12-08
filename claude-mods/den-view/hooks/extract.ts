// The labels that start a line of their own in Claude's replies. A DECIDE
// runs from its "DECIDE:" line through its ending ("Recommend:", "Ask:",
// "No recommendation:") and the lines that continue it, up to a blank line;
// blank lines, tables and code blocks before the ending belong to it. The
// next of these labels ends it at once. A DECIDE that never reaches an
// ending stops at its first blank line, so the prose after it stays out.
const LABELS = /^(OBSERVED|ASSUMED|DECIDE|DISAGREE|UNCERTAIN|KNOWN|NEEDED):/
const ENDING = /^\s*(Recommend|Ask|No recommendation):/
const FENCE = /^\s*(```|~~~)/
// A line markdown draws as indented code: four spaces or a tab in front. A
// label there is an example, never an item.
const INDENTED_CODE = /^( {4}|\t)/

// The longest text an item keeps.
export const MAX_TEXT = 2000

// Where each DECIDE sits in a text's lines: [start, end), end exclusive.
function decideRanges(lines: string[]): Array<[number, number]> {
  const found: Array<[number, number]> = []
  let start = -1
  let isEnded = false
  let inFence = false
  const close = (end: number) => {
    if (start === -1) {
      return
    }
    let stop = end
    if (!isEnded) {
      // No ending: keep the lines before the first blank one outside a fence.
      let fenced = false
      for (let i = start; i < end; i++) {
        const line = (lines[i] ?? '').trim()
        if (FENCE.test(line)) {
          fenced = !fenced
        } else if (!fenced && line === '') {
          stop = i
          break
        }
      }
    }
    found.push([start, stop])
    start = -1
  }
  lines.forEach((raw, i) => {
    const line = raw.replace(/\s+$/, '')
    if (FENCE.test(line)) {
      inFence = !inFence
      return
    }
    if (inFence) {
      return
    }
    const bare = line.replace(/^\s+/, '')
    const isCode = INDENTED_CODE.test(line)
    if (bare.startsWith('DECIDE:') && !isCode) {
      close(i)
      start = i
      isEnded = false
    } else if (start !== -1 && ((LABELS.test(bare) && !isCode) || (isEnded && bare === ''))) {
      close(i)
    } else if (start !== -1 && ENDING.test(bare)) {
      isEnded = true
    }
  })
  close(lines.length)
  return found
}

// A DECIDE's text as an item keeps it: each line's indent and trailing space
// gone outside code blocks, trimmed, cut at MAX_TEXT.
function itemText(lines: string[]): string {
  let inFence = false
  return lines
    .map(raw => {
      const line = raw.replace(/\s+$/, '')
      if (FENCE.test(line)) {
        inFence = !inFence
        return line
      }
      return inFence ? line : line.replace(/^\s+/, '')
    })
    .join('\n')
    .trim()
    .slice(0, MAX_TEXT)
}

export function extractDecides(text: string): string[] {
  const lines = text.split('\n')
  return decideRanges(lines).map(([start, end]) => itemText(lines.slice(start, end)))
}

// A text cut into its prose and its DECIDE items, in order; a DECIDE part
// carries its text as an item keeps it (`item`) beside the text as written.
export type Segment = { kind: 'prose'; text: string } | { kind: 'decide'; text: string; item: string }

export function segmentsOf(text: string): Segment[] {
  const lines = text.split('\n')
  const out: Segment[] = []
  let at = 0
  for (const [start, end] of decideRanges(lines)) {
    if (start > at) {
      out.push({ kind: 'prose', text: lines.slice(at, start).join('\n') })
    }
    const own = lines.slice(start, end)
    out.push({ kind: 'decide', text: own.join('\n'), item: itemText(own) })
    at = end
  }
  if (at < lines.length) {
    out.push({ kind: 'prose', text: lines.slice(at).join('\n') })
  }
  return out
}

// The numbers a sent reply answers: its lines that open with "Dn:" or "Nn:"
// (the reply draft's form) and whose next written line is an arrow with an
// answer after it ("-> B"). Lines in code blocks, indented code or quotes
// are examples, and a number with no answer is not answered: the item stays.
export function answeredItems(text: string): Array<{ n: number; answer: string }> {
  const found: Array<{ n: number; answer: string }> = []
  const lines = text.split('\n')
  let inFence = false
  lines.forEach((line, i) => {
    if (FENCE.test(line)) {
      inFence = !inFence
      return
    }
    const m = /^\s*[DN](\d+):/.exec(line)
    if (inFence || m === null || INDENTED_CODE.test(line) || /^\s*>/.test(line)) {
      return
    }
    const next = lines.slice(i + 1).find(one => one.trim() !== '') ?? ''
    const arrow = /^\s*->\s*(\S.*)$/.exec(next)
    const n = Number(m[1])
    if (arrow?.[1] !== undefined && !found.some(one => one.n === n)) {
      found.push({ n, answer: arrow[1].trim() })
    }
  })
  return found
}

export function answeredNumbers(text: string): number[] {
  return answeredItems(text).map(one => one.n)
}

// The UNCERTAIN blocks that leave the person something to answer: from an
// "UNCERTAIN:" line through its KNOWN: and NEEDED: lists, up to a blank line
// or another label; kept only with a NEEDED: list that has an entry (on its
// line or in the lines after it). Code blocks are skipped.
const NEEDED_PARTS = /^(KNOWN|NEEDED):/
export function extractNeeded(text: string): string[] {
  const found: string[] = []
  let current: string[] | null = null
  let inFence = false
  const close = () => {
    if (current !== null) {
      const at = current.findIndex(line => line.startsWith('NEEDED:'))
      const hasEntry =
        at !== -1 &&
        ((current[at] ?? '').replace(/^NEEDED:\s*/, '') !== '' || current.slice(at + 1).some(line => line !== ''))
      if (hasEntry) {
        found.push(current.join('\n').trim().slice(0, MAX_TEXT))
      }
      current = null
    }
  }
  const lines = text.split('\n')
  lines.forEach((raw, i) => {
    const line = raw.replace(/\s+$/, '')
    if (FENCE.test(line)) {
      close()
      inFence = !inFence
      return
    }
    if (inFence) {
      return
    }
    const bare = line.replace(/^\s+/, '')
    const isCode = INDENTED_CODE.test(line)
    // A blank line inside the block stays in it when the next written line
    // is a section (KNOWN:, NEEDED:) or a list entry; anything else ends it.
    const ahead = (lines.slice(i + 1).find(one => one.trim() !== '') ?? '').replace(/^\s+/, '')
    const goesOn = NEEDED_PARTS.test(ahead) || /^([-*+]|\d+\.)\s/.test(ahead)
    if (bare.startsWith('UNCERTAIN:') && !isCode) {
      close()
      current = [bare]
    } else if (current !== null && bare === '' && goesOn) {
      return
    } else if (current !== null && (bare === '' || (LABELS.test(bare) && !NEEDED_PARTS.test(bare) && !isCode))) {
      close()
    } else if (current !== null) {
      current.push(bare)
    }
  })
  close()
  return found
}

// The items a reply holds, each with its key in the reply: a DECIDE by its
// place among the DECIDEs ("0", "1", ...), an UNCERTAIN with a NEEDED list by
// its place among those ("n0", "n1", ...).
export function itemsOf(text: string): Array<{ key: string; body: string }> {
  return [
    ...extractDecides(text).map((body, i) => ({ key: String(i), body })),
    ...extractNeeded(text).map((body, i) => ({ key: `n${i}`, body })),
  ]
}

// Whether an item is an UNCERTAIN with a NEEDED list rather than a DECIDE.
export function isNeeded(text: string): boolean {
  return text.startsWith('UNCERTAIN:')
}

// An item's tag: D12 for a DECIDE, N12 for a NEEDED; one count for both.
export function tagOf(item: { n: number; text: string }): string {
  return `${isNeeded(item.text) ? 'N' : 'D'}${item.n}`
}

// An item's title: its first line, its label left out.
export function titleOf(text: string): string {
  return (text.split('\n')[0] ?? '').replace(/^(DECIDE|UNCERTAIN):\s*/, '')
}

// A reply that answers each open DECIDE in turn: its number and first line,
// an arrow to write the answer after. One block for all, to copy or fill at
// once; the numbers say which answer is whose.
// `answers` holds what the person wrote for an item, by its id.
export function replyDraft(
  items: Array<{ id?: string; n: number; text: string }>,
  answers: ReadonlyArray<{ id: string; text: string }> = [],
): string {
  return items
    .map(({ id, n, text }) => {
      const answer = answers.find(one => one.id === id)?.text ?? ''
      return `${tagOf({ n, text })}: ${titleOf(text)}\n-> ${answer}`
    })
    .join('\n')
}

const OPTION = /^\s*-\s+([A-Z])[:.)]\s+/

// A DECIDE cut into its parts: the lines before its first option (the
// question), each option ("- A: ...", "- A. ...", "- A) ...", with the lines
// that continue it, the marker left out), and the rest from its ending
// (Recommend:, Ask:, No recommendation:) on.
export function splitDecide(text: string): {
  head: string
  options: Array<{ letter: string; text: string }>
  tail: string
} {
  const head: string[] = []
  const options: Array<{ letter: string; lines: string[] }> = []
  const tail: string[] = []
  let inFence = false
  for (const line of text.split('\n')) {
    // A code block's lines belong to the part they sit in, as written: an
    // option or an ending inside one is an example.
    const wasFence = inFence
    if (FENCE.test(line)) {
      inFence = !inFence
    }
    const isCode = wasFence || FENCE.test(line)
    const m = isCode ? null : OPTION.exec(line)
    if (tail.length === 0 && m?.[1]) {
      options.push({ letter: m[1], lines: [line.slice(m[0].length)] })
    } else if (tail.length > 0 || (!isCode && ENDING.test(line))) {
      tail.push(line)
    } else if (options.length > 0) {
      options[options.length - 1]?.lines.push(isCode ? line : line.trim())
    } else {
      head.push(line)
    }
  }
  return {
    head: head.join('\n'),
    options: options.map(one => ({ letter: one.letter, text: one.lines.join('\n') })),
    tail: tail.map(line => line.trim()).join('\n'),
  }
}

// The option letters a DECIDE lists, in order, each letter once.
export function optionsOf(text: string): string[] {
  const found: string[] = []
  for (const { letter } of splitDecide(text).options) {
    if (!found.includes(letter)) {
      found.push(letter)
    }
  }
  return found
}

// The option a DECIDE recommends: the letter its "Recommend:" line opens
// with (Recommend: B, ... / Recommend: option B ...), if the DECIDE lists it.
export function recommendedOf(text: string): string | undefined {
  const { options, tail } = splitDecide(text)
  // The ending is the tail's first line; what follows it may quote anything.
  const m = /^Recommend:\s*(?:option\s+)?([A-Z])(?![A-Za-z0-9])/i.exec(tail.split('\n')[0] ?? '')
  const letter = m?.[1]
  return letter && options.some(one => one.letter === letter) ? letter : undefined
}

// The reply to one item: its chosen option, its written answer, or both.
export function replyOf(choice: string | undefined, answer: string | undefined): string {
  const parts = [choice ?? '', answer ?? ''].filter(part => part !== '')
  return parts.join(' / ')
}

// An item's text as markdown draws it apart: a blank line before each label
// line (KNOWN:, NEEDED:, Recommend:, Ask:, No recommendation:) that follows a
// written line, which markdown would otherwise draw as part of the list
// entry above it. Code blocks are left alone.
export function spacedLabels(text: string): string {
  const out: string[] = []
  let inFence = false
  for (const line of text.split('\n')) {
    if (FENCE.test(line)) {
      inFence = !inFence
    }
    const prev = out[out.length - 1]
    if (!inFence && /^\s*(KNOWN|NEEDED|Recommend|Ask|No recommendation):/.test(line) && prev !== undefined && prev.trim() !== '') {
      out.push('')
    }
    out.push(line)
  }
  return out.join('\n')
}

// The colors of the labels in Claude's replies, one hue each. Each is a
// color the xterm 256-color table holds as it is (the number after it), so
// tmux or a terminal without truecolor draws it unchanged rather than
// rounding it onto a neighbour (a named color is the terminal's own palette
// entry, and UNCERTAIN and NEEDED were once both magenta).
export const LABEL_COLORS: Record<string, string> = {
  OBSERVED: '#5fd75f', // 77, green
  ASSUMED: '#d7af00', // 178, amber
  DECIDE: '#00d7d7', // 44, cyan
  DISAGREE: '#ff5f5f', // 203, red
  UNCERTAIN: '#af87ff', // 141, purple
  KNOWN: '#5fafff', // 75, blue
  NEEDED: '#ff87d7', // 212, pink
}
const LABEL_LINE = /^\s*(OBSERVED|ASSUMED|DECIDE|DISAGREE|UNCERTAIN|KNOWN|NEEDED):[ \t]?(.*)$/

// A text cut into its labeled paragraphs and the rest, in order. A labeled
// paragraph runs from a line that opens with a label to a blank line or the
// next such line; `first` is what follows the label on its line, `rest` the
// paragraph's other lines. Code blocks are never cut.
export type LabelPart = { label?: string; first: string; rest: string }

export function labelParts(text: string): LabelPart[] {
  const parts: LabelPart[] = []
  let plain: string[] = []
  let current: { label: string; first: string; lines: string[] } | null = null
  let inFence = false
  const flush = () => {
    if (current !== null) {
      parts.push({ label: current.label, first: current.first, rest: current.lines.join('\n') })
      current = null
    }
    if (plain.length > 0) {
      parts.push({ first: '', rest: plain.join('\n') })
      plain = []
    }
  }
  for (const line of text.split('\n')) {
    if (FENCE.test(line)) {
      inFence = !inFence
    }
    const m = inFence || INDENTED_CODE.test(line) ? null : LABEL_LINE.exec(line)
    if (m?.[1] !== undefined) {
      flush()
      current = { label: m[1], first: (m[2] ?? '').trim(), lines: [] }
    } else if (current !== null && !inFence && line.trim() === '') {
      const done = current
      current = null
      parts.push({ label: done.label, first: done.first, rest: done.lines.join('\n') })
      plain.push(line)
    } else if (current !== null) {
      current.lines.push(line)
    } else {
      plain.push(line)
    }
  }
  flush()
  return parts
}
