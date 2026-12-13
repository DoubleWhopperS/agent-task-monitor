# Claude Code CLI (interactive) · permission

- runtime version: `2.1.346`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (1 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| waiting | waiting for approval | approval prompt on the screen | probe reports waiting | 0.36 | - | - | states while the prompt was shown: running/busy, waiting/waiting |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+4.77s approval prompt on the screen
- t+14.78s held at the approval prompt for 10 s
- t+14.78s declined with Esc
- t+20.39s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 0.56 | appeared | s1 | cli (cli) | idle | idle | 0.25 | yes | - |
| 1.07 | change | s1 | cli (cli) | running | busy | 0.39 | yes | - |
| 5.13 | change | s1 | cli (cli) | waiting | waiting | 0.37 | yes | - |
| 15.32 | change | s1 | cli (cli) | completed | idle | 0.45 | yes | 14.191 |
| 19.94 | gone | s1 | cli (cli) | completed | idle | 5.06 | yes | 14.191 |
