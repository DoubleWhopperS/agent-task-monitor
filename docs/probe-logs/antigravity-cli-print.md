# agy-print (non-interactive, one process per turn) · long+followup+abort+kill+subagent

- runtime version: `1.5.29`
- recorded: 2026-12-11 (times below are seconds after launch)
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged

## Driver actions

- t+1.07s start process (long turn (sleep 12))
- t+40.11s reply marker printed
- t+42.15s process exited (code 0)
- t+50.21s start process (first short turn)
- t+82.13s reply marker printed
- t+83.93s process exited (code 0)
- t+90.05s start process (follow-up input via --continue) with --continue
- t+111.06s reply marker printed
- t+112.97s process exited (code 0)
- t+115.00s start process (SIGINT mid-turn (Ctrl-C))
- t+129.01s sent SIGINT to the process group
- t+129.80s process exited (code 1)
- t+131.88s start process (SIGKILL mid-turn)
- t+146.91s sent SIGKILL to the process group
- t+146.94s process exited (code -9)
- t+149.30s start process (turn that spawns a sub-agent)
- t+183.67s reply marker printed
- t+187.32s process exited (code 0)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 8.34 | appeared | s1 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | - | yes | no | - |
| 30.57 | change | s1 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 11.27 | yes | no | - |
| 41.15 | change | s1 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 6.33 | n/a | no | - |
| 41.56 | change | s1 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 1.46 | n/a | no | - |
| 64.02 | appeared | s2 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | - | yes | no | - |
| 83.48 | change | s2 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 1.37 | n/a | no | - |
| 96.04 | change | s2 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 13.93 | yes | no | - |
| 96.88 | change | s2 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 14.77 | yes | no | - |
| 109.43 | change | s2 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 0.83 | yes | no | - |
| 112.34 | change | s2 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 3.74 | n/a | no | - |
| 112.76 | change | s2 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 1.72 | n/a | no | - |
| 122.96 | appeared | s3 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | - | yes | no | - |
| 129.42 | change | s3 | cli (<empty>) | aborted | CASCADE_RUN_STATUS_RUNNING | - | n/a | no | - |
| 129.90 | change | s3 | cli (<empty>) | idle | CASCADE_RUN_STATUS_IDLE | 7.42 | n/a | no | - |
| 140.89 | appeared | s4 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | - | yes | no | - |
| 147.24 | change | s4 | cli (<empty>) | aborted | CASCADE_RUN_STATUS_RUNNING | - | n/a | no | - |
| 160.64 | appeared | s5 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | - | yes | no | - |
| 174.18 | appeared | s6 | cli (<empty>) | aborted | CASCADE_RUN_STATUS_RUNNING | - | n/a | yes | s5 |
| 174.18 | change | s5 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 1.80 | yes | no | - |
| 175.78 | change | s6 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 1.29 | n/a | yes | s5 |
| 180.50 | change | s5 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 1.87 | yes | no | - |
| 181.32 | change | s5 | cli (<empty>) | running | CASCADE_RUN_STATUS_RUNNING | 2.68 | yes | no | - |
| 185.10 | change | s6 | cli (<empty>) | aborted | CASCADE_RUN_STATUS_RUNNING | 10.61 | n/a | yes | s5 |
| 185.50 | change | s5 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 1.85 | yes | no | - |
| 186.46 | change | s5 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 2.81 | n/a | no | - |
| 186.46 | change | s6 | cli (<empty>) | completed | CASCADE_RUN_STATUS_IDLE | 1.07 | n/a | yes | s5 |

## Measurements

- long turn (sleep 12): ac3_snapshot_running_after_start=9.53, ac3_snapshots_without_running_before_that=1, ac3_snapshot_completed_after_end=3.25, ac3_snapshots_without_completed_before_that=0, running_after_start=7.27, state_after_reply="completed/CASCADE_RUN_STATUS_IDLE", settled_after_reply=1.45, reply_after_start=39.0, process_seconds=41.1
- first short turn: running_after_start=13.82, state_after_reply="completed/CASCADE_RUN_STATUS_IDLE", settled_after_reply=1.34, reply_after_start=31.9, process_seconds=33.7
- follow-up input via --continue: running_after_start=6.83, state_after_reply="completed/CASCADE_RUN_STATUS_IDLE", settled_after_reply=1.7, reply_after_start=21.0, process_seconds=22.9
- SIGINT mid-turn (Ctrl-C): running_after_start=7.96, state_after_signal="aborted/CASCADE_RUN_STATUS_RUNNING", latency_after_signal=0.41
- SIGKILL mid-turn: running_after_start=9.0, state_after_signal="aborted/CASCADE_RUN_STATUS_RUNNING", latency_after_signal=0.33
- turn that spawns a sub-agent: running_after_start=11.34, state_after_reply="completed/CASCADE_RUN_STATUS_IDLE", settled_after_reply=-3.16, reply_after_start=34.4, process_seconds=38.0
- sub-agent attribution: subagent_sessions_seen=1, subagents_with_parent=1, new_sessions_total=2
