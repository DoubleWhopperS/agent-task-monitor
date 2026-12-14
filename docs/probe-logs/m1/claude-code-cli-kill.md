# claude CLI (interactive) · kill

- runtime version: `2.1.345`
- recorded: 2026-12-11 (times below are seconds after launch)
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.25`; aliases are per-run, ids and paths are never logged

## Driver actions

- t+1.02s launch CLI
- t+3.81s dismissed the start-up prompt
- t+8.64s CLI ready
- t+9.52s submit prompt (long command, then kill the CLI process)
- t+16.56s sent SIGKILL to the CLI process group

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it (registry `statusUpdatedAt`, rollout event time, `last_modified_time`).

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | sub-agent | parent |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 6.10 | appeared | s1 | cli (cli) | idle | idle | 1.91 | yes | no | - |
| 10.44 | change | s1 | cli (cli) | running | busy | 0.83 | yes | no | - |
| 17.48 | change | s1 | cli (cli) | aborted | busy | 7.86 | no | no | - |

## Measurements

- process killed mid-turn: running_after_submit=0.92, state_after_kill="aborted/busy", latency_after_kill=0.92
