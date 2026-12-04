import { atom, read, update } from 'claude-code'
import type { On } from 'claude-code'

export const CONTEXT_PANE = 'den-view-context'
export const CONTEXT_TITLE = 'Context'

// The context window's fill as last measured; null before the first reply.
const fill = atom({ plugin: 'den-view', key: 'contextFill' } as const, null, {
  shape: 'context-fill-1',
})

// Tokens as the status line reads them: 840, 84k, 1.2M.
export function shortTokens(n: number): string {
  if (n >= 1_000_000) {
    return `${(n / 1_000_000).toFixed(1)}M`
  }
  return n >= 1_000 ? `${Math.round(n / 1_000)}k` : String(n)
}

// The status line: "Context 42% (84k / 200k)", or nothing before a reading.
export function contextLine(context: { tokens?: number; window: number; percent?: number }): string | undefined {
  if (context.tokens === undefined || context.percent === undefined) {
    return undefined
  }
  return `Context ${context.percent}% (${shortTokens(context.tokens)} / ${shortTokens(context.window)})`
}

// How full the context window is: a status line under the prompt that
// follows each measurement, and a pane with the window broken down as
// /context breaks it (estimated locally: no request is sent).
export function registerContext(on: On): void {
  on('session.measure', async ($, e, next) => {
    const measured = await next(e)
    if (e.changed.includes('context')) {
      const { tokens, window, percent } = e.context
      $.ui.status(contextLine(e.context))
      await update($, fill, () =>
        tokens === undefined || percent === undefined ? null : { tokens, window, percent },
      )
    }
    return measured
  })

  on('ui.render', { component: 'Pane', requestId: CONTEXT_PANE }, async ($, e) => {
    const { Box, Progress, Text } = $.ui.resolve(e)
    // Read so that each measurement redraws the pane.
    const last = await read($, fill)
    const { context } = await $.session.usage({ breakdown: 'summary', columns: e.props.bodyColumns })
    const breakdown = context.breakdown
    if (breakdown === undefined) {
      return (
        <Text dimColor>
          {last ? contextLine(last) : 'No reading yet: the first reply measures the context.'}
        </Text>
      )
    }
    const rows = breakdown.categories.filter(one => one.kind !== 'deferred' && one.tokens > 0)
    const share = (tokens: number) => Math.round((tokens / breakdown.rawMaxTokens) * 100)
    const files = [...breakdown.memoryFiles].sort((a, b) => b.tokens - a.tokens).slice(0, 5)
    return (
      <Box flexDirection="column">
        <Progress
          label="Context"
          value={Math.min(breakdown.percentage, 100)}
          max={100}
          valueText={`${breakdown.percentage}% (${shortTokens(breakdown.totalTokens)} / ${shortTokens(breakdown.rawMaxTokens)})`}
        />
        {/* The status line's figure is the last response's measured fill
            over the model's window; the bar estimates against the
            compaction window. They differ, so both are named. */}
        <Text dimColor>
          The bar: estimated as /context counts it, against the compaction window; {breakdown.model}.
        </Text>
        {last && <Text dimColor>The status line: {contextLine(last)}, measured at the last response.</Text>}
        <Box flexDirection="column" marginTop={1}>
          {rows.map(one => (
            <Box key={`cat-${one.name}`} flexDirection="row">
              <Box flexGrow={1} flexShrink={1}>
                <Text color={one.color} wrap="truncate-end">
                  {one.kind === 'used' ? '■' : '□'} {one.name}
                </Text>
              </Box>
              <Text>
                {shortTokens(one.tokens).padStart(6)} {String(share(one.tokens)).padStart(3)}%
              </Text>
            </Box>
          ))}
        </Box>
        {files.length > 0 && (
          <Box flexDirection="column" marginTop={1}>
            <Text bold>Largest memory files</Text>
            {files.map(one => (
              <Box key={`file-${one.path}`} flexDirection="row">
                <Box flexGrow={1} flexShrink={1}>
                  <Text wrap="truncate-end">{one.path}</Text>
                </Box>
                <Text>{shortTokens(one.tokens).padStart(6)}</Text>
              </Box>
            ))}
          </Box>
        )}
      </Box>
    )
  })
}
