// The Codex workers view: a row above the prompt and a pane beside the chat.
//
// Codex workers are background shell commands, so Claude Code cannot list them
// as agents. This reads what codex-worker.sh already writes to disk and costs
// no tokens. It is display only: nothing here starts, stops or judges a worker.
import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Entry, View, Worker } from '../types'
import { isWrapped, newest, readEntries, readWorkers, summary, workerLine } from './codex-log-entries'

const PANE = 'codex-workers'
const TITLE = 'Codex workers'
const POLL_MS = 2000
// How long to keep looking with nothing running: a worker needs a moment to
// start, and between two tasks the orchestrator takes a turn.
const IDLE_POLLS = 60
const LOG_LINES = '60'
const MAX_ENTRIES = 80

const EMPTY: View = { workers: [], now: 0, shown: '', entries: [] }
const view = atom({ plugin: 'hcf', key: 'codexView' } as const, EMPTY, { shape: 'view-1' })
const pick = atom({ plugin: 'hcf', key: 'codexPick' } as const, '')
const isOpened = atom({ plugin: 'hcf', key: 'codexOpened' } as const, false)

const COLORS: Partial<Record<Entry['kind'], string>> = { failed: 'error', error: 'error', file: 'success' }

const isRunning = (worker: Worker): boolean => worker.state === 'running'

const idOf = (worker: Worker): string => `${worker.plan}/${worker.task}`

// Module variables start over at a reload; `session.start` runs again then too.
let stop: (() => void) | undefined
let idle = 0
let isBusy = false
let lastRead = ''

const refresh = async ($: EngineInterface): Promise<Worker[]> => {
  const cwd = await $.session.root()
  const status = await $.process.run([`${$.plugin.root}/hooks/codex-status.sh`], {
    cwd,
    env: { CLAUDE_PROJECT_DIR: cwd },
  })
  const workers = readWorkers(status.stdout)
  const picked = await read($, pick)
  const worker =
    workers.find(one => idOf(one) === picked) ?? workers.find(isRunning) ?? workers.find(one => one.log !== '')
  const before = await read($, view)
  const now = Math.round((await $.clock.now()) / 1000)
  let entries: Entry[] = []
  if (worker !== undefined && worker.log !== '') {
    // Codex can log megabytes in one line, so read only when something changed.
    // Times are whole seconds: a log touched just now may change again unseen.
    const stamp = `${worker.log}:${worker.ended}`
    if (stamp === lastRead && now - worker.ended > 2) {
      entries = before.entries
    } else {
      const log = await $.process.run(['tail', '-n', LOG_LINES, worker.log])
      entries = readEntries(log.stdout).slice(-MAX_ENTRIES)
      lastRead = stamp
    }
  }
  await update($, view, () => ({ workers, now, shown: worker === undefined ? '' : idOf(worker), entries }))

  if (workers.length === 0 && before.workers.length > 0) {
    // The run is over. An unfinished plan is still listed, so its pane stays.
    await update($, isOpened, () => false)
    await $.ui.close({ id: PANE })
  } else if (workers.some(isRunning) && !(await read($, isOpened))) {
    // Once per run: a pane the person closes stays closed until the next one.
    await update($, isOpened, () => true)
    await $.ui.open({ id: PANE, title: TITLE })
  }

  return workers
}

const poll = async ($: EngineInterface): Promise<void> => {
  if (isBusy) {
    return
  }
  isBusy = true
  try {
    const workers = await refresh($)
    idle = workers.some(isRunning) ? 0 : idle + 1
  } catch {
    idle += 1 // a display must never disturb the session
  } finally {
    isBusy = false
  }
  if (idle > IDLE_POLLS) {
    stop?.()
    stop = undefined
  }
}

const watch = ($: EngineInterface): void => {
  idle = 0
  if (stop === undefined) {
    const timer = $.clock.every(POLL_MS, () => void poll($))
    stop = () => timer.cancel()
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    if (e.isInteractive) {
      await $.command.register({ name: 'codex-workers', description: 'Show the Codex workers of this project in a pane' })
      // Workers may already be running: a resumed session, or a reload.
      await poll($)
      if ((await read($, view)).workers.some(isRunning)) {
        watch($)
      }
    }

    return next(e)
  })

  on('tool.call', { tool: 'Bash' }, ($, e, next) => {
    if (String(e.command).includes('codex-worker.sh')) {
      watch($)
    }

    return next(e)
  }).catch(($, e, next) => next(e))

  // The watch may have stopped by the time the final tests and commit are done.
  on('turn.complete', async ($, e, next) => {
    if ((await read($, view)).workers.length > 0) {
      await poll($)
    }

    return next(e)
  })

  on('command.run', { command: 'codex-workers' }, async $ => {
    await poll($)
    if ((await read($, view)).workers.length === 0) {
      return { text: 'No Codex workers are running.' }
    }
    watch($)
    await $.ui.open({ id: PANE, title: TITLE })

    return { text: 'Codex workers pane opened.' }
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const { workers } = await read($, view)
    if (e.props.hasSurvey || !workers.some(isRunning)) {
      return next(e)
    }
    const { Box, Button, Text } = $.ui.resolve(e)

    return (
      <Box gap="sm">
        <Text dimColor wrap="truncate-end">
          {summary(workers)}
        </Text>
        <Button key="view" label="View" onPress={() => void $.ui.open({ id: PANE, title: TITLE })} />
      </Box>
    )
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Button, Text } = $.ui.resolve(e)
    const { workers, now, shown, entries } = await read($, view)
    if (workers.length === 0) {
      return <Text dimColor>No Codex workers are running.</Text>
    }
    const room = Math.max(3, e.props.scroll.bodyRows - workers.length - 2)

    return (
      <Box flexDirection="column">
        {workers.map(worker => (
          <Button
            key={idOf(worker)}
            plain
            dimColor={idOf(worker) !== shown}
            label={workerLine(worker, now)}
            onPress={async () => {
              await update($, pick, () => idOf(worker))
              await poll($)
            }}
          />
        ))}
        <Text dimColor>{shown}</Text>
        {entries.length === 0 && <Text dimColor>No output yet.</Text>}
        {newest(entries, room, e.props.bodyColumns).map(entry => (
          <Text
            color={COLORS[entry.kind]}
            dimColor={entry.kind === 'output' || entry.kind === 'command'}
            wrap={isWrapped(entry) ? 'wrap' : 'truncate-end'}
          >
            {entry.kind === 'output' ? `  ${entry.text}` : entry.text}
          </Text>
        ))}
      </Box>
    )
  })
}
