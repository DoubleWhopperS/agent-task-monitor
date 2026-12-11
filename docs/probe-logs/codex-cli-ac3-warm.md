# codex CLI (interactive) · followup+long

- runtime version: `0.167.0`
- recorded: 2026-12-11 (times below are seconds after launch)
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged

## Driver actions

- t+1.01s launch CLI
- t+1.84s dismissed the start-up prompt
- t+4.01s CLI ready
- t+4.78s submit prompt (first short turn)
- t+13.84s reply marker visible in the terminal
- t+21.65s idle 6 s, then new input in the same session
- t+22.42s submit prompt (follow-up input after completion)
- t+24.33s reply marker visible in the terminal
- t+29.00s submit prompt (long turn (sleep 12))
- t+49.27s turn end taken from the data source timestamp (reply marker not found)
- t+60.20s CLI exited normally

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 10.39 | appeared | s1 | cli (cli) | running | task_started | 0.08 | yes | no | - |
| 14.11 | change | s1 | cli (cli) | completed | task_complete | 0.12 | yes | no | - |
| 22.61 | change | s1 | cli (cli) | running | task_started | 0.18 | yes | no | - |
| 24.59 | change | s1 | cli (cli) | completed | task_complete | 0.18 | yes | no | - |
| 29.10 | change | s1 | cli (cli) | running | task_started | 0.09 | yes | no | - |
| 49.45 | change | s1 | cli (cli) | completed | task_complete | 0.18 | yes | no | - |
| 59.87 | change | s1 | cli (cli) | ended | task_complete | 10.61 | no | no | - |

## Measurements

- first short turn: running_after_submit=5.61, running_alias="s1", completed_after_reply=0.26, completed_seen=true, turn_seconds=9.1
- follow-up input after completion: running_after_submit=0.19, running_alias="s1", completed_after_reply=0.26, completed_seen=true, turn_seconds=1.9
- long turn (sleep 12): ac3_snapshot_running_after_start=0.34, ac3_snapshots_without_running_before_that=0, ac3_snapshot_completed_after_end=1.44, ac3_snapshots_without_completed_before_that=0, running_after_submit=0.1, running_alias="s1", completed_after_reply=null, completed_seen=true, turn_seconds=null
