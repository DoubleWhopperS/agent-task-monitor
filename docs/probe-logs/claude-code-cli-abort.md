# Claude Code CLI (interactive) · abort

- runtime version: `2.1.346`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (1 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 3f | manual abort | Esc pressed | probe reports a state other than running | 0.08 | <= 5 | pass | reported completed/idle |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+6.57s pressed Esc on the working screen
- t+11.68s state 5 s later: completed/idle
- t+12.28s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 0.55 | appeared | s1 | cli (cli) | running | busy | 0.22 | yes | - |
| 6.66 | change | s1 | cli (cli) | completed | idle | 0.01 | yes | 6.315 |
| 11.73 | gone | s1 | cli (cli) | completed | idle | 5.09 | yes | 6.315 |
