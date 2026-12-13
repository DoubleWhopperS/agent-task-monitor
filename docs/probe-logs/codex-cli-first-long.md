# Codex CLI (interactive) · first-long

- runtime version: `0.167.0`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (79 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 3b | running, first turn of a new session | data source writes the start record | probe reports running | 0.51 | <= 5 | pass |  |
| 3b' | running, first turn (record only) | prompt submitted (CLI launched with it) | probe reports running | 6.08 | - | - |  |
| 3a | completed, first turn | reply visible on the screen | probe reports completed | 0.15 | <= 5 | pass |  |
| 3c | turn length, first turn (12 s task) | turn start in the data source | completion in the data source | 32.949 | >= 10 | pass | not a grade requirement |
| 3e | you return to the session | Enter pressed in the same process | probe reports a state other than completed | 0.21 | <= 5 | pass | new state running/task_started |
| 3b | running, later turn | data source writes the start record | probe reports running | 0.14 | <= 5 | pass |  |
| 3b' | running, later turn (record only) | Enter pressed | probe reports running | 0.21 | - | - |  |
| 3a | completed, later turn | reply visible on the screen | probe reports completed | 0.34 | <= 5 | pass |  |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+38.52s reply marker visible on the screen
- t+42.69s idle 4 s after completion
- t+51.24s typed the prompt through the screen gate and pressed Enter
- t+55.17s reply marker visible on the screen
- t+55.75s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 6.08 | appeared | s1 | cli (cli) | running | task_started | 0.51 | yes | - |
| 38.67 | change | s1 | cli (cli) | completed | task_complete | 0.15 | yes | 32.949 |
| 51.45 | change | s1 | cli (cli) | running | task_started | 0.14 | yes | - |
| 55.51 | change | s1 | cli (cli) | completed | task_complete | 0.27 | yes | 3.934 |
| 56.02 | change | s1 | cli (cli) | ended | task_complete | 0.78 | no | - |
