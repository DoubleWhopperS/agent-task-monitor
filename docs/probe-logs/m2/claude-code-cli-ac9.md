# Claude Code CLI (interactive) · ac9

- runtime version: `2.1.346`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (93 byte(s) written in this scenario)
- app engine: `atm-probe monitor --interval 2` with a new state folder, read with `atm-probe dump-state --json --match-cwd <scenario dir>` every 0.25 s; a time is taken when the dump returns

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| AC9 | turn length | turn start in the data source | completion in the data source | 15.726 | >= 10 | pass |  |
| AC9 | listed in 「等你处理」 and one more notification request | turn ended: reply visible on the screen (3a) | dump-state lists it and counts the request | 1.23 | <= 10 | pass |  |
| AC9 | the card listed | - | - | 1 card(s) | one claude-code/cli completed | pass | claude-code/cli completed |
| AC9 | notification requests added by the turn | before the launch | 4 s after it was listed | 1 | 1 | pass | 1 first notification(s) |
| AC9 | the card stays until the user types | listed | 4 s later, before typing | listed | listed | pass |  |
| AC9 | no longer listed in 「等你处理」 | Enter pressed in the same session | dump-state no longer lists it | 0.71 | <= 10 | pass |  |
| AC9 | handled by the new input | Enter pressed | handled entry | newInput | newInput, after Enter | pass | handled +0.43 s after Enter |

## Driver actions

- t+3.04s dump-state before the launch: 0 in 「等你处理」, 0 notification request(s)
- t+3.04s launched the CLI with the first prompt as an argument (no keys)
- t+19.08s reply marker visible on the screen
- t+31.86s typed the prompt through the screen gate and pressed Enter
- t+33.07s reply marker visible on the screen
- t+36.11s after the second reply: 0 in 「等你处理」, 1 notification request(s) in total
- t+36.72s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 3.66 | appeared | s1 | cli (cli) | running | busy | 0.25 | yes | - |
| 19.18 | change | s1 | cli (cli) | completed | idle | 0.05 | yes | 15.726 |
| 32.13 | change | s1 | cli (cli) | running | busy | 0.15 | yes | - |
| 33.68 | change | s1 | cli (cli) | completed | idle | 0.49 | yes | 1.217 |
| 36.29 | gone | s1 | cli (cli) | completed | idle | 3.09 | yes | 1.217 |
