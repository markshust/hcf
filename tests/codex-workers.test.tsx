import { expect, mock, test } from 'claude-code/testing'

import { bareCommand, elapsed, newest, readEntries, readWorkers } from '../hooks/codex-log-entries'

const PANE = {
  plugin: 'hcf',
  component: 'Pane',
  requestId: 'codex-workers',
  props: {
    title: 'Codex workers',
    isFocused: false,
    bodyColumns: 80,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 30 },
    view: {},
  },
} as const

const BAND = {
  plugin: 'hcf',
  component: 'AbovePrompt',
  props: { hasSurvey: false, isCollapsed: false, isWorking: false, maxRows: 10, bodyColumns: 100, scroll: { offset: 0, bodyRows: 10 }, view: {} },
} as const

const RUNNING =
  'running\tdemo\t001-first\t2\t5\t1000\t1060\t/p/001-first.1.jsonl\n' +
  'pending\tdemo\t002-second\t0\t3\t0\t0\t\n'

const line = (value: unknown): string => JSON.stringify(value)
const LOG = [
  '"cut short by tail"}',
  line({ type: 'item.completed', item: { id: 'a', type: 'agent_message', text: 'Writing the first test' } }),
  line({ type: 'item.started', item: { id: 'b', type: 'command_execution', command: "/bin/zsh -lc 'run-tests'" } }),
  line({ type: 'item.completed', item: { id: 'b', type: 'command_execution', command: "/bin/zsh -lc 'run-tests'", aggregated_output: '1 failed\n', exit_code: 1 } }),
].join('\n')

// Stands for the engine beneath the mod. `state.status` is what the status script prints.
const engine = (on: any, state: { status: string; opened: number; tails: number; closed?: number }): void => {
  on('session.start', (_: unknown, e: any) => ({ cwd: e.cwd }))
  on('session.root', () => ({ value: '/p' }))
  on('command.register', () => ({ value: { command: 'codex-workers' } }))
  on('tool.call', () => ({ result: {} }))
  on('ui.open', () => {
    state.opened += 1
    return { value: { isPlaced: true } }
  })
  on('ui.close', () => {
    state.closed = (state.closed ?? 0) + 1
    return { value: undefined }
  })
  on('turn.complete', () => ({ text: 'Done' }))
  on('process.run', (_: unknown, e: any) => {
    const isTail = e.argv[0] === 'tail'
    if (isTail) state.tails += 1
    return { value: { exitCode: 0, stdout: isTail ? LOG : state.status, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
}

const start = { cwd: '/p', surface: 'terminal', isInteractive: true } as const

test('the pane lists each worker and shows what the running one is doing', async ($, on) => {
  const state = { status: RUNNING, opened: 0, tails: 0 }
  engine(on, state)
  mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)

  for (const surface of ['terminal', 'desktop', 'vscode', 'mobile'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect((await ui.find({ key: 'demo/001-first' }))?.props.label).toBe('● 001-first  2/5  2m  running')
    expect((await ui.find({ key: 'demo/002-second' }))?.props.label).toBe('○ 002-second  0/3  waiting')
    expect(await ui.find({ type: 'Text', text: /Writing the first test/ })).toBeDefined()
    expect((await ui.find({ type: 'Text', text: /run-tests/ }))?.text).toBe('✗ run-tests (exit 1)')
    await ui.unmount()
  }
})

test('the row above the prompt sums up the run, and is absent without one', async ($, on) => {
  const state = { status: RUNNING, opened: 0, tails: 0 }
  engine(on, state)
  on('ui.render', ($: any, e: any) => {
    const { Text } = $.ui.resolve(e)
    return <Text>engine</Text>
  })
  mock.clock(on, { now: 1_120_000 })

  const before = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await before.find({ type: 'Text', text: /Codex/ })).toBeUndefined()
  await before.unmount()

  await $.session.start(start)
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /Codex/ }))?.text).toBe('Codex: 1 running, 1 waiting · 001-first 2/5')
  await ui.press({ key: 'view' })
  expect(state.opened).toBe(2)
  await ui.unmount()
})

test('launching a worker starts the watch and opens the pane once', async ($, on) => {
  const state = { status: '', opened: 0, tails: 0 }
  engine(on, state)
  const clock = mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)
  await clock.advance(10_000)
  expect(state.opened).toBe(0)

  state.status = RUNNING
  await $.tool.call({ tool: 'Bash', command: '"/x/hooks/codex-worker.sh" "/p/001-first.md"' })
  await clock.advance(10_000)
  expect(state.opened).toBe(1)
})

