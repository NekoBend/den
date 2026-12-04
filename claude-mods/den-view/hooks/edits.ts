// The tools whose calls change a file, and the input field naming it.
export const EDIT_TOOLS: Record<string, string> = {
  Edit: 'file_path',
  Write: 'file_path',
  NotebookEdit: 'notebook_path',
}

type Hunk = { lines: string[] }

// Added and removed lines of a structured patch: each hunk line starts with
// "+", "-" or " " (context).
export function countPatch(patch: unknown): { added: number; removed: number } {
  let added = 0
  let removed = 0
  if (!Array.isArray(patch)) {
    return { added, removed }
  }
  for (const hunk of patch as Hunk[]) {
    for (const line of Array.isArray(hunk?.lines) ? hunk.lines : []) {
      if (typeof line !== 'string') continue
      if (line.startsWith('+')) added += 1
      else if (line.startsWith('-')) removed += 1
    }
  }
  return { added, removed }
}

// The edited path from a call's input, or undefined for a tool that edits none.
export function editedPath(tool: string, input: unknown): string | undefined {
  const field = EDIT_TOOLS[tool]
  if (field === undefined || typeof input !== 'object' || input === null) {
    return undefined
  }
  const value = (input as Record<string, unknown>)[field]
  return typeof value === 'string' && value !== '' ? value : undefined
}

// A path as the person reads it: under the session's directory, relative to
// it; elsewhere, as it is.
export function shownPath(path: string, cwd: string | undefined): string {
  if (cwd && cwd !== '/') {
    const base = cwd.endsWith('/') ? cwd : `${cwd}/`
    if (path.startsWith(base)) {
      return path.slice(base.length)
    }
  }
  // A session's scratchpad sits deep under /tmp: from its own folder on,
  // led by …/ so it never reads as a path from the working folder.
  const at = path.indexOf('/scratchpad/')
  if (at !== -1) {
    return `…${path.slice(at)}`
  }
  return path
}

// The counts as the tool row shows them: "+5 -7".
export function countsText(counts: { added: number; removed: number }): string {
  return `+${counts.added} -${counts.removed}`
}

// The lines an edit's result added and removed: its patch, or for a file a
// Write created (type create, whose patch is empty) the lines of its content.
export function countResult(result: unknown): { added: number; removed: number } {
  const r = result as { structuredPatch?: unknown; type?: unknown; content?: unknown } | undefined
  const counted = countPatch(r?.structuredPatch)
  if (counted.added === 0 && counted.removed === 0 && r?.type === 'create' && typeof r.content === 'string') {
    const lines = r.content.split('\n')
    return { added: lines.at(-1) === '' ? lines.length - 1 : lines.length, removed: 0 }
  }
  return counted
}

// An edit's patch as a unified diff, for a Code drawn with format diff:
// each hunk's @@ header, then its lines. Empty when there is no patch.
export function diffSource(patch: unknown): string {
  if (!Array.isArray(patch)) {
    return ''
  }
  return (patch as Hunk[])
    .flatMap(hunk => {
      const h = hunk as { oldStart?: number; oldLines?: number; newStart?: number; newLines?: number; lines?: unknown }
      const lines = Array.isArray(h.lines) ? h.lines.filter((line): line is string => typeof line === 'string') : []
      return [`@@ -${h.oldStart ?? 0},${h.oldLines ?? 0} +${h.newStart ?? 0},${h.newLines ?? 0} @@`, ...lines]
    })
    .join('\n')
}
