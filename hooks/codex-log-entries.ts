// Pure helpers behind the Codex workers pane: no `$`, so tests call them directly.
import type { Entry, Worker } from '../types'

const MAX_TEXT = 1000
const OUTPUT_LINES = 6

type Item = {
  type?: string
  text?: string
  command?: string
  aggregated_output?: string
  exit_code?: number | null
  changes?: { path?: string; kind?: string }[]
}
type Line = { type?: string; message?: string; error?: { message?: string }; item?: Item }

// The lines codex-status.sh prints. A line of any other shape is dropped.
export const readWorkers = (text: string): Worker[] =>
  text
    .split('\n')
    .map(line => line.split('\t'))
    .filter(cells => cells.length === 8)
    .map(([state, plan, task, done, total, started, ended, log]) => ({
      state: state!,
      plan: plan!,
      task: task!,
      done: Number(done),
      total: Number(total),
      started: Number(started),
      ended: Number(ended),
      log: log!,
    }))

// Codex runs everything through a login shell; the command inside is what matters.
export const bareCommand = (command: string): string => {
  const inner = /^\S*sh -lc ([\s\S]*)$/.exec(command)?.[1] ?? command

  return (/^(['"])([\s\S]*)\1$/.exec(inner)?.[2] ?? inner).split('\n')[0]!
}

const cut = (text: string): string =>
  text.length > MAX_TEXT ? `${text.slice(0, MAX_TEXT)}…` : text

const entriesOf = (line: Line): Entry[] => {
  if (line.type === 'turn.failed' || line.type === 'error') {
    return [{ kind: 'error', text: cut(line.error?.message ?? line.message ?? 'Codex stopped') }]
  }

  const item = line.item
  if (item === undefined) {
    return []
  }
  if (item.type === 'command_execution' && typeof item.command === 'string') {
    const command = cut(bareCommand(item.command))
    if (line.type === 'item.started') {
      return [{ kind: 'command', text: `… ${command}` }]
    }
    const isFailed = item.exit_code !== 0
    const output = (item.aggregated_output ?? '').split('\n').filter(text => text.trim() !== '')

    return [
      { kind: isFailed ? 'failed' : 'command', text: isFailed ? `✗ ${command} (exit ${item.exit_code})` : `✓ ${command}` },
      ...output.slice(-OUTPUT_LINES).map((text): Entry => ({ kind: 'output', text: cut(text) })),
    ]
  }
  if (line.type !== 'item.completed') {
    return []
  }
  if (item.type === 'agent_message' && typeof item.text === 'string') {
    return [{ kind: 'reply', text: cut(item.text) }]
  }
  if (item.type === 'file_change') {
    return (item.changes ?? []).map(change => ({ kind: 'file', text: `${change.kind ?? 'change'} ${change.path ?? ''}` }))
  }

  return []
}

// A command appears once: as it starts, then replaced by how it ended.
export const readEntries = (log: string): Entry[] => {
  const groups: { key: string; entries: Entry[] }[] = []
  for (const [index, text] of log.split('\n').entries()) {
    let line: (Line & { item?: Item & { id?: string } }) | null
    try {
      line = JSON.parse(text)
    } catch {
      continue // cut short by `tail`, or still being written
    }
    const entries = line === null ? [] : entriesOf(line)
    if (entries.length === 0) {
      continue
    }
    const key = line?.item?.id ?? `line-${index}`
    const running = groups.findIndex(group => group.key === key)
    if (running >= 0) {
      groups.splice(running, 1)
    }
    groups.push({ key, entries })
  }

  return groups.flatMap(group => group.entries)
}

export const elapsed = (seconds: number): string => {
  const whole = Math.max(0, Math.round(seconds))

  return whole < 60 ? `${whole}s` : whole < 3600 ? `${Math.floor(whole / 60)}m` : `${Math.floor(whole / 3600)}h ${Math.floor((whole % 3600) / 60)}m`
}

const MARKS: Record<string, string> = { running: '●', finished: '◐', completed: '✓', blocked: '✗', stopped: '■' }

export const workerLine = (worker: Worker, now: number): string => {
  const end = worker.state === 'running' ? now : worker.ended
  const time = worker.started > 0 ? `  ${elapsed(end - worker.started)}` : ''
  const state = worker.state === 'pending' ? 'waiting' : worker.state

  return `${MARKS[worker.state] ?? '○'} ${worker.task}  ${worker.done}/${worker.total}${time}  ${state}`
}

export const summary = (workers: readonly Worker[]): string => {
  const running = workers.filter(worker => worker.state === 'running')
  const waiting = workers.filter(worker => worker.state === 'pending').length
  const names = running.map(worker => `${worker.task} ${worker.done}/${worker.total}`).join(' · ')

  return `Codex: ${running.length} running${waiting > 0 ? `, ${waiting} waiting` : ''} · ${names}`
}

// Replies and errors wrap in the pane; everything else is cut to one row.
export const isWrapped = (entry: Entry): boolean => entry.kind === 'reply' || entry.kind === 'error'

// The last entries that fit, so the newest line is always on screen. A reply
// too long to fit whole keeps its last lines.
export const newest = (entries: readonly Entry[], rows: number, columns: number): Entry[] => {
  const kept: Entry[] = []
  let left = rows
  for (const entry of [...entries].reverse()) {
    const lines = isWrapped(entry) ? entry.text.split('\n') : [entry.text]
    const fitting: string[] = []
    for (const line of lines.reverse()) {
      const height = isWrapped(entry) ? Math.max(1, Math.ceil(line.length / Math.max(1, columns))) : 1
      if (height > left) {
        left = 0
        break
      }
      left -= height
      fitting.unshift(line)
    }
    if (fitting.length > 0) {
      kept.unshift({ ...entry, text: fitting.join('\n') })
    }
    if (left === 0) {
      break
    }
  }

  return kept
}
