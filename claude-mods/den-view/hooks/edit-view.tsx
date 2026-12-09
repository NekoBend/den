import { atom, read, update } from 'claude-code'
import type { EngineInterface, On } from 'claude-code'

import type { EditedFile } from '../types'

import { drawDiff, ruled } from './draw'
import { clockTime } from './times'
import { isFocus, recordWork } from './work'
import { EDIT_TOOLS, countResult, countsText, diffSource, editedPath, shownPath } from './edits'

export const EDITS_PANE = 'den-view-edits'
export const EDITS_TITLE = 'Edited files'
// Change the tag when EditedFile's fields change: it declines what an earlier
// version stored, which outlives a reload.
const files = atom({ plugin: 'den-view', key: 'files' } as const, [], {
  shape: 'edited-files-1',
})
// The most files the list keeps, the least recently edited going first.
const KEEP = 200
// Whether a finished edit draws as the mod's frame (it follows the engine's
// own fold). On again 2026-12-04 to try it alone, without the group unfold.
const FRAME_EDITS = true
// Whether a group made of edits alone is unfolded so each edit draws its
// frame. Off: it overrode the engine's own fold of the group (the owner
// found the rows right once it was gone).
const UNFOLD_EDIT_GROUPS = false
// Each edit's diff, newest last, for the Edited files pane: the file, the
// diff (a patch as a unified diff, a new file's lines as added ones), and
// when. Kept small: the newest KEEP_DIFFS edits, each cut at DIFF_CHARS.
export type EditDiff = { path: string; diff: string; at: number }
const diffs = atom({ plugin: 'den-view', key: 'editDiffs' } as const, [], { shape: 'edit-diffs-1' })
const KEEP_DIFFS = 100
const DIFF_CHARS = 8000
// The files whose diffs the person opened in the pane.
const openDiffs = atom({ plugin: 'den-view', key: 'openDiffs' } as const, [], { shape: 'open-diffs-1' })

// An edit's result as a unified diff: its patch, or a created file's lines
// as one hunk of added lines.
export function resultDiff(result: unknown): string {
  const r = result as { structuredPatch?: unknown; type?: unknown; content?: unknown } | undefined
  const patch = diffSource(r?.structuredPatch)
  if (patch !== '') {
    return patch
  }
  if (r?.type === 'create' && typeof r.content === 'string') {
    const lines = r.content.replace(/\n$/, '').split('\n')
    return [`@@ -0,0 +1,${lines.length} @@`, ...lines.map(line => `+${line}`)].join('\n')
  }
  return ''
}

// The lines a new file's Write shows.
const WRITE_HEAD = 8

// File edits: a summary line over each edit's row, and the files edited in
// their pane. `cwd` gives the session's directory, for relative paths.
export async function snapshotFiles($: EngineInterface): Promise<EditedFile[]> {
  return [...(await read($, files))]
}

export async function resetFiles($: EngineInterface): Promise<void> {
  await update($, files, () => [])
  await update($, diffs, () => [])
}

// After a restart, when the session holds no edited files yet.
export async function restoreFiles($: EngineInterface, saved: EditedFile[]): Promise<void> {
  if ((await read($, files)).length === 0) {
    await update($, files, () => saved.slice(-KEEP))
  }
}

