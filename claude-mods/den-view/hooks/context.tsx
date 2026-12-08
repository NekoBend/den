import { atom, read, update } from 'claude-code'
import type { EngineInterface, On } from 'claude-code'

export const CONTEXT_PANE = 'den-view-context'
export const CONTEXT_TITLE = 'Context'

// The context window's fill as last measured; null before the first reply.
const fill = atom({ plugin: 'den-view', key: 'contextFill' } as const, null, {
  shape: 'context-fill-1',
})

// The model and effort the main loop last ran at: the model as /model shows
// it, the effort level the engine's Stop hook reported for the turn (absent
// on a model without effort, and before the first turn ends).
const look = atom({ plugin: 'den-view', key: 'sessionLook' } as const, null, {
  shape: 'session-look-1',
})
// The plan's usage windows as the last response reported them (five_hour,
// seven_day, a gateway's spend_limit), each with how much is used.
const limits = atom({ plugin: 'den-view', key: 'usageLimits' } as const, [], { shape: 'usage-limits-1' })

// A usage window as the band shows it: "5h 42%", "7d 10%".
export function limitLine(windows: ReadonlyArray<{ kind: string; percentUsed: number }>): string | undefined {
  const names: Record<string, string> = { five_hour: '5h', seven_day: '7d' }
  const parts = windows.map(one => `${names[one.kind] ?? one.kind} ${Math.round(one.percentUsed)}%`)
  return parts.length > 0 ? parts.join(' · ') : undefined
}

// The band's status: the model and effort, then the context fill, each part
// left out until it is known: "Opus 5.5 · high · Context 42% (84k / 200k)".
export function statusLine(
  model: string | undefined,
  effort: string | undefined,
  context: { tokens?: number; window: number; percent?: number } | null,
): string | undefined {
  const parts = [model, effort, context ? contextLine(context) : undefined].filter(
    (part): part is string => part !== undefined && part !== '',
  )
  return parts.length > 0 ? parts.join(' · ') : undefined
}

// The model, effort and context fill as the band above the prompt shows
// them (it reads them while drawing, so a change redraws it).
export async function statusText($: EngineInterface): Promise<string | undefined> {
  const known = await read($, look)
  const parts = [statusLine(known?.model, known?.effort, await read($, fill)), limitLine(await read($, limits))]
  const shown = parts.filter((part): part is string => part !== undefined)
  return shown.length > 0 ? shown.join(' · ') : undefined
}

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

// How full the context window is: shown in the band above the prompt (with
// the model and effort), following each measurement, and a pane with the window broken down as
// /context breaks it (estimated locally: no request is sent).
export function registerContext(on: On): void {
  on('session.measure', async ($, e, next) => {
    const measured = await next(e)
    if (e.changed.includes('rateLimits')) {
      const windows = e.rateLimits.map(one => ({ kind: one.kind, percentUsed: one.percentUsed }))
      await update($, limits, () => windows)
    }
    if (e.changed.includes('context')) {
      const { tokens, window, percent } = e.context
      await update($, fill, () =>
        tokens === undefined || percent === undefined ? null : { tokens, window, percent },
      )
    }
    return measured
  })

  // Each main-loop turn's end: the model the session runs and the effort the
  // engine reported for the turn, kept on the status line (a /model or
  // /effort change shows from the next turn's end).
  on('classic.Stop', async ($, e, next) => {
    const done = await next(e)
    if (e.agent_id === undefined) {
      try {
        const model = await $.session.model()
        const effort = e.effort?.level
        await update($, look, () => ({ model, ...(effort === undefined ? {} : { effort }) }))
        } catch {
        // No model to read: the status line keeps what it had.
      }
    }
    return done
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
