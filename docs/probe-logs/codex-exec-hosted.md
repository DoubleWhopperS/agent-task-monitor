# codex-exec (non-interactive, one process per turn) · long

- runtime version: `0.167.0`
- recorded: 2026-12-11 (times below are seconds after launch)
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged

## Driver actions

- t+1.17s start process (long turn (sleep 12))
- t+32.63s reply marker printed
- t+33.33s process exited (code 0)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 11.19 | appeared | s1 | hosted (exec) | running | task_started | 2.05 | yes | no | - |
| 32.07 | change | s1 | hosted (exec) | completed | task_complete | 2.03 | yes | no | - |
| 34.69 | change | s1 | hosted (exec) | ended | task_complete | 4.65 | no | no | - |

## Measurements

- long turn (sleep 12): running_after_start=10.02, state_after_reply="completed/task_complete", settled_after_reply=-0.56, reply_after_start=31.5, process_seconds=32.2
