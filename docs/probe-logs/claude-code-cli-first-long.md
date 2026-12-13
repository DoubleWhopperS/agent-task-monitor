# Claude Code CLI (interactive) · first-long

- runtime version: `2.1.346`
- recorded: 2026-12-13; times are seconds after the probe started
- probe: `atm-probe watch --match-cwd <scenario dir> --interval 0.5`; aliases are per run
- input: first prompt as a command-line argument; later keys only through the screen gate (79 byte(s) written in this scenario)

## Measurements

| row | signal | start | end | value (s) | limit | result | note |
| :-- | :-- | :-- | :-- | --: | :-- | :-- | :-- |
| 3b | running, first turn of a new session | data source writes the start record | probe reports running | 0.12 | <= 5 | pass |  |
| 3b' | running, first turn (record only) | prompt submitted (CLI launched with it) | probe reports running | 0.53 | - | - |  |
| 3a | completed, first turn | reply visible on the screen | probe reports completed | 0.09 | <= 5 | pass |  |
| 3c | turn length, first turn (12 s task) | turn start in the data source | completion in the data source | 20.947 | >= 10 | pass | not a grade requirement |
| 3e | you return to the session | Enter pressed in the same process | probe reports a state other than completed | 0.5 | <= 5 | pass | new state running/busy |
| 3b | running, later turn | data source writes the start record | probe reports running | 0.49 | <= 5 | pass |  |
| 3b' | running, later turn (record only) | Enter pressed | probe reports running | 0.5 | - | - |  |
| 3a | completed, later turn | reply visible on the screen | probe reports completed | 0.51 | <= 5 | pass |  |

## Driver actions

- t+0.00s launched the CLI with the first prompt as an argument (no keys)
- t+21.29s reply marker visible on the screen
- t+25.40s idle 4 s after completion
- t+32.58s typed the prompt through the screen gate and pressed Enter
- t+43.89s reply marker visible on the screen
- t+45.06s closed the terminal (SIGHUP)

## Probe observations

lag = when the probe saw the change minus the data source's own timestamp for it.

| t (s) | event | session | entry (raw) | state | raw status | lag (s) | alive | turn (s) |
| --: | :-- | :-- | :-- | :-- | :-- | --: | :-- | --: |
| 0.53 | appeared | s1 | cli (cli) | running | busy | 0.12 | yes | - |
| 21.39 | change | s1 | cli (cli) | completed | idle | 0.02 | yes | 20.947 |
| 33.09 | change | s1 | cli (cli) | running | busy | 0.49 | yes | - |
| 44.40 | change | s1 | cli (cli) | completed | idle | 0.46 | yes | 11.342 |
| 44.91 | gone | s1 | cli (cli) | completed | idle | 0.97 | yes | 11.342 |
