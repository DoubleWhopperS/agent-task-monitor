# codex CLI (interactive) · long+followup+permission+abort+subagent+kill

- runtime version: `0.167.0`
- recorded: 2026-12-11 (times below are seconds after launch)
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged

## Driver actions

- t+1.02s launch CLI
- t+2.39s dismissed the start-up prompt
- t+4.56s CLI ready
- t+5.44s submit prompt (long turn (sleep 12))
- t+36.58s reply marker visible in the terminal
- t+48.15s submit prompt (first short turn)
- t+50.72s reply marker visible in the terminal
- t+58.97s idle 6 s, then new input in the same session
- t+59.74s submit prompt (follow-up input after completion)
- t+67.75s submit prompt (command that needs approval)
- t+71.59s approval prompt visible in the terminal
- t+81.60s held at the approval prompt for 10 s
- t+81.61s declined / cancelled the approval prompt
- t+92.49s submit prompt (long command to interrupt)
- t+98.71s pressed the interrupt key
- t+101.91s submit prompt (turn that spawns a sub-agent)
- t+114.73s reply marker visible in the terminal
- t+119.64s submit prompt (long command, then kill the CLI process)
- t+126.51s sent SIGKILL to the CLI process group

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 14.29 | appeared | s1 | cli (cli) | running | task_started | 0.11 | yes | no | - |
| 37.85 | change | s1 | cli (cli) | completed | task_complete | 1.17 | yes | no | - |
| 49.06 | change | s1 | cli (cli) | running | task_started | 0.86 | yes | no | - |
| 51.44 | change | s1 | cli (cli) | completed | task_complete | 0.66 | yes | no | - |
| 60.95 | change | s1 | cli (cli) | running | task_started | 1.19 | yes | no | - |
| 63.33 | change | s1 | cli (cli) | completed | task_complete | 0.80 | yes | no | - |
| 68.92 | change | s1 | cli (cli) | running | task_started | 1.16 | yes | no | - |
| 82.35 | change | s1 | cli (cli) | aborted | turn_aborted | 0.72 | yes | no | - |
| 92.67 | change | s1 | cli (cli) | running | task_started | 0.17 | yes | no | - |
| 98.96 | change | s1 | cli (cli) | aborted | turn_aborted | 0.24 | yes | no | - |
| 102.13 | change | s1 | cli (cli) | running | task_started | 0.20 | yes | no | - |
| 108.12 | appeared | s2 | unknown (subagent:thread_spawn) | running | task_started | 0.17 | yes | yes | s1 |
| 112.96 | change | s2 | unknown (subagent:thread_spawn) | completed | task_complete | 0.08 | yes | yes | s1 |
| 115.23 | change | s1 | cli (cli) | completed | task_complete | 0.25 | yes | no | - |
| 120.48 | change | s1 | cli (cli) | running | task_started | 0.82 | yes | no | - |
| 127.59 | change | s1 | cli (cli) | aborted | task_started | 7.93 | no | no | - |
| 127.59 | change | s2 | unknown (subagent:thread_spawn) | ended | task_complete | 14.71 | no | yes | s1 |

## Measurements

- long turn (sleep 12): ac3_snapshot_running_after_start=8.74, ac3_snapshots_without_running_before_that=2, ac3_snapshot_completed_after_end=0.89, ac3_snapshots_without_completed_before_that=0, running_after_submit=8.85, running_alias="s1", completed_after_reply=1.27, completed_seen=true, turn_seconds=31.1
- first short turn: running_after_submit=0.91, running_alias="s1", completed_after_reply=0.72, completed_seen=true, turn_seconds=2.6
- follow-up input after completion: running_after_submit=1.2, running_alias="s1", completed_after_reply=null, completed_seen=true, turn_seconds=null
- approval prompt: prompt_visible=true, waiting_after_prompt=null, states_while_prompted=[]
- manual interrupt: running_after_submit=0.18, state_after_interrupt="aborted/turn_aborted", latency_after_interrupt=0.25
- turn that spawns a sub-agent: running_after_submit=0.22, running_alias="s1", completed_after_reply=0.5, completed_seen=true, turn_seconds=12.8
- sub-agent attribution: subagent_sessions_seen=1, subagents_with_parent=1, other_new_sessions=0
- process killed mid-turn: running_after_submit=0.84, state_after_kill="aborted/task_started", latency_after_kill=1.08
