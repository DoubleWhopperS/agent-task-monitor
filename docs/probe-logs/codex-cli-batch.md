# Codex CLI (interactive) · batch atm-scn-12131703b628

- runtime version: `0.167.0`; recorded 2026-12-13
- scenarios: first-long, abort, kill, permission

## Launch commands

- `CODEX_HOME=<tmp>/atm-codex-home-l79nxj9v codex --ask-for-approval on-request --sandbox read-only -c projects={"<scenario dir>"={trust_level="trusted"}} <prompt>`
- `CODEX_HOME=<tmp>/atm-codex-home-l79nxj9v codex --ask-for-approval on-request --sandbox read-only -c projects={"<scenario dir>"={trust_level="trusted"}} <prompt>`
- `CODEX_HOME=<tmp>/atm-codex-home-l79nxj9v codex --ask-for-approval on-request --sandbox read-only -c projects={"<scenario dir>"={trust_level="trusted"}} <prompt>`
- `CODEX_HOME=<tmp>/atm-codex-home-l79nxj9v codex --ask-for-approval on-request --sandbox read-only -c projects={"<scenario dir>"={trust_level="trusted"}} <prompt>`

## AC4a: guarded files (SHA-256 before and after the batch)

| file | before | after | same |
| :-- | :-- | :-- | :-- |
| `~/.claude/settings.json` | `2d38669bd8ff9864e03d3bddda9a36fe0507cc15ce250e161c2e4cfcf64317c3` | `2d38669bd8ff9864e03d3bddda9a36fe0507cc15ce250e161c2e4cfcf64317c3` | yes |
| `~/.codex/config.toml` | `f690878bdb0543d3d1247251de447ec1561d42fcd5352681945cae6e55d5a036` | `f690878bdb0543d3d1247251de447ec1561d42fcd5352681945cae6e55d5a036` | yes |
| `~/.codex/hooks.json` | `f8d65f9661623dcd889f14a70474d9b99d8aedd23fed22b945729863138db0ff` | `f8d65f9661623dcd889f14a70474d9b99d8aedd23fed22b945729863138db0ff` | yes |

## Safety checks

- PASS AC4a the three guarded files are byte-for-byte identical before and after
- PASS S.1 the run marker is in 4 session file(s) inside the temporary CODEX_HOME
- PASS S.1 the run marker is in 0 file(s) under the real ~/.codex/sessions and session_index.jsonl
- PASS S.1 all 4 codex launch command(s) carry CODEX_HOME=<temporary folder>
- PASS S.2 auth.json copy created with mode 0o600 in the system temporary directory, outside the repository and the working directory
- PASS S.2 temporary CODEX_HOME, including the auth.json copy, removed at exit
- PASS S.2 no auth.json in `git status --porcelain --ignored`
- PASS S.2 auth.json copy at the end is identical to the original (original unchanged during the batch); the copy was not written back
- PASS S.2 no auth.json value appears in the logs (5 log file(s) and the debug folder searched)

## Scenario results

- first-long: pass
- abort: pass
- kill: pass
- permission: pass
