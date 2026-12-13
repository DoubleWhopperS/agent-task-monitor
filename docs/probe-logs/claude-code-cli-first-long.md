# Claude Code CLI (interactive) · first-long

- runtime version: `2.1.346`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (79 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 3b | running, first turn of a new session | data source writes the start record | probe reports running | 0.51 | <= 5 | pass |  |
| 3b' | running, first turn (record only) | prompt submitted (CLI launched with it) | probe reports running | 1.05 | - | - |  |
| 3a | completed, first turn | reply visible on the screen | probe reports completed | 0.52 | <= 5 | pass |  |
| 3c | turn length, first turn (12 s task) | turn start in the data source | completion in the data source | 18.963 | >= 10 | pass | not a grade requirement |
| 3e | you return to the session | Enter pressed in the same process | probe reports a state other than completed | 0.17 | <= 5 | pass | new state running/busy |
| 3b | running, later turn | data source writes the start record | probe reports running | 0.16 | <= 5 | pass |  |
| 3b' | running, later turn (record only) | Enter pressed | probe reports running | 0.17 | - | - |  |
| 3a | completed, later turn | reply visible on the screen | probe reports completed | 0.13 | <= 5 | pass |  |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+19.42s reply marker visible on the screen
- t+23.95s idle 4 s after completion
- t+32.53s typed the prompt through the screen gate and pressed Enter
- t+35.13s reply marker visible on the screen
- t+35.90s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 0.54 | appeared | s1 | cli (cli) | idle | idle | 0.10 | yes | - |
| 1.05 | change | s1 | cli (cli) | running | busy | 0.51 | yes | - |
| 19.93 | change | s1 | cli (cli) | completed | idle | 0.43 | yes | 18.963 |
| 32.71 | change | s1 | cli (cli) | running | busy | 0.16 | yes | - |
| 35.27 | change | s1 | cli (cli) | completed | idle | 0.08 | yes | 2.646 |
| 35.78 | gone | s1 | cli (cli) | completed | idle | 0.59 | yes | 2.646 |
