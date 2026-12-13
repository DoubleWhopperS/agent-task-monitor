# Claude Code CLI (interactive) · ac9

- runtime version: `2.1.346`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (93 byte(s) written in this scenario)
- app engine: `atm-probe monitor --interval 2` with a new state folder, read with `atm-probe dump-state --json --match-cwd <scenario dir>` every 0.25 s; a time is taken when the dump returns

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| AC9 | listed in 「等你处理」 and one more notification request | turn ended: reply visible on the screen (3a) | dump-state lists it and counts the request | 0.79 | <= 10 | pass | claude-code/cli, reason completed |
| AC9 | notification requests added by the turn | before the launch | 4 s after it was listed | 1 | 1 | pass | 1 in 「等你处理」 |
| AC9 | no longer listed in 「等你处理」 | Enter pressed in the same session | dump-state no longer lists it | 0.83 | <= 10 | pass | handled by newInput |

## Driver actions

- t+3.02s dump-state before the launch: 0 in 「等你处理」, 0 notification request(s)
- t+3.02s launched the CLI with the first prompt as an argument (no keys)
- t+19.65s reply marker visible on the screen
- t+20.14s turn length in the data source: 16.423 s
- t+31.67s typed the prompt through the screen gate and pressed Enter
- t+32.63s reply marker visible on the screen
- t+35.65s after the second reply: 0 in 「等你处理」, 1 notification request(s) in total
- t+36.26s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 3.62 | appeared | s1 | cli (cli) | running | busy | 0.29 | yes | - |
| 20.09 | change | s1 | cli (cli) | completed | idle | 0.34 | yes | 16.423 |
| 31.93 | change | s1 | cli (cli) | running | busy | 0.25 | yes | - |
| 32.96 | change | s1 | cli (cli) | completed | idle | 0.30 | yes | 0.985 |
| 36.03 | gone | s1 | cli (cli) | completed | idle | 3.37 | yes | 0.985 |
