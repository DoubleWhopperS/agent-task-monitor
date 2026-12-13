# Codex CLI (interactive) · ac9

- runtime version: `0.167.0`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (149 byte(s) written in this scenario)
- app engine: `atm-probe monitor --interval 2` with a new state folder, read with `atm-probe dump-state --json --match-cwd <scenario dir>` every 0.25 s; a time is taken when the dump returns

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| AC9 | turn length | turn start in the data source | completion in the data source | 19.224 | >= 10 | pass |  |
| AC9 | listed in 「等你处理」 and one more notification request | turn ended: reply visible on the screen (3a) | dump-state lists it and counts the request | 0.62 | <= 10 | pass |  |
| AC9 | the card listed | - | - | 1 card(s) | one codex/cli completed | pass | codex/cli completed |
| AC9 | notification requests added by the turn | before the launch | 4 s after it was listed | 1 | 1 | pass | 1 first notification(s) |
| AC9 | the card stays until the user types | listed | 4 s later, before typing | listed | listed | pass |  |
| AC9 | no longer listed in 「等你处理」 | Enter pressed in the same session | dump-state no longer lists it | 0.86 | <= 10 | pass |  |
| AC9 | handled by the new input | Enter pressed | handled entry | newInput | newInput, after Enter | pass | handled +0.81 s after Enter |

## Driver actions

- t+3.02s dump-state before the launch: 0 in 「等你处理」, 0 notification request(s)
- t+3.02s launched the CLI with the first prompt as an argument (no keys)
- t+25.98s reply marker visible on the screen
- t+39.40s typed the prompt through the screen gate and pressed Enter
- t+40.82s reply marker visible on the screen
- t+43.86s after the second reply: 0 in 「等你处理」, 1 notification request(s) in total
- t+44.06s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 7.10 | appeared | s1 | cli (cli) | running | task_started | 0.30 | yes | - |
| 26.53 | change | s1 | cli (cli) | completed | task_complete | 0.50 | yes | 19.224 |
| 39.84 | change | s1 | cli (cli) | running | task_started | 0.37 | yes | - |
| 41.38 | change | s1 | cli (cli) | completed | task_complete | 0.51 | yes | 1.407 |
| 43.94 | change | s1 | cli (cli) | ended | task_complete | 3.06 | no | - |
