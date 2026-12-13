# Codex CLI (interactive) · kill

- runtime version: `0.167.0`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (0 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 3d | process gone mid-turn | SIGKILL sent | probe reports aborted | 0.12 | <= 5 | pass |  |
| 3d | never reported completed after the kill | SIGKILL sent | 10 s later | 0 | 0 | pass |  |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+9.17s sent SIGKILL to the CLI process group

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 3.12 | appeared | s1 | cli (cli) | running | task_started | 0.17 | yes | - |
| 9.29 | change | s1 | cli (cli) | aborted | task_started | 6.33 | no | - |
