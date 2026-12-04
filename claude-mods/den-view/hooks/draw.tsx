import type { Elements, RenderElement } from 'claude-code'

import { LABEL_COLORS, labelParts, spacedLabels } from './extract'

type Ui = Pick<Elements['terminal'], 'Box' | 'Markdown' | 'Text'>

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
