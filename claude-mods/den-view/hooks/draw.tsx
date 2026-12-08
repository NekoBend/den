import type { Elements, RenderElement } from 'claude-code'

import { LABEL_COLORS, labelParts, spacedLabels } from './extract'

type Ui = Pick<Elements['terminal'], 'Box' | 'Markdown' | 'Text'>

// A frame with no side lines: a rule over the content, with a heading on it
// when given, and a rule under it, each with its ends bent inward. A boxed frame put a border character at the
// start and end of each line, which text copied from the terminal carried
// along. The rules are as wide as the terminal (its columns, less a margin),
// or 80 columns where the surface does not say. A background, when given,
// is laid under the content between the rules.
export function ruled(
  ui: Pick<Elements['terminal'], 'Box' | 'Text'>,
  look: { color?: string; head?: string; columns?: number; marginTop?: number; background?: string },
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
      {look.background === undefined ? (
        inner
      ) : (
        <Box flexDirection="column" backgroundColor={look.background}>
          {inner}
        </Box>
      )}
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
