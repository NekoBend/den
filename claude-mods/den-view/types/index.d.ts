// n: the item's number in this session (D1, D2, ...), never reused.
export type Decide = { id: string; n: number; text: string; isDone: boolean }

export type EditedFile = {
  path: string
  edits: number
  added: number
  removed: number
  // When the last edit ended, in milliseconds since the epoch.
  at: number
}

declare module 'claude-code' {
  interface PluginState {
    'den-view': { decides: Shaped<Decide[]>; files: Shaped<EditedFile[]>; shownDecide: string | null; decideChoices: Shaped<Array<{ id: string; text: string }>>; decideAnswers: Shaped<Array<{ id: string; text: string }>>; decideFolds: Shaped<Array<{ id: string; isFolded: boolean }>>; contextFill: Shaped<{ tokens: number; window: number; percent: number } | null>; rowTimes: Shaped<Array<{ key: string; at: number }>>; decisions: Shaped<Array<{ id: string; tag: string; title: string; reply: string; at: number; isSent?: boolean }>>; showHistory: boolean; loadedSession: string | null; turnEnds: Shaped<Array<{ key: string; durationMs: number; at: number }>>; inbox: Shaped<Array<{ id: string; kind: string; from: string; text: string; at: number }>>; inboxSeen: number; inboxArrived: number; openMessages: Shaped<string[]>; editDiffs: Shaped<Array<{ path: string; diff: string; at: number }>>; openDiffs: Shaped<string[]>; sessionLook: Shaped<{ model: string; effort?: string } | null>; focus: boolean; workWhole: boolean; repo: Shaped<{ branch: string; changes: number; conflicts: number; unpublished: number } | null>; usageLimits: Shaped<Array<{ kind: string; percentUsed: number }>>; work: Shaped<Array<{ id: string; tool: string; what: string; isError: boolean; at: number; isAgent: boolean; ms?: number }>> }
  }
}
