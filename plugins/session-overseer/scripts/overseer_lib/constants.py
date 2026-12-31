"""Constants and labels for session-overseer."""
from __future__ import annotations

import re

PLUGIN_NAME = "session-overseer"
CONTROL_CHARS = re.compile(r"[\x00-\x1f\x7f-\x9f]")
AGENT_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
RUNTIME_REL = ("statusline", "session-overseer")
STATE_VERSION = 1
PHASES = ("working", "idle", "waiting-user", "waiting-quota", "ended")
CLASSIFICATIONS = ("DONE", "WAITING-ON-USER", "WAITING-ON-QUOTA", "STOPPED-MID-TASK", "ERROR")

DEFAULTS = {
    "lang": "en",
    "stall_seconds": 900,
    "tool_stall_seconds": 1800,
    "subagent_stall_seconds": 900,
    "loop_window_seconds": 600,
    "edit_undo_cycles": 3,
    "grep_repeats": 4,
    "permission_hammer": 3,
    "error_cascade": 4,
    "context_threshold_pct": 85.0,
    "context_hold_seconds": 300,
    "context_critical_pct": 95.0,
    "context_pressure_pct": 90.0,
    "context_pressure_probes": 2,
    "compact_stall_seconds": 600,
    "notify_cooldown_seconds": 1800,
    "notify_critical_cooldown_seconds": 300,
    "notify_rearm_seconds": 60,
    "notify": True,
    "wake": False,
    "wake_window_seconds": 10800,
    "wake_max_per_window": 1,
    "wake_max_per_day": 2,
    "wake_max_per_round": 5,
    "wake_backoff_base_seconds": 120,
    "wake_backoff_max_seconds": 1800,
    "self_heartbeat_seconds": 18000,
    "statusline_line": True,
    "statusline_refresh_seconds": 10,
}

BOOL_KEYS = {"notify", "wake", "statusline_line"}

KIND_LABEL = {
    "zh": {
        "stall": "会话卡住",
        "subagent-stall": "子代理卡住",
        "edit-undo": "编辑反复",
        "grep-spiral": "搜索循环",
        "permission-hammer": "权限重试",
        "error-cascade": "连续报错",
        "context-cliff": "上下文未压缩",
        "context-critical": "上下文接近上限",
        "compacting": "压缩进行中",
        "compact-hang": "压缩挂起",
        "api-error": "API 连续错误",
        "watchdog-stale": "探针停更",
    },
    "en": {
        "stall": "stalled",
        "subagent-stall": "subagent stalled",
        "edit-undo": "edit-undo loop",
        "grep-spiral": "grep spiral",
        "permission-hammer": "permission hammer",
        "error-cascade": "error cascade",
        "context-cliff": "context cliff",
        "context-critical": "context critical",
        "compacting": "compacting",
        "compact-hang": "compact hang",
        "api-error": "api errors",
        "watchdog-stale": "probe stale",
    },
}

KIND_PROPOSAL = {
    "zh": {
        "stall": "检查终端是否还在等 API；确认后可发送：继续，请先汇报当前进度与阻塞点",
        "subagent-stall": "查看或终止该子代理，让主代理接手它的未完成步骤",
        "edit-undo": "建议发送：停止反复修改，说明每次改动的原因并换一种做法",
        "grep-spiral": "建议发送：停止重复搜索，先总结已知信息再继续",
        "permission-hammer": "建议发送：停止重复请求权限，说明需要的权限与原因",
        "error-cascade": "建议发送：先阅读报错并汇总根因，不要再重试同一操作",
        "context-cliff": "建议 /compact，或新开会话并带上进度摘要",
        "context-critical": "先停止新增探索并立即 /compact，或新开会话并带上进度摘要",
        "compacting": "等待压缩完成；若长时间无响应，按 Esc 中断后重试 /compact，或新开会话",
        "compact-hang": "建议按 Esc 中断后重试 /compact，或新开会话",
        "api-error": "检查网络/代理后重试；若为用量限额则等待重置时间",
        "watchdog-stale": "检查状态栏探针是否还在运行，或手动运行 check",
    },
    "en": {
        "stall": "Check whether the terminal is waiting on an API call; then send: continue and report progress and blockers",
        "subagent-stall": "Inspect or stop the subagent and let the main agent take over its unfinished step",
        "edit-undo": "Send: stop repeating the same edits, explain why, and change approach",
        "grep-spiral": "Send: stop repeating searches, summarize what is known, then continue",
        "permission-hammer": "Send: stop requesting the same permission; explain which permission and why",
        "error-cascade": "Send: read the errors, summarize the root cause, and stop retrying the same action",
        "context-cliff": "Run /compact, or start a new session with a progress summary",
        "context-critical": "Stop adding context and run /compact now, or start a new session with a progress summary",
        "compacting": "Wait for compaction to finish; if it stalls, press Esc, retry /compact, or start a new session",
        "compact-hang": "Press Esc, retry /compact, or start a new session",
        "api-error": "Check network/proxy and retry; if it is a usage limit, wait for the reset time",
        "watchdog-stale": "Check whether the statusline probe is running, or run check manually",
    },
}

PHASE_LABEL = {
    "zh": {
        "working": "工作中",
        "idle": "空闲",
        "waiting-user": "等待输入",
        "waiting-quota": "等待额度",
        "ended": "已结束",
    },
    "en": {
        "working": "working",
        "idle": "idle",
        "waiting-user": "waiting input",
        "waiting-quota": "waiting quota",
        "ended": "ended",
    },
}

SEVERITY = {
    "stall": 3, "subagent-stall": 3, "compact-hang": 3, "api-error": 3,
    "context-critical": 3, "compacting": 3,
    "context-cliff": 2, "error-cascade": 2, "edit-undo": 2,
    "grep-spiral": 2, "permission-hammer": 2, "watchdog-stale": 2,
}

EDIT_TOOLS = {"Edit", "MultiEdit", "Write", "NotebookEdit"}
SEARCH_TOOLS = {"Grep", "Glob"}
WAKE_KINDS = {"subagent-stall", "compact-hang", "api-error", "error-cascade"}
