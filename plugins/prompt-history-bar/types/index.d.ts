declare module 'claude-code' {
  interface PluginState {
    'prompt-history-bar': {
      folded: boolean
      view: Shaped<{
        isFull: boolean
        current: string
        groups: { session: string; start: string; rows: (readonly [string, string, string])[] }[]
        error: string
      }>
    }
  }
}
