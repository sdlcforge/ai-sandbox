# Capability Classifier

## Purpose and scope

Build the pure scan-and-classify layer for the capability-based plugin preflight in a new module, `src/plugin-safety.sh`. This task covers only classification. It does not change the preflight decision, add CLI flags, or change the refusal output. No standard skill covers this; implement it directly under the project's bash conventions (`CLAUDE.md`).

## Requirements

1. Create `src/plugin-safety.sh` (with the `# shellcheck shell=bash` header) and add `source ./plugin-safety.sh` to `src/index.sh` right after `source ./plugin-conflicts.sh`.
2. Implement the scan sources, the precedence rules, the item ids, the capability markers, the class rules, the allowlist and denylist (with official-marketplace verification), the shared-state path derivation, and the tab-separated output format, all exactly as specified in [preflight design](../notes/preflight-design.md). The public entry point is `classify_loaded_ai_extensions`, which takes no arguments and reads `HOME`, `PWD`, `XDG_CONFIG_HOME`, `NO_ISOLATE_CONFIG` and `AI_SANDBOX_PLUGINS`.
3. Split the logic into small functions so each can be tested with fixture directories. At minimum:
   - enumerate loaded plugins (`name@marketplace` plus source label),
   - resolve `installPath`,
   - detect capabilities for a plugin directory,
   - apply the allow and deny lists,
   - list shared paths,
   - enumerate standalone MCP servers and hooks blocks.
4. Use `jq` for JSON. `jq` is already a required host tool for the verbs the preflight gates; confirm this against the host-tool preflight table in `src/index.sh`. Wrap every `jq` read so malformed JSON prints one `Warning: plugin-safety: could not parse <file>; skipping` line to stderr and the scan continues.
5. Define the allowlist and denylist as bash arrays near the top of the module, holding full `plugin@marketplace` keys. Give every entry a rationale comment, taken from the design note. The V1 denylist is exactly `claude-mem@thedotmack`. Match on plugin and marketplace together, never on the bare name, for both lists. A `claude-mem` plugin from any other marketplace is not denied by name; it is classified by capabilities.
6. Leave the existing `_classify_host_ai_processes` and `gather_plugin_conflicts` in `src/plugin-conflicts.sh` untouched. Add one exported helper, `plugin_worker_matches <name> <installPath>`, or document how task 003 should decide whether a `worker` line belongs to a denied plugin. The helper must use the existing identity rules (identity under the installPath or the plugin cache directory, or basename equal to the name). It must not use substring matching (see the `CLAUDE.md` conventions bullet on host AI-process matching).
7. Add `test/unit/plugin_safety_spec.sh` in the style of `test/unit/plugin_preflight_spec.sh`:
   - `Include "$PWD/bin/ai-sandbox.sh"`,
   - a temporary `HOME` in `Before`/`After`,
   - fixture plugin trees built inline under `$HOME`.

   Cover at least:
   - a declarative-only plugin (`safe`),
   - a hooks-only plugin, an `.mcp.json` plugin, a `plugin.json` `mcpServers` plugin, and a `bin/` plugin (each `unknown` with the right capability),
   - an allowlisted official plugin, both with and without the verifying `known_marketplaces.json` entry,
   - `claude-mem@thedotmack` (`denied`),
   - `claude-mem` under a different marketplace (not `denied`; classified by capabilities, `unknown` when it has runtime capabilities, with `~/.claude-mem` still listed as a shared path),
   - a plugin enabled at user level and disabled at local level (not listed),
   - a missing `installPath` (`unknown`, `unreadable`),
   - a profile-declared plugin that is not installed,
   - a user `mcpServers` entry, a project `.mcp.json` entry, and a `projects[$PWD]` entry in `~/.claude.json`,
   - a user and a project `hooks` block,
   - shared-path output with and without `NO_ISOLATE_CONFIG=true`,
   - a malformed settings file (warning, scan continues),
   - no sources at all (empty output, success).

## Validation

- `make build` succeeds, and `grep -n 'source ./plugin-safety.sh' src/index.sh` shows the line after the `plugin-conflicts.sh` source.
- `make lint` passes with no new shellcheck disables, or only disables with inline reasons.
- `shellspec test/unit/plugin_safety_spec.sh` passes, and so does `make test.unit` as a whole.
- `git diff --stat -- src/plugin-conflicts.sh` shows no changes, unless the optional helper from requirement 6 was put there. If it was, the diff is additions only.
- Manual smoke check: `bash -c 'set -euo pipefail; __SOURCED__=1 source bin/ai-sandbox.sh; classify_loaded_ai_extensions'` runs against the real host and prints one line per loaded item without error. Do not paste the output into the report.

## Metadata

architectural_impact: true

## Assumptions

- The Claude Code plugin manifest markers listed in the design note are the full set of runtime capabilities worth detecting for V1. If you find another documented runtime marker (for example a new `plugin.json` key that runs a process), add it as a capability and mention it in the report.
- `enabledPlugins` values are booleans keyed by `name@marketplace`. Treat any value other than `true` as not enabled.

## References

- [Preflight design](../notes/preflight-design.md): the binding contract.
- [Mirror mode shared state](../notes/mirror-mode-shared-state.md): where the shared paths come from.
- `src/utils.sh` `list_installed_plugins` and `list_installed_plugin_paths` (near the end of the file): existing manifest readers to reuse or mirror.
- `src/plugin-conflicts.sh`: the existing process matcher (do not loosen it).
- `test/unit/plugin_preflight_spec.sh`: test style reference.

## Checkpoint hints

- After the scan functions and their tests pass.
- After classification and shared-path output and their tests pass.

## Status

- Outcome: succeeded (2026-09-28).
- Validation: `make build` ok and `source ./plugin-safety.sh` follows `plugin-conflicts.sh` in `src/index.sh`; `make lint` clean (no new disables); `shellspec test/unit/plugin_safety_spec.sh` 40 examples, 0 failures; `make test.unit` 993 examples, 0 failures; `src/plugin-conflicts.sh` unchanged; real-host smoke run exited 0.
- Files: `src/plugin-safety.sh`, `src/index.sh`, `test/unit/plugin_safety_spec.sh`.
- Decisions: shared `~/.config/<name>` uses the fixed `$HOME/.config` (the mounted path), not `XDG_CONFIG_HOME`. A bare profile plugin name resolves to the first installed key of that name, else stays bare (never matches a list). `plugin_worker_matches <name> <installPath>` lives in `src/plugin-safety.sh`, reads `PID COMMAND` lines on stdin and prints matching worker lines with no PID exclusion (task 003 passes its own filtering). No extra capability markers added beyond the design note.
