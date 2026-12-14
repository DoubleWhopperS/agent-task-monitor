# Claude Code CLI (interactive) · batch atm-scn-12131720720a

- runtime version: `2.1.346`; recorded 2026-12-13
- scenarios: first-long, abort, kill, permission

## Launch commands

- `claude --model haiku --permission-mode manual --allowedTools Bash(sleep:*) -- <prompt>`
- `claude --model haiku --permission-mode manual --allowedTools Bash(sleep:*) -- <prompt>`
- `claude --model haiku --permission-mode manual --allowedTools Bash(sleep:*) -- <prompt>`
- `claude --model haiku --permission-mode manual --allowedTools Bash(sleep:*) -- <prompt>`

## AC4a: guarded files (SHA-256 before and after the batch)

| file | before | after | same |
| :-- | :-- | :-- | :-- |
| `~/.claude/settings.json` | `2d38669bd8ff9864e03d3bddda9a36fe0507cc15ce250e161c2e4cfcf64317c3` | `2d38669bd8ff9864e03d3bddda9a36fe0507cc15ce250e161c2e4cfcf64317c3` | yes |
| `~/.codex/config.toml` | `f690878bdb0543d3d1247251de447ec1561d42fcd5352681945cae6e55d5a036` | `f690878bdb0543d3d1247251de447ec1561d42fcd5352681945cae6e55d5a036` | yes |
| `~/.codex/hooks.json` | `f8d65f9661623dcd889f14a70474d9b99d8aedd23fed22b945729863138db0ff` | `f8d65f9661623dcd889f14a70474d9b99d8aedd23fed22b945729863138db0ff` | yes |

## Safety checks

- PASS AC4a the three guarded files are byte-for-byte identical before and after
- INFO Claude's own writes for this run (accepted by PLAN v2): 4 transcript folder(s) under ~/.claude/projects and 4 project entr(ies) in ~/.claude.json, all named after the scenario folders; scenario folders inherit trust from --claude-trusted-parent, and the claude screen whitelist has no trust dialog, so none was answered
- PASS S.2 no auth.json value appears in the logs (5 log file(s) and the debug folder searched)

## Scenario results

- first-long: pass
- abort: pass
- kill: pass
- permission: pass
