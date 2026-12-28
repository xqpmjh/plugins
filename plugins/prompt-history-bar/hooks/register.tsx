import { atom, read, update } from 'claude-code'
import type { Register } from 'claude-code'

const PANE = 'prompt-history'
const SCRIPT = 'skills/prompt-history-bar/scripts/history_bar.py'
const LIMIT = 200
const SKILL_COMMAND = 'prompt-history-bar:prompt-history-bar'
const FULL_ARGS = new Set(['full', 'all', '--full'])

type Row = readonly [string, string, string]
type Group = { session: string; start: string; rows: Row[] }
type View = { isFull: boolean; current: string; groups: Group[]; error: string }

const WORDS = {
  en: { current: 'current session', session: 'session', count: 'prompts' },
  zh: { current: '当前会话', session: '会话', count: '条' },
} as const

// Why the status line hides an input; the pane lists it dimmed with this tag.
const TAGS = {
  en: {
    cancelled: 'cancelled', bash: 'bash', shell: 'shell', output: 'pasted output',
    ui: 'ui command', image: 'image only', paste: 'paste only',
  },
  zh: {
    cancelled: '已取消', bash: 'bash', shell: 'shell', output: '粘贴输出',
    ui: 'UI 命令', image: '仅图片', paste: '仅粘贴',
  },
} as const
type Tag = keyof (typeof TAGS)['en']

// Change the tag when View's fields change: it declines what an earlier
// version stored, which outlives a reload.
const view = atom(
  { plugin: 'prompt-history-bar', key: 'view' } as const,
  { isFull: false, current: '', groups: [], error: '' },
  { shape: 'view-2' },
)

const folded = atom({ plugin: 'prompt-history-bar', key: 'folded' } as const, false)

async function showPane($: any, isFull: boolean, lang: string, paste: unknown) {
  const current = await $.session.id()
  const project = await $.session.root()

  const argv = ['python3', `${$.plugin.root}/${SCRIPT}`, '--full', project, String(LIMIT),
    '--origin', current]
  if (!isFull) argv.push('--session', current)
  const env: Record<string, string> = { CLAUDE_HISTORY_LANG: lang }
  if (paste) env.CLAUDE_HISTORY_PASTE = '1'

  const ran = await $.process.run(argv, { env, timeoutMs: 15000 })
  let next: View
  try {
    if (ran.exitCode !== 0) throw new Error(ran.stderr.trim() || `exit ${ran.exitCode}`)
    next = { isFull, current, groups: JSON.parse(ran.stdout) as Group[], error: '' }
  } catch (err) {
    const error = String(err instanceof Error ? err.message : err)
    next = { isFull, current, groups: [], error }
  }
  await update($, view, () => next)

  const opened = await $.ui.open({
    id: PANE,
    title: isFull ? 'Prompt history (all sessions)' : 'Prompt history',
    focus: true,
    closeOnEscape: true,
  })

  return {
    text: opened.isPlaced ? undefined : 'Prompt history pane could not be placed.',
    isTextDisplayOnly: true as const,
  }
}

export const register: Register = (on, options) => {
  const lang = options.lang === 'zh' ? 'zh' : 'en'
  const words = WORDS[lang]
  // Same look as the status line's history cells (italic, xterm color 111).
  const color = String(options.color || '#87afff')
  const isItalic = options.italic !== false

  // The skill command: no arguments (or full) opens the pane; anything else,
  // such as --install or --uninstall, goes on to the skill.
  on('command.run', { command: SKILL_COMMAND }, async ($, e, next) => {
    const arg = e.args.trim().toLowerCase()
    if (arg && !FULL_ARGS.has(arg)) return next(e)
    return showPane($, FULL_ARGS.has(arg), lang, options.paste)
  })

  // StatusLine accepts only Box, Text and Link, so the toggle lives inline at
  // the end of the mode/hint line; this hook hides the bar while folded.
  on('ui.render', { component: 'StatusLine' }, async ($, e, next) => {
    if (!(await read($, folded))) return next(e)
    const { Box } = $.ui.resolve(e)
    return <Box display="none" />
  })

  // The engine's hint node spans the row, so a Button beside it wraps to the
  // next line; draw the hint text and the Button in one row instead, joined
  // by the same " · " separator the mode line uses.
  on('ui.render', { component: 'PromptHint' }, async ($, e, next) => {
    if (e.surface !== 'terminal') return next(e)
    const { Box, Button, Text } = $.ui.resolve(e)
    const isFolded = await read($, folded)
    const hint = e.props.hint || ''
    const label = `ph-bar ${isFolded ? '[+]' : '[-]'}`
    return (
      <Box flexDirection="row">
        <Text>{hint}</Text>
        {hint ? <Text dimColor> · </Text> : null}
        <Button
          key="fold"
          plain
          label={label}
          onPress={() => update($, folded, value => !value)}
        >
          <Text color={color}>{label}</Text>
        </Button>
      </Box>
    )
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text } = $.ui.resolve(e)
    const { isFull, current, groups, error } = await read($, view)

    if (error) return <Text color="red">Prompt history failed: {error}</Text>
    if (groups.length === 0) return <Text dimColor>No prompt history for this {isFull ? 'project' : 'session'}.</Text>

    const total = groups.reduce((n, g) => n + g.rows.length, 0)
    const hint = isFull
      ? `${total} prompts in ${groups.length} sessions, newest first.`
      : `${total} prompts of this session, newest first. /prompt-history-bar:prompt-history-bar full lists every session.`
    const note = 'Dimmed [tag] rows are hidden from the status line.'

    return (
      <Box flexDirection="column">
        <Text dimColor>{hint} {note} Scroll with the wheel or arrows; Esc closes.</Text>
        {groups.map((group, gi) => (
          <Box key={`${group.session}-${group.start}-${gi}`} flexDirection="column" marginTop={1}>
            <Text bold>
              {group.start} · {group.rows.length} {words.count}
              {group.session === current ? ` · ${words.current}` : ` · ${words.session} ${group.session.slice(0, 8)}`}
            </Text>
            {group.rows.map(([text, age, tag], ri) => (
              <Box key={`${gi}-${ri}`} flexDirection="row">
                {tag ? (
                  <Text dimColor>{age.padEnd(5)}</Text>
                ) : (
                  <Text color={color} italic={isItalic}>{age.padEnd(5)}</Text>
                )}
                {tag ? (
                  <Text dimColor>
                    [{TAGS[lang][tag as Tag] ?? tag}] {text}
                  </Text>
                ) : (
                  <Text color={color} italic={isItalic}>{text}</Text>
                )}
              </Box>
            ))}
          </Box>
        ))}
      </Box>
    )
  })
}
