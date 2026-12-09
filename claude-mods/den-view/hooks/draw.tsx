import type { Elements, RenderElement } from 'claude-code'

import { LABEL_COLORS, labelParts, spacedLabels } from './extract'

type Ui = Pick<Elements['terminal'], 'Box' | 'Markdown' | 'Text'>

// A frame with no side lines: a rule over the content, with a heading on it
// when given, and a rule under it, each with its ends bent inward. A boxed frame put a border character at the
// start and end of each line, which text copied from the terminal carried
// along. The rules are as wide as the terminal (its columns, less a margin),
// or 80 columns where the surface does not say. No background: under tmux
// one painted the whole reply in a bright color that hid the labels.
export function ruled(
  ui: Pick<Elements['terminal'], 'Box' | 'Text'>,
  look: { color?: string; head?: string; columns?: number; marginTop?: number },
  inner: RenderElement,
): RenderElement {
  const { Box, Text } = ui
  const width = Math.max(10, (look.columns ?? 80) - 4)
  const paint = look.color === undefined ? { dimColor: true } : { color: look.color }
  const lead = look.head === undefined ? '' : `── ${look.head} `
  // Each rule's ends bend in toward the content (╭ ╮ over it, ╰ ╯ under
  // it); the content's own lines carry nothing.
  return (
    <Box flexDirection="column" {...(look.marginTop === undefined ? {} : { marginTop: look.marginTop })}>
      <Text {...paint} wrap="truncate-end">
        {'╭'}
        {lead}
        {'─'.repeat(Math.max(0, width - 2 - [...lead].length))}
        {'╮'}
      </Text>
      {inner}
      <Text {...paint} wrap="truncate-end">
        {'╰'}
        {'─'.repeat(width - 2)}
        {'╯'}
      </Text>
    </Box>
  )
}

// A labeled paragraph drawn by the mod: its label in the label's color, bold,
// then the rest as markdown; a label alone on its line heads the lines under
// it.
export function drawLabel(ui: Ui, label: string, first: string, rest: string, key: string): RenderElement {
  const { Box, Markdown, Text } = ui
  const tag = (
    <Text color={LABEL_COLORS[label]} bold>
      {label}:
    </Text>
  )
  if (first === '') {
    return (
      <Box key={key} flexDirection="column" marginTop={1}>
        {tag}
        {rest.trim() !== '' && <Markdown text={spacedLabels(rest)} />}
      </Box>
    )
  }
  return (
    <Box key={key} flexDirection="row" marginTop={1}>
      {tag}
      <Text> </Text>
      <Box flexGrow={1} flexShrink={1} flexDirection="column">
        <Markdown text={spacedLabels([first, rest].filter(part => part !== '').join('\n'))} />
      </Box>
    </Box>
  )
}

// A text drawn with its labels colored: labeled paragraphs by drawLabel, the
// rest as markdown.
export function drawLabeled(ui: Ui, text: string, key: string): RenderElement[] {
  return labelParts(text).flatMap((part, i) => {
    if (part.label !== undefined) {
      return [drawLabel(ui, part.label, part.first, part.rest, `${key}-${i}`)]
    }
    return part.rest.trim() === '' ? [] : [<ui.Markdown key={`${key}-${i}`} text={spacedLabels(part.rest)} />]
  })
}

// A unified diff drawn line by line with its +, - and @@ marks kept as
// text: + lines green, - lines red, @@ headers cyan, the lines around them
// dim, colors on the text alone (the engine's diff format paints whole
// rows). Copied, it reads as a diff.
export const DIFF_COLORS = { added: '#5fd75f', removed: '#ff5f5f', hunk: '#00d7d7' }

export function drawDiff(ui: Pick<Elements['terminal'], 'Box' | 'Text'>, source: string): RenderElement {
  const { Box, Text } = ui
  return (
    <Box flexDirection="column">
      {source.split('\n').map((line, i) => {
        const key = `diff-${i}`
        if (line.startsWith('@@')) {
          return (
            <Text key={key} color={DIFF_COLORS.hunk}>
              {line}
            </Text>
          )
        }
        if (line.startsWith('+')) {
          return (
            <Text key={key} color={DIFF_COLORS.added}>
              {line}
            </Text>
          )
        }
        if (line.startsWith('-')) {
          return (
            <Text key={key} color={DIFF_COLORS.removed}>
              {line}
            </Text>
          )
        }
        return (
          <Text key={key} dimColor>
            {line === '' ? ' ' : line}
          </Text>
        )
      })}
    </Box>
  )
}
