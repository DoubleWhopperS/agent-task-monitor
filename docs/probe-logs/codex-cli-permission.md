# Codex CLI (interactive) · permission

- runtime version: `0.167.0`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (1 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| waiting | waiting for approval | approval prompt on the screen | probe reports waiting | - | - | - | states while the prompt was shown: running/task_started |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+30.35s approval prompt on the screen
- t+42.40s held at the approval prompt for 10 s
- t+42.40s declined with Esc
- t+47.61s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 12.86 | appeared | s1 | cli (cli) | running | task_started | 0.32 | yes | - |
| 42.56 | change | s1 | cli (cli) | aborted | turn_aborted | 0.15 | yes | - |
| 47.67 | change | s1 | cli (cli) | aborted | turn_aborted | 5.26 | no | - |
