import { atom, read, update } from 'claude-code'
import type { EngineInterface } from 'claude-code'

// The working copy the session's folder is in, as the band shows it: its
// branch (or short revision), how many files differ, how many conflict, and
// how many revisions are not pushed. null outside a working copy.
export type RepoState = { branch: string; changes: number; conflicts: number; unpublished: number }

const repo = atom({ plugin: 'den-view', key: 'repo' } as const, null, { shape: 'repo-1' })

// The band's repo part: "main ↑2 ±5", "main ±5 !1", "main" when clean;
// nothing outside a working copy.
export function repoLine(state: RepoState | null): string | undefined {
  if (state === null) {
    return undefined
  }
  const parts = [
    state.branch,
    state.unpublished > 0 ? `↑${state.unpublished}` : '',
    state.changes > 0 ? `±${state.changes}` : '',
    state.conflicts > 0 ? `!${state.conflicts}` : '',
  ].filter(part => part !== '')
  return parts.join(' ')
}

// The session's folder, as session.start gives it (set again at each load).
let folder: string | undefined

export function setRepoFolder(cwd: string): void {
  folder = cwd
}

// Reads the working copy again (vcs.detect, then vcs.status). Called at the
// session's start and at each main-loop turn's end, never while drawing.
export async function refreshRepo($: EngineInterface): Promise<void> {
  // The session's folder now: a /cd or a worktree move changes it, so it is
  // asked each time; the folder session.start gave stands in where the
  // engine cannot say.
  let path = folder
  try {
    path = await $.session.cwd()
  } catch {
    // The start's folder, if any.
  }
  if (path === undefined) {
    return
  }
  try {
    const copy = await $.vcs.detect({ path })
    if (copy === null) {
      await update($, repo, () => null)
      return
    }
    const status = await $.vcs.status({ path: copy.root })
    if (status.changes === undefined) {
      await update($, repo, () => null)
      return
    }
    const branch = copy.branch ?? (copy.revision ?? '').slice(0, 7)
    const next: RepoState = {
      branch: branch === '' ? copy.vcs : branch,
      changes: status.changes.length,
      conflicts: status.changes.filter(one => one.state === 'conflict').length,
      unpublished: status.unpublished,
    }
    await update($, repo, () => next)
  } catch {
    // No disk, no version control, or a command that failed: no repo part.
    await update($, repo, () => null).catch(() => undefined)
  }
}

export async function repoText($: EngineInterface): Promise<string | undefined> {
  return repoLine(await read($, repo))
}
