import { expect, mock, test } from 'claude-code/testing'

function captureState(on: any) {
  const state: Record<string, any> = {}
  on('state.set', (_: any, e: any, next: any) => {
    if (e && e.plugin === 'agent-delegate') state[e.key] = e.value
    return next(e)
  })
  return state
}

test('a session delegation row is appended once, ticks, and finishes from the ledger', async ($, on) => {
  const now = 1_700_000_000_000
  const clock = mock.clock(on, { now })
  mock.env(on, { HOME: '/home/test' })
  const session = mock.session(on)
  const state = captureState(on)
  on('session.id', () => ({ value: 'sess-1' }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))

  const files: Record<string, string> = {}
  let running: unknown[] = []
  let ledger = ''
  on('process.run', ((_: any, e: any) => {
    const pid = Number(e.argv[e.argv.length - 1])
    return { value: { exitCode: pid === 101 ? 0 : 1, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  }) as any)
  on('fs.list', (() => ({ value: running })) as any)
  on('fs.read', ((_: any, e: any) => {
    const path = String(e.path)
    if (path.endsWith('/runs.jsonl')) {
      const opt = e.options ?? {}
      if (typeof opt.offset === 'number') {
        const end = typeof opt.length === 'number' ? opt.offset + opt.length : ledger.length
        return { value: ledger.slice(opt.offset, end) }
      }
      return { value: ledger }
    }
    return { value: files[path] ?? '' }
  }) as any)
  on('fs.stat', ((_: any, e: any) => {
    const path = String(e.path)
    const size = path.endsWith('/runs.jsonl') ? ledger.length : 1
    return { value: { size, mtimeMs: now, kind: 'file', isLink: false } }
  }) as any)

  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await clock.advance(1000)
  expect(session.appended().length).toBe(0)

  const run = {
    run_id: 'qoder-101',
    pid: 101,
    agent: 'qoder',
    label: 'demo-task',
    cwd: '/project',
    model: 'DeepSeek-Flash',
    effort: 'high',
    permission_mode: 'accept_edits',
    started_ts: '2026-12-27T10:00:00Z',
    started_epoch: now / 1000,
    heartbeat_ts: '2026-12-27T10:00:00Z',
    heartbeat_epoch: now / 1000,
    heartbeat_interval_s: 5,
    caller_session: 'sess-1',
    state_dir: '/state',
  }
  const other = { ...run, run_id: 'doubao-202', agent: 'doubao', caller_session: 'someone-else', pid: 202 }
  files['/home/test/.claude/agent-delegate/running/qoder-101.json'] = JSON.stringify(run)
  files['/home/test/.claude/agent-delegate/running/doubao-202.json'] = JSON.stringify(other)
  running = [
    { name: 'qoder-101.json', kind: 'file', size: 1, mtimeMs: now, isLink: false },
    { name: 'doubao-202.json', kind: 'file', size: 1, mtimeMs: now, isLink: false },
  ]

  await clock.advance(1000)
  expect(session.appended().length).toBe(1)
  const row = session.appended()[0]!
  expect(row.message.name).toBe('agent-delegate.delegation')
  expect(row.message.data).toMatchObject({ run_id: 'qoder-101', agent: 'qoder', label: 'demo-task' })
  expect(String(row.message.content[0]?.text ?? '')).toContain('Delegated demo-task to qoder')
  expect(state.runs['qoder-101'].status).toBe('running')
  expect(state.tick).toBe(now / 1000 + 2)

  await clock.advance(5000)
  expect(session.appended().length).toBe(1)
  expect(state.tick).toBe(now / 1000 + 7)

  run.model = 'openrouter/z-ai/glm-5.3:free'
  files['/home/test/.claude/agent-delegate/running/qoder-101.json'] = JSON.stringify(run)
  await clock.advance(1000)
  expect(state.runs['qoder-101'].model).toBe('openrouter/z-ai/glm-5.3:free')

  running = []
  const big = 'x'.repeat(300 * 1024)
  ledger = '{"run_id":"qoder-101","model":"openrouter/z-ai/glm-5.3:free","duration_ms":62000,"ok":true,"credits_run":2.5,"usage_source":"reported"}\n' +
    '{"run_id":"other-1","ok":true,"result":' + JSON.stringify(big) + '}\n'
  await clock.advance(1000)
  const done = state.runs['qoder-101']
  expect(done.status).toBe('done')
  expect(done.ok).toBe(true)
  expect(done.duration_ms).toBe(62000)
  expect(done.credits_run).toBe(2.5)
  expect(done.model).toBe('openrouter/z-ai/glm-5.3:free')
})

test('a stale run without a ledger record ends instead of spinning forever', async ($, on) => {
  const now = 1_700_000_000_000
  const clock = mock.clock(on, { now })
  mock.env(on, { HOME: '/home/test' })
  mock.session(on)
  const state = captureState(on)
  on('session.id', () => ({ value: 'sess-1' }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))

  const run = {
    run_id: 'qoder-303',
    pid: 303,
    agent: 'qoder',
    label: 'stuck',
    started_ts: '2026-12-27T10:00:00Z',
    started_epoch: now / 1000,
    heartbeat_ts: '2026-12-27T10:00:00Z',
    heartbeat_epoch: now / 1000,
    heartbeat_interval_s: 1,
    caller_session: 'sess-1',
    state_dir: '/state',
  }
  let alive = true
  on('process.run', ((_: any, e: any) => {
    const pid = Number(e.argv[e.argv.length - 1])
    return { value: { exitCode: alive && pid === 303 ? 0 : 1, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  }) as any)
  on('fs.list', (() => ({ value: [{ name: 'qoder-303.json', kind: 'file', size: 1, mtimeMs: now, isLink: false }] })) as any)
  on('fs.read', ((_: any, e: any) => ({ value: String(e.path).endsWith('.json') ? JSON.stringify(run) : '' })) as any)
  on('fs.stat', (() => ({ value: { size: 0, mtimeMs: now, kind: 'file', isLink: false } })) as any)

  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await clock.advance(1000)
  let view = state.runs['qoder-303']
  expect(view.status).toBe('running')

  await clock.advance(16000)
  // Heartbeat is stale but the process is still alive: keep showing it as running.
  expect(state.runs['qoder-303'].status).toBe('running')

  alive = false
  await clock.advance(1000)
  view = state.runs['qoder-303']
  expect(view.status).toBe('done')
  expect(view.ok).toBe(null)
  expect(view.duration_ms).toBe(0)
})

test('state override keeps live records in the canonical running dir', async ($, on) => {
  const now = 1_700_000_000_000
  const clock = mock.clock(on, { now })
  mock.env(on, { HOME: '/home/test', AGENT_DELEGATE_STATE_DIR: '/tmp/override-state' })
  const session = mock.session(on)
  const state = captureState(on)
  on('session.id', () => ({ value: 'sess-1' }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))

  const run = {
    run_id: 'qoder-404',
    pid: 404,
    agent: 'qoder',
    label: 'override',
    started_ts: '2026-12-27T10:00:00Z',
    started_epoch: now / 1000,
    heartbeat_ts: '2026-12-27T10:00:00Z',
    heartbeat_epoch: now / 1000,
    heartbeat_interval_s: 5,
    caller_session: 'sess-1',
    state_dir: '/tmp/override-state',
  }
  let running: unknown[] = [{ name: 'qoder-404.json', kind: 'file', size: 1, mtimeMs: now, isLink: false }]
  let ledger = ''
  const listCalls: string[] = []
  on('process.run', (() => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } })) as any)
  on('fs.list', ((...args: any[]) => {
    listCalls.push(JSON.stringify(args))
    return { value: running }
  }) as any)
  on('fs.read', ((_: any, e: any) => {
    const path = String(e.path)
    if (path.endsWith('/qoder-404.json')) return { value: JSON.stringify(run) }
    if (path.endsWith('/runs.jsonl')) {
      const opt = e.options ?? {}
      if (typeof opt.offset === 'number') {
        const end = typeof opt.length === 'number' ? opt.offset + opt.length : ledger.length
        return { value: ledger.slice(opt.offset, end) }
      }
      return { value: ledger }
    }
    return { value: '' }
  }) as any)
  on('fs.stat', ((_: any, e: any) => {
    const path = String(e.path)
    const size = path.endsWith('/runs.jsonl') ? ledger.length : 1
    return { value: { size, mtimeMs: now, kind: 'file', isLink: false } }
  }) as any)

  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await clock.advance(1000)
  expect(listCalls.some(c => c.includes('/home/test/.claude/agent-delegate/running'))).toBe(true)
  expect(listCalls.some(c => c.includes('/tmp/override-state/running'))).toBe(false)
  expect(session.appended().length).toBe(1)
  expect(state.runs['qoder-404'].status).toBe('running')

  running = []
  ledger = '{"run_id":"qoder-404","duration_ms":900,"ok":true,"credits_run":0}\n'
  await clock.advance(1000)
  expect(state.runs['qoder-404'].status).toBe('done')
  expect(state.runs['qoder-404'].credits_run).toBe(0)
})

test('a kill -0 permission error counts as a live process', async ($, on) => {
  const now = 1_700_000_000_000
  const clock = mock.clock(on, { now })
  mock.env(on, { HOME: '/home/test' })
  const session = mock.session(on)
  const state = captureState(on)
  on('session.id', () => ({ value: 'sess-1' }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))

  const run = {
    run_id: 'qoder-505',
    pid: 505,
    agent: 'qoder',
    label: 'eperm',
    started_ts: '2026-12-27T10:00:00Z',
    started_epoch: now / 1000,
    heartbeat_ts: '2026-12-27T10:00:00Z',
    heartbeat_epoch: now / 1000,
    heartbeat_interval_s: 1,
    caller_session: 'sess-1',
    state_dir: '/state',
  }
  on('process.run', (() => ({
    value: {
      exitCode: 1,
      stdout: '',
      stderr: 'kill: 505: Operation not permitted',
      isStdoutTruncated: false,
      isStderrTruncated: false,
    },
  })) as any)
  on('fs.list', (() => ({ value: [{ name: 'qoder-505.json', kind: 'file', size: 1, mtimeMs: now, isLink: false }] })) as any)
  on('fs.read', ((_: any, e: any) => ({ value: String(e.path).endsWith('.json') ? JSON.stringify(run) : '' })) as any)
  on('fs.stat', (() => ({ value: { size: 0, mtimeMs: now, kind: 'file', isLink: false } })) as any)

  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await clock.advance(1000)
  expect(session.appended().length).toBe(1)
  expect(state.runs['qoder-505'].status).toBe('running')
  await clock.advance(16000)
  expect(state.runs['qoder-505'].status).toBe('running')
})
