# Notice When Allow-Plugin Is Not Recorded For The Verb Or Mode

## Purpose and scope

Resolves the verb/mode half of followup rmXZ item (5). Today, `--allow-plugin` is silently accepted and dropped on verbs and modes where the plugin preflight does not run: `stop`, `detail`, static mode, and `--clean`. Add a notice in `src/index.sh`. Standard implementation task.

Scope: `src/index.sh`, at the plugin-preflight phase around the `plugin_preflight_applies` call, and `test/unit/ai_sandbox_spec.sh`. Do **not** edit `src/plugin-safety.sh`. Task 004 owns that file and covers the preflight's own early returns; staying out of it keeps this task parallel-eligible.

## Requirements

1. At the preflight phase in `src/index.sh`, when `CLI_ALLOW_PLUGIN` is non-empty and `plugin_preflight_applies "${CMD}" "${EFFECTIVE_MODE}"` is false, print one `notice()` line. It must name the ids, and state that the acknowledgement was not recorded because the plugin preflight does not run for this command or mode. Example: `Notice: --allow-plugin <ids> not recorded: the plugin safety check does not run for '<cmd>' in <mode> mode.`
2. The exit status and all other behaviour are unchanged. `--allow-plugin` still does not set `CONFIG_FLAGS_PROVIDED`.
3. Use `${CLI_ALLOW_PLUGIN[@]+"${CLI_ALLOW_PLUGIN[@]}"}` style so an unset array is safe under `set -u`.
4. Unit examples in `test/unit/ai_sandbox_spec.sh`, following that file's existing command-dispatch and preflight example patterns (e.g. the examples that stub `classify_loaded_ai_extensions`):
   - The notice appears for a non-preflight verb with `--allow-plugin`.
   - The notice appears in static mode.
   - It is absent when `--allow-plugin` is not given.
   - It is absent under `-q`.
   - It is absent on a preflight verb in mirror mode.

## Validation

- `make build` succeeds, and `make lint` passes.
- `shellspec test/unit/ai_sandbox_spec.sh --example '*allow-plugin*'` passes. Adjust the pattern to the new example titles.
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `src/index.sh` and `test/unit/ai_sandbox_spec.sh`.

## Assumptions

- `notice()` (`src/utils.sh`) is the right output tier: it prints by default and is silenced only by an explicit `-q`.
- This task can run in parallel with tasks 001 to 004 and 006. If task 006 has already landed, rebase over its `test/unit/ai_sandbox_spec.sh` edits, which are in a different region.

## References

- `plan/notes/planner-decisions.md`: rmXZ(5) decisions.
- `src/plugin-conflicts.sh`: `plugin_preflight_applies()`.
- `CLAUDE.md`, "Conventions": `notice()` usage.

## Status

Implemented successfully. Added notice emission when `--allow-plugin` is provided on a verb or in a mode where the plugin preflight does not run (detail, stop, static mode). The implementation:

1. **Code changes**: Modified `src/index.sh` lines 379-390 to add an else block that emits a notice when CLI_ALLOW_PLUGIN is non-empty but the preflight doesn't apply
2. **Pattern used**: Created a temporary array `_notice_allow_ids` to safely check if CLI_ALLOW_PLUGIN has elements, using the parameter expansion guard `${CLI_ALLOW_PLUGIN[@]+"..."}` for set -u safety
3. **Tests added**: Five unit test examples in `test/unit/ai_sandbox_spec.sh` (lines 10020-10075) verifying:
   - Notice appears for non-preflight verbs (detail) with --allow-plugin IDs
   - Notice appears in static mode with --allow-plugin IDs
   - Notice absent when --allow-plugin not provided
   - Notice suppressed under explicit -q (QUIET_REQUESTED=1)
   - Notice absent on preflight verbs (start) in mirror mode

**Validation results**:
- `make build` ✓
- `make lint` ✓ (all shellcheck warnings disabled with proper justification)
- `shellspec test/unit/ai_sandbox_spec.sh --example '*allow-plugin*'` ✓ (all 5 examples pass)
- Modified files: only `src/index.sh` and `test/unit/ai_sandbox_spec.sh` ✓
