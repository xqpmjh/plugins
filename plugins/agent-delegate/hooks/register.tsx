import type { Register } from 'claude-code'
import type { DelegationRowData, DelegationRowProps, DelegationView } from '../types'

const RUNS = { plugin: 'agent-delegate', key: 'runs' } as const
const TICK = { plugin: 'agent-delegate', key: 'tick' } as const
const POLL_MS = 1000
const MAX_STORED_RUNS = 200

type RunningRecord = {
  run_id: string
  pid?: number
  agent: string
  label?: string | null
  model?: string | null
  effort?: string | null
  permission_mode?: string | null
  started_ts?: string | null
  started_epoch: number
  heartbeat_epoch?: number
  heartbeat_interval_s?: number
  caller_session?: string | null
  state_dir?: string | null
}

type LoadedRecord = RunningRecord & { stale: boolean }

function fmtDuration(seconds: number): string {
  const s = Math.max(0, Math.round(seconds))
  if (s < 60) return `${s}s`
  const m = Math.floor(s / 60)
  const rest = s % 60
  if (m < 60) return rest ? `${m}m ${rest}s` : `${m}m`
  const h = Math.floor(m / 60)
  return `${h}h ${m % 60}m`
}

function fmtCredits(value: number): string {
  return (Math.round(value * 100) / 100).toString()
}

function cleanText(value: unknown): string {
  return typeof value === 'string' ? value.replace(/[\x00-\x1f\x7f]/g, ' ') : ''
}

async function statePaths($: any): Promise<{ runningDir: string; stateDir: string | null } | null> {
  const runningOverride = await $.env.get('AGENT_DELEGATE_RUNNING_DIR')
  const stateOverride = await $.env.get('AGENT_DELEGATE_STATE_DIR')
  const stateDir = stateOverride || null
  if (runningOverride) return { runningDir: runningOverride, stateDir }
  const configDir = await $.env.get('CLAUDE_CONFIG_DIR')
  if (configDir) return { runningDir: `${configDir}/agent-delegate/running`, stateDir }
  const home = await $.env.get('HOME')
  if (!home) return null
  return { runningDir: `${home}/.claude/agent-delegate/running`, stateDir }
}

async function pidAlive($: any, pid: unknown): Promise<boolean | null> {
  if (typeof pid !== 'number' || !Number.isInteger(pid) || pid <= 0) return null
  try {
    const res = await $.process.run(['kill', '-0', String(pid)], { timeoutMs: 2000 })
    if (res.exitCode === 0) return true
    const err = String(res.stderr ?? '').toLowerCase()
    return /operation not permitted|not permitted|eperm/.test(err)
  } catch {
    return null
  }
}

async function loadRunning($: any, dir: string, nowMs: number): Promise<LoadedRecord[] | null> {
  let entries: any[]
  try {
    entries = await $.fs.list(dir)
  } catch {
    return null
  }
  const out: LoadedRecord[] = []
  for (const entry of entries || []) {
    if (!entry || entry.kind !== 'file' || !String(entry.name).endsWith('.json')) continue
    let doc: any
    try {
      doc = JSON.parse(await $.fs.read(`${dir}/${entry.name}`))
    } catch {
      continue
    }
    if (!doc || typeof doc !== 'object' || typeof doc.run_id !== 'string' || typeof doc.agent !== 'string') continue
    const started = Number(doc.started_epoch)
    if (!Number.isFinite(started)) continue
    const beat = Number(doc.heartbeat_epoch)
    const interval = Number(doc.heartbeat_interval_s) || 5
    const alive = await pidAlive($, doc.pid)
    const beatStale = !Number.isFinite(beat) || nowMs / 1000 - beat > Math.max(3 * interval, 15)
    const stale = alive === null ? beatStale : !alive
    out.push({ ...doc, started_epoch: started, stale })
  }
  return out
}

function matchLedger(text: string, runId: string, dropFirst: boolean): any | null {
  const lines = text.split('\n')
  if (dropFirst) lines.shift()
  for (const line of lines.reverse()) {
    if (!line.includes(runId)) continue
    try {
      const rec = JSON.parse(line)
      if (rec && rec.run_id === runId) return rec
    } catch {
      // A partial line (chunk edge or a write in progress) is skipped.
    }
  }
  return null
}

