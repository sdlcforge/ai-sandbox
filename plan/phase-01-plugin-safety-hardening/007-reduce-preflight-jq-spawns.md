# Reduce Preflight jq Spawns

## Purpose and scope

Resolves the efficiency half of followup mp7a. It reduces the number of `jq` processes `src/plugin-safety.sh` spawns per start-like verb, with no change in behaviour. This task runs last among the `src/plugin-safety.sh` tasks, so it optimises the final code. Standard implementation (refactor) task.

Scope: `src/plugin-safety.sh` only. Specs change only if a test double depends on an internal helper that is removed. Any such change is called out.

## Requirements

1. **Baseline first.**
   - Count the `jq` spawns for one `classify_loaded_ai_extensions` (six-column form) plus `check_plugin_safety` run. Use a representative fixture `HOME` with 10 enabled plugins: a mix of safe, unknown, allowed, and one denied. It must include `~/.claude.json` with user and per-project MCP servers, and `installed_plugins.json` and `known_marketplaces.json`.
   - Count via a PATH-shimmed `jq` wrapper that logs each call, or similar, and record wall time.
   - Do this in a scratch location. Commit no benchmark harness unless it is small and useful.
2. **Reductions.** Implement each of these where it is behaviour-preserving:
   - Resolve every plugin's `installPath` in one `jq` pass over `installed_plugins.json`, not one call per plugin.
   - Merge the `~/.claude.json` queries (user MCP servers, per-project MCP servers, and the validity check) into one pass.
   - Hoist loop-invariant lists out of per-plugin loops: denylist and allowlist keys, the official-marketplace verification result, and marketplace `source` lookups added by task 001.
   - Fold the per-file validity pass (`_ps_valid_json_file`) into the enumeration parses where that keeps the "warn exactly once per malformed file" behaviour and the exact warning text.
3. **Behaviour must be identical:** classifier output (five- and six-column), stderr warnings, the order of lines, and every preflight outcome. Keep `set -u` safety and shellcheck cleanliness.
4. **After the change,** re-measure with the same fixture. Report the before and after `jq` counts and wall times in the task report.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/plugin_safety_spec.sh` and `shellspec test/unit/plugin_preflight_spec.sh` pass unchanged.
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `src/plugin-safety.sh`, or also named spec files, with the reason stated.
- The report states the before and after `jq` spawn counts; the after count is lower.

## Assumptions

- Tasks 001 to 004 have landed. Their new jq usage (marketplace source lookup, key column, allowlist `installPath` shape) is part of what this task optimises.

## References

- `plan/notes/planner-decisions.md`: the mp7a jq reduction decision.
- Followup mp7a text: roughly 16 fixed spawns plus 3 to 5 per plugin.

## Status

- Outcome: succeeded (2026-09-29).
- Files: `src/plugin-safety.sh` only (no spec changes; no spec references the removed internal helper `_ps_valid_json_file`).
- Measurement (scratch harness, PATH-shimmed `jq` logging each call; fixture `HOME` with 10 enabled plugins: safe, unknown, allowed, official-marketplace allowed, one denied; `~/.claude.json` with user and per-project MCP servers; project `.mcp.json`; `installed_plugins.json`; `known_marketplaces.json`):

  | | before | after |
  |---|---|---|
  | `jq` spawns, `classify_loaded_ai_extensions --with-key` | 33 | 15 |
  | `jq` spawns, `check_plugin_safety` (includes one classify) | 34 | 16 |
  | wall time per (classify + check), mean of 10 runs, real `jq` | ~366 ms | ~250 ms |

  Wall times are noisy; the spawn counts are exact.
- Reductions: every input file is now read by exactly one `jq` (validity plus data): `_ps_scan_settings`, `_ps_scan_mcp_file`, `_ps_scan_claude_json` (user, `projects[root]` and `projects[$PWD]` MCP servers in one pass), `_ps_scan_installed` (all `installPath`s in one pass, served by `_ps_install_path`), `_ps_scan_known_marketplaces` (official-marketplace verdict computed once). The remaining per-plugin spawn is the `plugin.json` capability read.
- Behaviour check: output and stderr of `classify_loaded_ai_extensions` (five- and six-column), `check_plugin_safety` and `plugin_safety_would_refuse` were diffed against the pre-change code over 29 scenarios (malformed, empty, multi-document and non-object files, git-root subdirectory, profile plugins, odd `installPath` shapes, official-marketplace verification cases): identical.
