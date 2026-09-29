# Replace Inline Allow-Plugin Notice Tests

## Purpose and scope

Phase 01 review finding (major, correctness): the examples added for the `--allow-plugin` "not recorded" notice (block `command dispatch: --allow-plugin notice when preflight does not apply` in `test/unit/ai_sandbox_spec.sh`) call an inline copy of the logic (`test_notice_logic`) rather than `src/index.sh`, so breaking the real code leaves them green. The `start`/mirror example's negative assertion also can never fail because it asserts text the real message never contains. Standard implementation task.

Scope: `test/unit/ai_sandbox_spec.sh` (and `src/index.sh` only if needed to make the notice testable, keeping behaviour identical).

## Requirements

1. Delete `test_notice_logic` and rewrite the examples to drive the real code path, using the spec's existing pattern of running the built script (`When run script "$PWD/bin/ai-sandbox.sh" ...`, around lines 4099 and 7825) with the docker and instance stubs the dispatch examples already use. Read `src/index.sh` around the notice (the `else` branch after the `plugin_preflight_applies` check) to see the exact message.
2. Cover: `detail` or `stop` with `--allow-plugin x` prints the notice; a static-mode start (`start --clean`, or whichever mode makes `plugin_preflight_applies` false) prints it; `-q` suppresses it; `start` in mirror mode where the preflight applies does not print it (assert on a substring the real message contains, for example `not recorded`, and confirm the assertion can fail by checking it against the real output of a positive case).
3. Remaining behaviour is unchanged. If the built script cannot be run in the spec without `make build`, follow how neighbouring examples handle that.
4. Do not touch the region of the file holding the `--force` examples.

## Validation

- `make build` succeeds, and `make lint` passes (separate invocations).
- `shellspec test/unit/ai_sandbox_spec.sh --example '*allow-plugin*'` passes. Use `--example`, not `-e`.
- Temporarily breaking the notice in `src/index.sh` (comment out the `notice` call) and rebuilding makes the positive examples fail. Restore it afterward and say in the report that you checked.
- `make test.unit` passes.
- `git diff --stat -- . ':!plan'` touches only `test/unit/ai_sandbox_spec.sh` (plus `src/index.sh` only if required).

## Status

- Outcome: succeeded (2026-09-29).
- Replaced the inline `test_notice_logic` examples in `test/unit/ai_sandbox_spec.sh` with examples that run the built script (docker/security/ssh mocks): `stop`, `detail`, and `fix-ssh --clean` print the notice; no `--allow-plugin` and `-q` do not; `fix-ssh` in mirror mode (preflight applies) prints neither the notice nor `does not run for`.
- Validation: lint, `--example '*allow-plugin*'` (13 pass), and `make test.unit` run; commenting out the `notice` call in `src/index.sh` made the three positive examples fail, and it was restored.