async function findFinal($: any, stateDir: string | null | undefined, runId: string): Promise<any | null> {
  if (!stateDir) return null
  const path = `${stateDir}/runs.jsonl`
  try {
    const st = await $.fs.stat(path)
    const size = Number(st?.size) || 0
    if (size <= 0) return null
    const tailStart = Math.max(0, size - 256 * 1024)
    const tail = await $.fs.read(path, { offset: tailStart, length: size - tailStart })
    const hit = matchLedger(String(tail), runId, tailStart > 0)
    if (hit || tailStart === 0) return hit
    const chunk = 4 * 1024 * 1024
    let end = tailStart
    while (end > 0) {
      const start = Math.max(0, end - chunk)
      const text = await $.fs.read(path, { offset: start, length: end - start })
      const found = matchLedger(String(text), runId, start > 0)
      if (found) return found
      end = start
    }
  } catch {
    // Ledger unavailable; the row keeps showing the running state.
  }
  return null
}

async function appendRow($: any, rec: RunningRecord): Promise<void> {
  const data: DelegationRowData = {
    run_id: rec.run_id,
    agent: rec.agent,
    label: rec.label ?? null,
    model: rec.model ?? null,
    effort: rec.effort ?? null,
    started_ts: rec.started_ts ?? null,
    started_epoch: rec.started_epoch,
  }
  const what = rec.label ? cleanText(rec.label) : 'task'
  const text = `Delegated ${what} to ${cleanText(rec.agent)}${rec.started_ts ? ` at ${rec.started_ts}` : ''}`
  try {
    await $.session.append({
      message: {
        type: 'system',
        name: 'agent-delegate.delegation',
        content: [{ type: 'text', text }],
        data,
      },
    })
  } catch {
    // A refused row leaves the run visible in --status and in the run ledger.
  }
}

let timer: { cancel?: () => void } | null = null
let sessionId = ''
let busy = false

