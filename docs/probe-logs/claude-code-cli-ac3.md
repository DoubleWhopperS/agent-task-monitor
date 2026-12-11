# claude CLI (interactive) · long

- runtime version: `2.1.345`
- recorded: 2026-12-11 (times below are seconds after launch)
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged

## Driver actions

- t+1.01s launch CLI
- t+2.06s dismissed the start-up prompt
- t+5.28s CLI ready
- t+6.16s submit prompt (long turn (sleep 12))
- t+21.21s reply marker visible in the terminal
- t+32.20s CLI exited normally

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 2.32 | appeared | s1 | cli (cli) | idle | idle | 0.15 | yes | no | - |
| 6.28 | change | s1 | cli (cli) | running | busy | 0.11 | yes | no | - |
| 21.45 | change | s1 | cli (cli) | completed | idle | 0.15 | yes | no | - |
| 31.77 | gone | s1 | cli (cli) | completed | idle | 10.46 | yes | no | - |

## Measurements

- long turn (sleep 12): ac3_snapshot_running_after_start=0.83, ac3_snapshots_without_running_before_that=0, ac3_snapshot_completed_after_end=1.05, ac3_snapshots_without_completed_before_that=1, running_after_submit=0.13, running_alias="s1", completed_after_reply=0.24, completed_seen=true, turn_seconds=15.1
