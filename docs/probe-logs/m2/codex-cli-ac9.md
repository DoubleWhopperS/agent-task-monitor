# Codex CLI (interactive) · ac9

- runtime version: `0.167.0`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (149 byte(s) written in this scenario)
- app engine: `atm-probe monitor --interval 2` with a new state folder, read with `atm-probe dump-state --json --match-cwd <scenario dir>` every 0.25 s; a time is taken when the dump returns

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| AC9 | listed in 「等你处理」 and one more notification request | turn ended: reply visible on the screen (3a) | dump-state lists it and counts the request | 0.57 | <= 10 | pass | codex/cli, reason completed |
| AC9 | notification requests added by the turn | before the launch | 4 s after it was listed | 1 | 1 | pass | 1 in 「等你处理」 |
| AC9 | no longer listed in 「等你处理」 | Enter pressed in the same session | dump-state no longer lists it | 1.42 | <= 10 | pass | handled by newInput |

## Driver actions

- t+3.03s dump-state before the launch: 0 in 「等你处理」, 0 notification request(s)
- t+3.03s launched the CLI with the first prompt as an argument (no keys)
- t+23.71s reply marker visible on the screen
- t+23.98s turn length in the data source: 19.537 s
- t+36.97s typed the prompt through the screen gate and pressed Enter
- t+39.89s reply marker visible on the screen
- t+42.92s after the second reply: 0 in 「等你处理」, 1 notification request(s) in total
- t+43.12s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 4.56 | appeared | s1 | cli (cli) | running | task_started | 0.29 | yes | - |
| 23.94 | change | s1 | cli (cli) | completed | task_complete | 0.13 | yes | 19.537 |
| 37.20 | change | s1 | cli (cli) | running | task_started | 0.16 | yes | - |
| 40.25 | change | s1 | cli (cli) | completed | task_complete | 0.27 | yes | 2.942 |
| 43.32 | change | s1 | cli (cli) | ended | task_complete | 3.33 | no | - |