test('an unchanged log is not read again', async ($, on) => {
  const state = { status: RUNNING, opened: 0, tails: 0 }
  engine(on, state)
  const clock = mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)
  await clock.advance(10_000)
  expect(state.tails).toBe(1)
})

test('a session with no Codex workers draws an empty pane', async ($, on) => {
  engine(on, { status: '', opened: 0, tails: 0 })
  mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text' }))?.text).toBe('No Codex workers are running.')
  await ui.unmount()
})

test('log lines become entries, and a command appears once', () => {
  expect(readEntries(LOG)).toEqual([
    { kind: 'reply', text: 'Writing the first test' },
    { kind: 'failed', text: '✗ run-tests (exit 1)' },
    { kind: 'output', text: '1 failed' },
  ])
  expect(readEntries(line({ type: 'turn.failed', error: { message: 'limit hit' } }))).toEqual([{ kind: 'error', text: 'limit hit' }])
  expect(readEntries('null\n42\n{"type":"item.completed"}')).toEqual([])
})

test('helpers read status lines, shell wrappers and times', () => {
  expect(readWorkers('garbage\n')).toEqual([])
  expect(readWorkers(RUNNING)).toHaveLength(2)
  expect(bareCommand('/bin/zsh -lc "ls -la"')).toBe('ls -la')
  expect(bareCommand('git status')).toBe('git status')
  expect(elapsed(59)).toBe('59s')
  expect(elapsed(3725)).toBe('1h 2m')
})

test('the newest entries are kept, counting the rows a wrapped reply takes', () => {
  const reply = { kind: 'reply', text: 'x'.repeat(25) } as const // 3 rows of 10
  const short = { kind: 'output', text: 'y'.repeat(25) } as const // cut to 1 row
  expect(newest([short, reply, short], 4, 10)).toEqual([reply, short])
  expect(newest([short, reply, short], 5, 10)).toEqual([short, reply, short])
  expect(newest([short, { kind: 'reply', text: 'a\nb\nc' }], 2, 10)).toEqual([{ kind: 'reply', text: 'b\nc' }])
})

test('pressing a worker shows that worker', async ($, on) => {
  const state = { status: RUNNING.replace('pending\tdemo\t002-second\t0\t3\t0\t0\t', 'completed\tdemo\t002-second\t3\t3\t1000\t1030\t/p/002-second.1.jsonl'), opened: 0, tails: 0 }
  engine(on, state)
  mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: 'demo/001-first' })).toBeDefined()
  await ui.press({ key: 'demo/002-second' })
  expect(await ui.find({ type: 'Text', text: 'demo/002-second' })).toBeDefined()
  await ui.unmount()
})

const LAUNCH = { tool: 'Bash', command: '"/x/hooks/codex-worker.sh" "/p/001-first.md"' } as const
const BETWEEN = RUNNING.replace('running', 'completed')

test('the pane closes when the run finishes, and opens again for the next one', async ($, on) => {
  const state = { status: RUNNING, opened: 0, tails: 0, closed: 0 }
  engine(on, state)
  const clock = mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)
  expect(state.opened).toBe(1)

  state.status = BETWEEN // nothing running, but the plan has a task left
  await clock.advance(10_000)
  expect(state.closed).toBe(0)

  state.status = ''
  await clock.advance(10_000)
  expect(state.closed).toBe(1)

  state.status = RUNNING
  await $.tool.call(LAUNCH)
  await clock.advance(4_000)
  expect(state.opened).toBe(2)
})

test('a run that finishes long after its last worker still closes the pane', async ($, on) => {
  const state = { status: RUNNING, opened: 0, tails: 0, closed: 0 }
  engine(on, state)
  const clock = mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)
  state.status = BETWEEN
  await clock.advance(300_000) // the watch has given up by now
  state.status = ''
  await clock.advance(10_000)
  expect(state.closed).toBe(0)
  await $.turn.complete({ answer: 'Done', reason: 'answer' } as any)
  expect(state.closed).toBe(1)
})

test('the command answers in words when there is nothing to show', async ($, on) => {
  const state = { status: '', opened: 0, tails: 0 }
  engine(on, state)
  mock.clock(on, { now: 1_120_000 })
  await $.session.start(start)
  expect((await $.command.run({ command: 'codex-workers', args: '' } as any)).text).toBe('No Codex workers are running.')
  expect(state.opened).toBe(0)
  state.status = RUNNING
  await $.command.run({ command: 'codex-workers', args: '' } as any)
  expect(state.opened).toBeGreaterThan(0)
})
