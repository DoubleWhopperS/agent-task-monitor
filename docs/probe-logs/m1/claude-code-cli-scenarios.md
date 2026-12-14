# claude CLI (interactive) · long+followup+permission+abort+subagent

- runtime version: `2.1.345`
- recorded: 2026-12-11 (times below are seconds after launch)
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged

## Driver actions

- t+1.02s launch CLI
- t+2.70s dismissed the start-up prompt
- t+6.11s CLI ready
- t+6.98s submit prompt (long turn (sleep 12))
- t+22.71s reply marker visible in the terminal
- t+33.40s submit prompt (first short turn)
- t+34.64s reply marker visible in the terminal
- t+42.62s idle 6 s, then new input in the same session
- t+43.40s submit prompt (follow-up input after completion)
- t+45.39s reply marker visible in the terminal
- t+50.79s submit prompt (command that needs approval)
- t+53.81s approval prompt visible in the terminal
- t+63.86s held at the approval prompt for 10 s
- t+63.86s declined / cancelled the approval prompt
- t+74.74s submit prompt (long command to interrupt)
- t+81.28s pressed the interrupt key
- t+85.21s submit prompt (turn that spawns a sub-agent)
- t+92.38s reply marker visible in the terminal
- t+99.83s CLI exited normally

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 4.31 | appeared | s1 | cli (cli) | idle | idle | 1.35 | yes | no | - |
| 8.33 | change | s1 | cli (cli) | running | busy | 1.31 | yes | no | - |
| 23.11 | change | s1 | cli (cli) | completed | idle | 0.30 | yes | no | - |
| 33.85 | change | s1 | cli (cli) | running | busy | 0.43 | yes | no | - |
| 35.09 | change | s1 | cli (cli) | completed | idle | 0.30 | yes | no | - |
| 43.92 | change | s1 | cli (cli) | running | busy | 0.33 | yes | no | - |
| 46.16 | change | s1 | cli (cli) | completed | idle | 0.63 | yes | no | - |
| 51.65 | change | s1 | cli (cli) | running | busy | 0.48 | yes | no | - |
| 54.05 | change | s1 | cli (cli) | waiting | waiting | 0.25 | yes | no | - |
| 64.95 | change | s1 | cli (cli) | completed | idle | 0.42 | yes | no | - |
| 75.23 | change | s1 | cli (cli) | running | busy | 0.26 | yes | no | - |
| 82.11 | change | s1 | cli (cli) | completed | idle | 0.44 | yes | no | - |
| 86.18 | change | s1 | cli (cli) | running | busy | 0.94 | yes | no | - |
| 94.66 | change | s1 | cli (cli) | completed | idle | 1.98 | yes | no | - |
| 99.65 | gone | s1 | cli (cli) | completed | idle | 6.98 | yes | no | - |

## Measurements

- long turn (sleep 12): ac3_snapshot_running_after_start=1.23, ac3_snapshots_without_running_before_that=0, ac3_snapshot_completed_after_end=0.13, ac3_snapshots_without_completed_before_that=0, running_after_submit=1.34, running_alias="s1", completed_after_reply=0.41, completed_seen=true, turn_seconds=15.7
- first short turn: running_after_submit=0.46, running_alias="s1", completed_after_reply=0.45, completed_seen=true, turn_seconds=1.2
- follow-up input after completion: running_after_submit=0.52, running_alias="s1", completed_after_reply=0.77, completed_seen=true, turn_seconds=2.0
- approval prompt: prompt_visible=true, waiting_after_prompt=0.24, states_while_prompted=["waiting/waiting"]
- manual interrupt: running_after_submit=0.49, state_after_interrupt="completed/idle", latency_after_interrupt=0.83
- turn that spawns a sub-agent: running_after_submit=0.98, running_alias="s1", completed_after_reply=2.28, completed_seen=true, turn_seconds=7.2
- sub-agent attribution: subagent_sessions_seen=0, subagents_with_parent=0, other_new_sessions=0
