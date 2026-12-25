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

async function run(args: string, $: any, on: any, stdout = GROUPS, exitCode = 0, stderr = '', root = '/project') {
  const argvs: (readonly string[])[] = []
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: 'cur-session-1' }))
  on('session.root', () => ({ value: root }))
  on('process.run', (_: unknown, e: { argv: readonly string[] }) => {
    argvs.push(e.argv)
    return { value: { exitCode, stdout, stderr } }
  })
  on('ui.open', () => ({ value: { isPlaced: true } }))
  await $.session.start({ cwd: '/shell-cwd', surface: 'terminal', isInteractive: true })
  await $.command.run({ command: 'prompt-history-bar:prompt-history-bar', args })
  return argvs
}

test('default scopes the script to the current session and uses the session root', async ($, on) => {
  const argvs = await run('', $, on, GROUPS, 0, '', '/initial/project')
  const argv = argvs[0] ?? []
  expect(argv.includes('--full')).toBe(true)
  expect(argv.includes('/initial/project')).toBe(true)
  expect(argv.includes('.')).toBe(false)
  expect(argv.join(' ')).toContain('--session cur-session-1')
  expect(argv.join(' ')).toContain('--origin cur-session-1')
})

test('--full is the same as full', async ($, on) => {
  const argvs = await run('--full', $, on)
  expect((argvs[0] ?? []).includes('--session')).toBe(false)
  expect((argvs[0] ?? []).join(' ')).toContain('--origin cur-session-1')
})

test('full lists every session, grouped under dated headers', async ($, on) => {
  const argvs = await run('full', $, on)
  expect((argvs[0] ?? []).includes('--session')).toBe(false)
  expect((argvs[0] ?? []).join(' ')).toContain('--origin cur-session-1')

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /2026-12-01 18:23.*current session/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /2026-11-26 18:45.*old-sess/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /newest/ })).toBeTruthy()
  expect(await ui.find({ type: 'Text', text: /older/ })).toBeTruthy()
  // A hidden input is listed dimmed under its tag.
  expect(await ui.find({ type: 'Text', text: /\[bash\] !make deploy/ })).toBeTruthy()
  await ui.unmount()
})

test('does not register the legacy prompt-history command', async ($, on) => {
  const names: string[] = []
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  on('command.register', (_: unknown, e: { name: string }) => {
    names.push(e.name)
    return { value: { command: e.name } }
  })
  on('session.id', () => ({ value: 'cur-session-1' }))
  on('session.root', () => ({ value: '/project' }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  expect(names.includes('prompt-history')).toBe(false)
})

test('a failing script shows its error, not an empty pane', async ($, on) => {
  await run('', $, on, '', 1, 'boom')

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /boom/ })).toBeTruthy()
  await ui.unmount()
})

test('the skill command passes --install and --uninstall on to the skill', async ($: any, on: any) => {
  const argvs: (readonly string[])[] = []
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: 'cur-session-1' }))
  on('session.root', () => ({ value: '/project' }))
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

const STATUS = {
  plugin: 'prompt-history-bar',
  component: 'StatusLine',
  requestId: 'statusline',
  surface: 'terminal',
  props: {
    text: 'row-one\nrow-two',
    isManaged: false,
    isWorking: false,
    maxRows: 5,
    columns: 80,
  },
} as const

const HINT = {
  plugin: 'prompt-history-bar',
  component: 'PromptHint',
  requestId: 'hint',
  surface: 'terminal',
  props: {
    isDraft: false,
    isWorking: false,
    hint: 'auto mode on (shift+tab to cycle)',
  },
} as const

test('the mode-line toggle folds and unfolds the status line', async ($: any, on: any) => {
  // Stand in for the engine drawing the command's text and the hint line.
  on('ui.render', { component: 'StatusLine' }, (engine$: any, e: any) => {
    const { Text } = engine$.ui.resolve(e)
    return <Text>{e.props.text}</Text>
  })
  on('ui.render', { component: 'PromptHint' }, (engine$: any, e: any) => {
    const { Text } = engine$.ui.resolve(e)
    return <Text>{e.props.hint}</Text>
  })
  const status = await $.ui.mount(STATUS)
  const hint = await $.ui.mount(HINT)
  expect(!!(await status.find({ type: 'Text', text: /row-one/ }))).toBe(true)
  expect(!!(await hint.find({ type: 'Text', text: /auto mode on/ }))).toBe(true)
  expect(!!(await hint.find({ type: 'Text', text: ' · ' }))).toBe(true)
  expect(!!(await hint.find({ type: 'Button', text: 'prompt history bar [-]' }))).toBe(true)
  expect(((await hint.find({ type: 'Text', text: 'prompt history bar [-]' })) as any)?.props.color).toBe('#87afff')

  await hint.press({ key: 'fold' })
  expect(!!(await status.find({ type: 'Text', text: /row-one/ }))).toBe(false)
  expect(!!(await hint.find({ type: 'Button', text: 'prompt history bar [+]' }))).toBe(true)
  await hint.press({ key: 'fold' })
  expect(!!(await status.find({ type: 'Text', text: /row-one/ }))).toBe(true)
  expect(!!(await hint.find({ type: 'Button', text: 'prompt history bar [-]' }))).toBe(true)

  await status.unmount()
  await hint.unmount()
})

test('the mode line is untouched on surfaces without the status line', async ($: any, on: any) => {
  on('ui.render', { component: 'PromptHint' }, (engine$: any, e: any) => {
    const { Text } = engine$.ui.resolve(e)
    return <Text>{e.props.hint}</Text>
  })
  const hint = await $.ui.mount({ ...HINT, surface: 'desktop' })
  expect(!!(await hint.find({ type: 'Text', text: /auto mode on/ }))).toBe(true)
  expect(!!(await hint.find({ type: 'Button', key: 'fold' }))).toBe(false)
  await hint.unmount()
})

test('an empty hint draws the toggle without a separator', async ($: any, on: any) => {
  on('ui.render', { component: 'PromptHint' }, (engine$: any, e: any) => {
    const { Text } = engine$.ui.resolve(e)
    return <Text>{e.props.hint}</Text>
  })
  const hint = await $.ui.mount({ ...HINT, props: { ...HINT.props, hint: '' } })
  expect(!!(await hint.find({ type: 'Text', text: ' · ' }))).toBe(false)
  expect(!!(await hint.find({ type: 'Button', text: 'prompt history bar [-]' }))).toBe(true)
  await hint.unmount()
})
