export type Worker = {
  state: string
  plan: string
  task: string
  done: number
  total: number
  started: number
  ended: number
  log: string
}

export type Entry = { kind: 'reply' | 'command' | 'output' | 'failed' | 'file' | 'error'; text: string }

export type View = {
  workers: Worker[]
  now: number
  shown: string
  entries: Entry[]
}

declare module 'claude-code' {
  interface PluginState {
    hcf: { codexView: Shaped<View>; codexPick: string; codexOpened: boolean }
  }
}