async function tick($: any): Promise<void> {
  if (busy) return
  busy = true
  try {
    const current = String(await $.session.id())
    if (!current || current === 'undefined') return
    sessionId = current
    const paths = await statePaths($)
    if (!paths) return
    const nowMs = await $.clock.now()
    const allRecords = await loadRunning($, paths.runningDir, nowMs)
    const active = new Map<string, RunningRecord>()
    for (const rec of allRecords || []) {
      if (rec.caller_session === sessionId && !rec.stale) active.set(rec.run_id, rec)
    }
    const held = await $.state.get(RUNS)
    const runs: Record<string, DelegationView> = { ...(held?.value || {}) }
    let changed = false

    for (const rec of active.values()) {
      const known = runs[rec.run_id]
      if (known) {
        const nextModel = rec.model ? cleanText(rec.model) : null
        if (known.status === 'running' && nextModel !== known.model) {
          runs[rec.run_id] = { ...known, model: nextModel }
          changed = true
        }
        continue
      }
      runs[rec.run_id] = {
        run_id: rec.run_id,
        agent: cleanText(rec.agent),
        label: rec.label ? cleanText(rec.label) : null,
        model: rec.model ? cleanText(rec.model) : null,
        effort: rec.effort ? cleanText(rec.effort) : null,
        permission_mode: rec.permission_mode ? cleanText(rec.permission_mode) : null,
        started_ts: rec.started_ts ?? null,
        started_epoch: rec.started_epoch,
        state_dir: rec.state_dir ?? null,
        status: 'running',
      }
      changed = true
      await appendRow($, rec)
    }

    for (const id of Object.keys(runs)) {
      const view = runs[id]
      if (!view || view.status !== 'running' || active.has(id)) continue
      const liveRec = (allRecords || []).find(
        rec => rec.run_id === id && (!rec.caller_session || rec.caller_session === sessionId),
      )
      if (liveRec && !liveRec.stale) continue
      if (!liveRec && allRecords === null) {
        const rec = await findFinal($, view.state_dir, id)
        if (!rec) continue
        runs[id] = {
          ...view,
          status: 'done',
          ended_epoch: nowMs / 1000,
          duration_ms: typeof rec.duration_ms === 'number' ? rec.duration_ms : null,
          ok: rec.ok === true,
          credits_run: typeof rec.credits_run === 'number' ? rec.credits_run : null,
          usage_source: typeof rec.usage_source === 'string' ? rec.usage_source : null,
          model: typeof rec.model === 'string' && rec.model ? cleanText(rec.model) : view.model,
        }
        changed = true
        continue
      }
      const rec = await findFinal($, view.state_dir || liveRec?.state_dir, id)
      if (rec) {
        runs[id] = {
          ...view,
          status: 'done',
          ended_epoch: nowMs / 1000,
          duration_ms: typeof rec.duration_ms === 'number' ? rec.duration_ms : null,
          ok: rec.ok === true,
          credits_run: typeof rec.credits_run === 'number' ? rec.credits_run : null,
          usage_source: typeof rec.usage_source === 'string' ? rec.usage_source : null,
          model: typeof rec.model === 'string' && rec.model ? cleanText(rec.model) : view.model,
        }
        changed = true
      } else {
        const ended = liveRec?.heartbeat_epoch ?? nowMs / 1000
        runs[id] = {
          ...view,
          status: 'done',
          ended_epoch: ended,
          duration_ms: Math.max(0, (ended - view.started_epoch) * 1000),
          ok: null,
        }
        changed = true
      }
    }

    const ids = Object.keys(runs)
    if (ids.length > MAX_STORED_RUNS) {
      const finished = ids
        .filter(id => (runs[id]?.status ?? 'running') !== 'running')
        .sort((a, b) => (runs[a]?.started_epoch ?? 0) - (runs[b]?.started_epoch ?? 0))
      let extra = ids.length - MAX_STORED_RUNS
      for (const id of finished) {
        if (extra <= 0) break
        delete runs[id]
        extra -= 1
        changed = true
      }
    }

    if (changed) await $.state.set(RUNS, runs, { lasts: 'transcript' })
    const anyRunning = active.size > 0 || Object.values(runs).some(view => view.status === 'running')
    if (anyRunning) await $.state.set(TICK, Math.floor(nowMs / 1000))
  } catch {
    // Progress display is best-effort; never break the session.
  } finally {
    busy = false
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    if (timer?.cancel) timer.cancel()
    sessionId = String(await $.session.id())
    if (sessionId && sessionId !== 'undefined') {
      timer = $.clock.every(POLL_MS, () => {
        void tick($)
      })
      await tick($)
    }
    return next(e)
  })

  on('session.end', ($, e, next) => {
    if (timer?.cancel) timer.cancel()
    timer = null
    sessionId = ''
    return next(e)
  })

  on('ui.render', { plugin: 'agent-delegate', component: 'delegation' }, async ($, e, next) => {
    const props = e.props as DelegationRowProps
    const data = props?.data
    const held = data?.run_id ? await $.state.get(RUNS) : null
    const view = data?.run_id ? held?.value?.[data.run_id] : undefined
    if (!view) return next(e)
    const { Box, Text, Progress } = $.ui.resolve(e)
    const title = `agent-delegate · ${cleanText(view.agent)}${view.label ? ` · ${cleanText(view.label)}` : ''}`
    const meta: string[] = []
    if (view.model) meta.push(`model ${cleanText(view.model)}`)
    if (view.effort) meta.push(`effort ${cleanText(view.effort)}`)

    if (view.status === 'running') {
      const { value: tick } = await $.state.get(TICK)
      const nowMs = typeof tick === 'number' && tick > 0 ? tick * 1000 : view.started_epoch * 1000
      const elapsed = Math.max(0, nowMs / 1000 - view.started_epoch)
      return (
        <Box flexDirection="column" key={`run-${view.run_id}`}>
          <Progress label={title} valueText={`running ${fmtDuration(elapsed)}`} />
          {meta.length ? <Text dimColor>{meta.join(' · ')}</Text> : null}
        </Box>
      )
    }

    const duration =
      typeof view.duration_ms === 'number' && Number.isFinite(view.duration_ms)
        ? view.duration_ms / 1000
        : view.ended_epoch != null
          ? view.ended_epoch - view.started_epoch
          : null
    const statusWord = view.ok === true ? 'done' : view.ok === false ? 'failed' : 'ended'
    const summary = `${statusWord}${duration != null ? ` in ${fmtDuration(duration)}` : ''}`
    const extra = [...meta]
    if (typeof view.credits_run === 'number') extra.push(`${fmtCredits(view.credits_run)} credits`)
    else if (view.ok === true && view.usage_source === 'unknown') extra.push('credits unreported')
    const color = view.ok === true ? '#5fd787' : view.ok === false ? '#ff875f' : '#ffd75f'
    const mark = view.ok === true ? '✓' : view.ok === false ? '✗' : '•'
    return (
      <Box flexDirection="column" key={`run-${view.run_id}`}>
        <Text>
          {title} · <Text color={color}>{`${mark} ${summary}`}</Text>
        </Text>
        {extra.length ? <Text dimColor>{extra.join(' · ')}</Text> : null}
      </Box>
    )
  })
}