export function registerEdits(on: On, cwd: () => string | undefined): void {
  // After each edit of the main conversation's or a subagent's: the file, how
  // many edits, and the lines added and removed, as the tool's patch says.
  on('tool.call', async ($, e, next) => {
    let startedAt: number | undefined
    try {
      startedAt = await $.clock.now()
    } catch {
      // No clock: the call goes without its run time.
    }
    const ran = await next(e)
    // Every finished call goes to the work pane's log, with its run time.
    if (ran.deny === undefined) {
      await recordWork($, {
        tool: e.tool,
        id: e.tool_use_id ?? '',
        args: e as unknown as Record<string, unknown>,
        isError: ran.isError === true,
        isAgent: e.agentId !== undefined,
        ...(startedAt === undefined ? {} : { startedAt }),
      })
    }
    // The tool's own arguments sit on the event beside its envelope.
    const path = editedPath(e.tool, e)
    if (path === undefined || ran.deny !== undefined || ran.isError) {
      return ran
    }
    const counts = countResult(ran.result)
    const at = await $.clock.now()
    const diff = resultDiff(ran.result)
    if (diff !== '') {
      const cut = diff.length > DIFF_CHARS ? `${diff.slice(0, DIFF_CHARS)}\n…` : diff
      await update($, diffs, list => [...list, { path, diff: cut, at }].slice(-KEEP_DIFFS))
    }
    await update($, files, list => {
      const before = list.find(one => one.path === path)
      const rest = list.filter(one => one.path !== path)
      const entry: EditedFile = {
        path,
        edits: (before?.edits ?? 0) + 1,
        added: (before?.added ?? 0) + counts.added,
        removed: (before?.removed ?? 0) + counts.removed,
        at,
      }
      return [...rest, entry].slice(-KEEP)
    })

    return ran
  })

  // The summary line over each edit's row; the engine's own drawing of the
  // edit, its diff included, stays under it.
  // A finished edit on the terminal draws as one frame: the tool, the file's
  // path (short: from the working folder, or …/scratchpad/…) and the lines
  // added and removed, over the diff (Code, format diff; a new file's first
  // WRITE_HEAD lines and how many more). A running, failed or interrupted
  // call and another surface keep the engine's rows, the path made short.
  // The terminal hands a standalone edit row isExpanded: true and draws its
  // result inside it, no ToolResult row (seen 2026-12-04), so isExpanded
  // cannot tell the ctrl+o view apart and is not asked: the frame stands in
  // both, and a new file shows its head in both.
  const isFramed = (surface: string, _isExpanded: boolean | undefined, isErrored: boolean) =>
    FRAME_EDITS && surface === 'terminal' && !isErrored

  on('ui.render', { component: 'ToolUse' }, async ($, e, next) => {
    // Focus: a finished call's row is in the work pane, not the transcript.
    // A call that failed or was interrupted stays, with what the engine says
    // of it: the work pane keeps no output.
    if (
      e.surface === 'terminal' &&
      !e.props.isRunning &&
      !e.props.isErrored &&
      !e.props.isInterrupted &&
      (await isFocus($))
    ) {
      const { Box } = $.ui.resolve(e)
      return <Box />
    }
    const key = EDIT_TOOLS[e.props.tool]
    const path = editedPath(e.props.tool, e.props.input)
    if (path === undefined || key === undefined) {
      // A command's row: on the terminal between rules in the theme's shell
      // color (red when it failed), its output drawn inside by the engine.
      // Other tools (an agent, a read, a search) are left as the engine draws
      // them: some draw their result as a row of its own, which the rules
      // could not take in (an Agent's frame closed above its result).
      if (e.surface !== 'terminal' || e.props.tool !== 'Bash') {
        return next(e)
      }
      const { Box, Text } = $.ui.resolve(e)
      const look = { columns: e.viewport?.columns, color: e.props.isErrored ? 'red' : 'bashBorder' }
      return ruled({ Box, Text }, look, await next(e))
    }
    const short = shownPath(path, cwd())
    const output = e.props.output as { structuredPatch?: unknown; type?: unknown; content?: unknown } | undefined
    const isDone = output !== undefined && !e.props.isRunning && !e.props.isInterrupted
    // A NotebookEdit's result holds cell sources, no patch: the engine draws
    // it, the path made short.
    // Another surface may link or resolve the path: it gets the engine's
    // row as it is.
    if (e.surface !== 'terminal') {
      return next(e)
    }
    if (!isDone || !isFramed(e.surface, e.props.isExpanded, e.props.isErrored) || e.props.tool === 'NotebookEdit') {
      const input = { ...(e.props.input as Record<string, unknown>), [key]: short }
      return next({ ...e, props: { ...e.props, input } })
    }
    const { Box, Code, Text } = $.ui.resolve(e)
    const counts = countResult(output)
    const created = output.type === 'create' && typeof output.content === 'string'
    const lines = created ? String(output.content).replace(/\n$/, '').split('\n') : []
    // Open or folded as the engine has the row: a click on it flips
    // isExpanded, the engine's own fold. A button of the mod's on the row
    // took the same click and flipped it back (the owner saw the two fight),
    // so the frame has none.
    const isOpen = e.props.isExpanded ?? false
    return ruled(
      { Box, Text },
      { color: 'cyan', columns: e.viewport?.columns, marginTop: 1 },
      <Box flexDirection="column">
        <Text wrap="truncate-end">
          <Text color="cyan" bold>
            {e.props.tool}
          </Text>{' '}
          {short}
          {'  '}
          <Text color="cyan" bold>
            {countsText(counts)}
          </Text>
          {created ? <Text dimColor> (new file)</Text> : ''}
        </Text>
        {isOpen &&
          (created ? (
            <Box flexDirection="column">
              <Code source={lines.slice(0, WRITE_HEAD).join('\n')} path={path} startLine={1} />
              {lines.length > WRITE_HEAD && <Text dimColor>… {lines.length - WRITE_HEAD} more lines in the file</Text>}
            </Box>
          ) : (
            drawDiff({ Box, Text }, diffSource(output.structuredPatch))
          ))}
      </Box>,
    )
  })

  // A run of edits the transcript folds into one count line (Made 1 edit
  // +1 -1): on the terminal, a group of edits alone unfolds where it is, so
  // each edit draws as its own framed row. A group that also reads, searches
  // or runs commands stays one line.
  on('ui.render', { component: 'ToolGroup' }, async ($, e, next) => {
    // Focus: a finished group's line is in the work pane too, when it holds
    // calls alone and none failed (isCallsOnly); any other group stays.
    if (
      e.surface === 'terminal' &&
      !e.props.isActive &&
      !e.props.isExpanded &&
      e.props.isCallsOnly === true &&
      (await isFocus($))
    ) {
      const { Box } = $.ui.resolve(e)
      return <Box />
    }
    const calls = e.props.calls
    const isEditsOnly = calls.length > 0 && calls.every(call => EDIT_TOOLS[call.tool] !== undefined)
    // Off for now (UNFOLD_EDIT_GROUPS): the engine's own fold of the group stands.
    if (!UNFOLD_EDIT_GROUPS || e.surface !== 'terminal' || e.props.isExpanded || !isEditsOnly) {
      return next(e)
    }
    return next({ ...e, props: { ...e.props, isExpanded: true } })
  })

  // The result row under an edit, where the terminal draws one apart: nothing
  // where its ToolUse drew the frame, else the engine's, the path made short.
  on('ui.render', { component: 'ToolResult' }, async ($, e, next) => {
    // Focus: a result row is left out unless it reports a failure.
    if (e.surface === 'terminal' && !e.props.isExpanded && !e.props.isErrored && (await isFocus($))) {
      const { Box } = $.ui.resolve(e)
      return <Box />
    }
    const output = e.props.output as { filePath?: unknown } | undefined
    if (EDIT_TOOLS[e.props.tool] === undefined || typeof output?.filePath !== 'string' || e.surface !== 'terminal') {
      return next(e)
    }
    if (isFramed(e.surface, e.props.isExpanded, e.props.isErrored)) {
      const { Box } = $.ui.resolve(e)
      return <Box />
    }
    return next({ ...e, props: { ...e.props, output: { ...output, filePath: shownPath(output.filePath, cwd()) } } })
  })

  // The pane: the files edited, the latest first, each with its counts and a
  // button that copies its path.
  on('ui.render', { component: 'Pane', requestId: EDITS_PANE }, async ($, e) => {
    const { Box, Button, Code, Text } = $.ui.resolve(e)
    const list = [...(await read($, files))].reverse()
    const kept = await read($, diffs)
    const opened = await read($, openDiffs)

    return (
      <Box flexDirection="column">
        {list.length === 0 && <Text dimColor>No files edited yet.</Text>}
        {list.map(one => (
          <Box key={`file-${one.path}`} flexDirection="column">
            <Box flexDirection="row">
              <Box flexGrow={1} flexShrink={1}>
                <Text wrap="truncate-end">
                  {`${shownPath(one.path, cwd())}  x${one.edits}  +${one.added} -${one.removed}`}
                </Text>
              </Box>
              <Button
                key={`diff-${one.path}`}
                label={opened.includes(one.path) ? 'Hide diff' : 'Diff'}
                onPress={() =>
                  update($, openDiffs, now =>
                    now.includes(one.path) ? now.filter(p => p !== one.path) : [...now, one.path].slice(-KEEP_DIFFS),
                  )
                }
              />
              <Text> </Text>
              <Button
                key={`copy-${one.path}`}
                label="Copy path"
                onPress={async press => {
                  const copied = await $.ui.copy({ text: one.path, surface: press.surface })
                  $.ui.toast(copied.isCopied ? 'Path copied.' : 'Could not copy the path.')
                }}
              />
            </Box>
            {/* Opened: each of the file's kept edits, newest first, as a diff. */}
            {opened.includes(one.path) && (
              <Box flexDirection="column" paddingLeft={2}>
                {kept.filter(d => d.path === one.path).length === 0 && (
                  <Text dimColor>No diff kept for this file.</Text>
                )}
                {[...kept]
                  .map((d, i) => ({ ...d, i }))
                  .filter(d => d.path === one.path)
                  .reverse()
                  .map(d => (
                    <Box key={`d-${d.i}`} flexDirection="column" marginBottom={1}>
                      <Text dimColor>{clockTime(d.at).slice(11)}</Text>
                      {drawDiff({ Box, Text }, d.diff)}
                    </Box>
                  ))}
              </Box>
            )}
          </Box>
        ))}
      </Box>
    )
  })
}
