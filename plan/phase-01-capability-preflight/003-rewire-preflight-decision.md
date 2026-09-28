# Rewire Preflight Decision

## Purpose and scope

Replace the host-process-based refusal in `check_host_plugin_conflicts` with the capability-based decision matrix. Unknown items now produce a warning and the command proceeds. Refusal happens only for denylisted items that have a live host writer. Acknowledgements are honoured and recorded. Bring `detail --test-check` into line with the new semantics. This resolves followup fUDV: a host claude that invokes ai-sandbox, as Flow sandbox mode does, no longer blocks `instances create` or `fix-ssh` unless a denylisted plugin is loaded.

## Requirements

1. Implement `check_plugin_safety` in `src/plugin-safety.sh` following the decision matrix in [preflight design](../notes/preflight-design.md). Point the `src/index.sh` preflight phase at it: keep `plugin_preflight_applies` and the `AI_SANDBOX_EXIT_PRECONDITION` exit, and update the phase comment. Either remove `check_host_plugin_conflicts` from `src/plugin-conflicts.sh` or reduce it to a thin wrapper; do not keep two decision paths.
2. Order of operations:
   1. If `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`, print the existing `qecho` skip line and skip. This is the single whole-preflight bypass. `--force` no longer exists, so there is no deprecation warning and no `AI_SANDBOX_FORCE_USED` marker.
   2. Apply the staged-home skip, unchanged (label `plugin-preflight`).
   3. Run `classify_loaded_ai_extensions`.
   4. Record the `CLI_ALLOW_PLUGIN` ids with `record_plugin_acknowledgements`.
   5. Compute the acknowledged set: the store contents plus `CLI_ALLOW_PLUGIN`.
   6. If any item is `denied`, call `gather_plugin_conflicts`. A live writer is any `claude` line, or a `worker` line that belongs to a denied plugin under the task 001 helper. With a live writer, print the refusal and return nonzero. Without one, print the denied-item warning.
   7. Warn about `unknown` items that are not acknowledged.
   8. Under `-v`, list the safe and allowed items with `qecho`.
3. Warning and refusal text must contain the elements the design note requires: the safe and allowed list, each flagged item with its capabilities and shared paths, the exact risk sentence, and the remedy line naming `--allow-plugin` and the store path (no mention of `--force`). Build the text with `printf` to stderr, so it is not suppressed by `-q`. Nothing goes to stdout.
4. `src/status.sh` `do_status`, `STATUS_TEST_CHECK` branch: keep the skip-env and staged-home handling. Replace `has_plugin_conflicts && return 1` with a silent evaluation of the same refusal condition: some item is `denied` and a live writer exists. Factor the condition into a function in `src/plugin-safety.sh` that both callers share, for example `plugin_safety_would_refuse`, so the preflight and `--test-check` cannot drift apart. Leave the human and `--json` output paths unchanged.
5. Leave `kill-local-ai` and `gather_plugin_conflicts` behaviour unchanged.
6. Tests, in `test/unit/plugin_preflight_spec.sh`:
   - Replace the "refusal and skip" examples with a decision-matrix suite. Stub `classify_loaded_ai_extensions`, `gather_plugin_conflicts` and `home_differs_from_canonical_system_home` in the same way the existing examples stub the gatherer.
   - Cover:
     - everything safe, with a host claude present (success, silent, no gather call),
     - an unknown item that is not acknowledged (success, warning includes the risk sentence and the id),
     - an unknown item acknowledged through the store,
     - an unknown item acknowledged through `CLI_ALLOW_PLUGIN` (success, no warning, id recorded in the store),
     - a denied item with a host claude (failure, refusal names the item and the PID),
     - a denied item with a matching worker only (failure),
     - a denied item with an unrelated worker only (success with warning),
     - a denied item with no writer (success with warning),
     - an acknowledged denied item with a host claude (still failure),
     - `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` (skips silently apart from the `qecho` line, including with a denied item and a live writer),
     - a plugin named `claude-mem` from a marketplace other than `thedotmack` is not refused (it is not `denied`),
     - the staged-home skip,
     - stdout empty in every case.
   - Add `detail --test-check` examples, where the existing unit suite has `do_status` coverage: exit 1 only for a denied item with a live writer.
   - Keep the existing `plugin_preflight_applies` and `_classify_host_ai_processes` examples.

## Validation

- `make build`, `make lint` and `make test.unit` pass, each run separately.
- `grep -n 'check_host_plugin_conflicts' src/` shows no remaining independent decision path. Only a wrapper, if you kept one, or no hits.
- `grep -rn 'check_host_plugin_conflicts\|has_plugin_conflicts' test/unit` hits only tests that still apply.
- Manual check in mirror mode, on the real host, run from a shell inside a live host claude session:
  - `./bin/ai-sandbox.sh -v detail --test-check; echo $?` prints `0` when no denylisted plugin is enabled.
  - Where Docker is available, `./bin/ai-sandbox.sh instances create <tmpname>` is not refused by the preflight. If creation is not feasible in the agent session, state that in the report rather than skipping silently.
- `test/integration` is not required. If you run `make test.integration`, report the result.

## Metadata

architectural_impact: true

## Assumptions

- Tasks 001 and 002 have landed: `classify_loaded_ai_extensions`, the store functions, and `CLI_ALLOW_PLUGIN` all exist, and `--force` has been removed.
- Warnings are printed on every gated invocation, including `start` or `enter` of an already-running container, until acknowledged. Suppressing warnings on re-entry is not required.

## References

- [Preflight design](../notes/preflight-design.md): the decision matrix, warning and refusal text, and live-writer definition.
- [Mirror mode shared state](../notes/mirror-mode-shared-state.md): the reasoning behind "shared path, not concurrency".
- `src/index.sh`: the "plugin-conflict pre-flight" phase block.
- `src/status.sh` `do_status`: the `STATUS_TEST_CHECK` branch.
- `src/plugin-conflicts.sh`: the current decision function to replace.
- `test/unit/plugin_preflight_spec.sh`: the existing stubbing pattern.

## Checkpoint hints

- After `check_plugin_safety` and the `index.sh` rewire, with the decision-matrix tests passing.
- After the `status.sh` `--test-check` alignment and its tests.

## Status

- Outcome: succeeded (2026-09-28).
- Validation: `make build`, `make lint`, `make test.unit` each pass (1053 examples, 0 failures). No `check_host_plugin_conflicts` or `has_plugin_conflicts` references remain in `src`, `test` or `docs`. Manual check from inside a live host claude session: `./bin/ai-sandbox.sh -v detail --test-check` printed exit 0 (no denylisted plugin enabled); the real preflight warned about `hooks:user` and `mcp:flow-mcp` and proceeded. `instances create` was not run (it would build and start a real container); the preflight was exercised directly instead. `make test.integration` was not run.
- Files: `src/plugin-safety.sh` (`check_plugin_safety`, `plugin_safety_would_refuse`, shared `_ps_refusal_condition`), `src/plugin-conflicts.sh` (decision function and `has_plugin_conflicts` removed), `src/index.sh`, `src/status.sh`, `test/unit/plugin_preflight_spec.sh`, `test/unit/ai_sandbox_spec.sh`, `docs/architecture.md` (function-name references), three integration spec comments.
