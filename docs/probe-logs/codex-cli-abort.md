# Codex CLI (interactive) · abort

- runtime version: `0.167.0`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (1 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 3f | manual abort | Esc pressed | probe reports a state other than running | 0.1 | <= 5 | pass | reported aborted/turn_aborted |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+14.27s pressed Esc on the working screen
- t+19.39s state 5 s later: aborted/turn_aborted
- t+19.59s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 8.22 | appeared | s1 | cli (cli) | running | task_started | 0.04 | yes | - |
| 14.37 | change | s1 | cli (cli) | aborted | turn_aborted | 0.10 | yes | - |
| 19.49 | change | s1 | cli (cli) | aborted | turn_aborted | 5.21 | no | - |
