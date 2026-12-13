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
- t+9.87s approval prompt on the screen
- t+21.89s held at the approval prompt for 10 s
- t+21.89s declined with Esc
- t+27.09s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 3.68 | appeared | s1 | cli (cli) | running | task_started | 0.32 | yes | - |
| 22.15 | change | s1 | cli (cli) | aborted | turn_aborted | 0.26 | yes | - |
| 27.27 | change | s1 | cli (cli) | aborted | turn_aborted | 5.37 | no | - |
