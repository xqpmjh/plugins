declare module 'claude-code' {
  interface PluginState {
    'agent-delegate': {
      runs: Record<string, DelegationView>
      tick: number
    }
  }

  interface PluginComponents {
    'agent-delegate': {
      delegation: DelegationRowProps
    }
  }
}

export interface DelegationRowData {
  run_id: string
  agent: string
  label?: string | null
  model?: string | null
  effort?: string | null
  started_ts?: string | null
  started_epoch: number
}

export interface DelegationRowProps {
  text: string
  data?: DelegationRowData
}

export interface DelegationView extends DelegationRowData {
  permission_mode?: string | null
  state_dir?: string | null
  status: 'running' | 'done'
  duration_ms?: number | null
  ok?: boolean | null
  credits_run?: number | null
  usage_source?: string | null
  ended_epoch?: number | null
}
