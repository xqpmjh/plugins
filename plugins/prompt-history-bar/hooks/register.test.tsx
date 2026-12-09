import { expect, test } from 'claude-code/testing'

const PANE = {
  plugin: 'prompt-history-bar',
  component: 'Pane',
  requestId: 'prompt-history',
  props: {
    title: 'Prompt history',
    isFocused: true,
    bodyColumns: 80,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 20 },
    view: {},
  },
} as const

const GROUPS = JSON.stringify([
  { session: 'cur-session-1', start: '2026-12-01 18:23', rows: [['newest', '1m', ''], ['!make deploy', '2m', 'bash']] },
  { session: 'old-session-2', start: '2026-11-26 18:45', rows: [['older', '5d', '']] },
])

async function run(args: string, $: any, on: any, stdout = GROUPS, exitCode = 0, stderr = '') {
  const argvs: (readonly string[])[] = []
  on('command.register', () => ({ value: { command: 'prompt-history' } }))
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: 'cur-session-1' }))
  on('process.run', (_: unknown, e: { argv: readonly string[] }) => {
    argvs.push(e.argv)
    return { value: { exitCode, stdout, stderr } }
  })
  on('ui.open', () => ({ value: { isPlaced: true } }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await $.command.run({ command: 'prompt-history', args })
  return argvs
}

test('default scopes the script to the current session', async ($, on) => {
  const argvs = await run('', $, on)
  const argv = argvs[0] ?? []
  expect(argv.includes('--full')).toBe(true)
  expect(argv.join(' ')).toContain('--session cur-session-1')
})

test('--full is the same as full', async ($, on) => {
  const argvs = await run('--full', $, on)
  expect((argvs[0] ?? []).includes('--session')).toBe(false)
})

test('full lists every session, grouped under dated headers', async ($, on) => {
  const argvs = await run('full', $, on)
  expect((argvs[0] ?? []).includes('--session')).toBe(false)

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /2026-12-01 18:23.*current session/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /2026-11-26 18:45.*old-sess/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /newest/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /older/ })).toBeTruthy()
  // A hidden input is listed dimmed under its tag.
  expect(await ui.find({ type: 'Text', text: /\[bash\] !make deploy/ })).toBeTruthy()
  await ui.unmount()
})

test('the command declares its argument hint', async ($, on) => {
  const specs: { name: string; argumentHint?: string }[] = []
  on('command.register', (_: unknown, e: { name: string; argumentHint?: string }) => {
    specs.push(e)
    return { value: { command: e.name } }
  })
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  expect(specs[0]?.argumentHint).toBe('[full]')
})

test('a failing script shows its error, not an empty pane', async ($, on) => {
  await run('', $, on, '', 1, 'boom')

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /boom/ })).toBeTruthy()
  await ui.unmount()
})

test('the skill command with no argument opens the pane', async ($: any, on: any) => {
  const argvs: (readonly string[])[] = []
  on('command.register', () => ({ value: { command: 'prompt-history' } }))
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: 'cur-session-1' }))
  on('process.run', (_: unknown, e: { argv: readonly string[] }) => {
    argvs.push(e.argv)
    return { value: { exitCode: 0, stdout: GROUPS, stderr: '' } }
  })
  on('ui.open', () => ({ value: { isPlaced: true } }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await $.command.run({ command: 'prompt-history-bar:prompt-history-bar', args: '' } as any)
  expect(argvs.length).toBe(1)
  expect((argvs[0] ?? []).join(' ')).toContain('--session cur-session-1')
})

test('the skill command passes --install and --uninstall on to the skill', async ($: any, on: any) => {
  const argvs: (readonly string[])[] = []
  on('command.register', () => ({ value: { command: 'prompt-history' } }))
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  on('process.run', (_: unknown, e: { argv: readonly string[] }) => {
    argvs.push(e.argv)
    return { value: { exitCode: 0, stdout: GROUPS, stderr: '' } }
  })
  const reached: string[] = []
  on('command.run', (_: unknown, e: { args: string }) => {
    reached.push(e.args)
    return { text: 'skill' }
  })
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  for (const args of ['--install', '--uninstall']) {
    await $.command.run({ command: 'prompt-history-bar:prompt-history-bar', args } as any)
  }
  expect(argvs.length).toBe(0)
  expect(reached).toEqual(['--install', '--uninstall'])
})
