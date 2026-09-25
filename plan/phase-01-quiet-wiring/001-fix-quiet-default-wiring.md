# Fix Quiet Default Wiring

## Purpose and scope

Resolve followup **vDYY**. Today `QUIET` is 1 for every ai-sandbox command. The cause is `src/utils.sh:4`, which runs `export QUIET=1` when the file is sourced, before `parse_options()` runs. Phase 5 of `parse_options()` (`src/options.sh`) applies the QUIET default only when `QUIET` is empty, so it never fires. As a result the `detail` command's `QUIET=0` branch is dead code, and `CLAUDE.md`'s "`status` defaults to verbose (`QUIET=0`)" is false.

This task wires the default so that Phase 5 actually decides it. The intended contract comes from the `src/options.sh:101` header comment and `CLAUDE.md`:

- **`detail`** without `--json` or `--test-check`: `QUIET=0` (verbose).
- **Every other command:** `QUIET=1`.
- **`--quiet`/`-q`:** forces `QUIET=1`.

The task also hardens every numeric `QUIET` reader against an empty value. It does not change any other command's effective verbosity.

This is novel work; no standard skill covers it. Work through the Requirements in order. The full investigation, including the blast-radius analysis, is in [the quiet investigation note](../notes/quiet-investigation.md).

## Requirements

1. **Phase 5 must decide the default.** After `parse_options` returns, with no `QUIET` pre-set by the test or caller:
   - `ai-sandbox <name> detail` yields `QUIET=0`.
   - `detail --json` and `detail --test-check` yield `QUIET=1`.
   - Every other `CMD`, including `help`, yields `QUIET=1`.
   - `-q`/`--quiet` in any accepted position yields `QUIET=1`.
2. **The caller's environment must not leak in.** A `QUIET` value exported from the caller's shell, such as `QUIET=0` or `QUIET=yes`, must not change the result, just as the current source-time assignment guarantees today. Recommended approach: change `src/utils.sh`'s source-time line to reset `QUIET` to the empty string (still exported), rather than inheriting `${QUIET:-}`.
3. **Every `QUIET` reader must be robust and non-inverted.** It must work under `set -u` and must treat an empty, unset, or non-numeric value as quiet. This covers:
   - `qecho()` (`src/utils.sh:6-8`)
   - `download_tool()` (`src/utils.sh:60`)
   - both `-z "${QUIET}"` checks in `src/options.sh` (lines 399 and 949); make them nounset-safe with `${QUIET:-}`
   - any other reader `grep -n QUIET src/*.sh` turns up

   Prefer a string comparison such as `[ "${QUIET:-1}" = "0" ]` for "verbose". **Do not touch `do_clean_images()`'s inverted check (`src/utils.sh:1556`) in this task.** Task 002 owns that fix, so each task's diff stays single-purpose. If your reader-hardening pass edits that line, keep its current (inverted) truth table exactly.
4. **Keep the existing `parse_options` unit examples passing, with their intent preserved.** This includes the ones in `test/unit/ai_sandbox_spec.sh` around lines 3344 and 3531-3549, and 3669-3783.
   - If your design resets `QUIET` inside `parse_options()`, rework the "does not consume -q/-y after a forwarding verb" example (around line 3543). It must still positively prove that `-q` after a forwarding verb is not consumed by ai-sandbox. That example currently relies on `parse_options` leaving a pre-seeded `QUIET=0` untouched.
   - If you keep the source-time-reset design, that example needs no change.
5. **Add unit regression coverage that reproduces vDYY.** Add examples to `test/unit/ai_sandbox_spec.sh` that exercise the real source-time default instead of clearing `QUIET` first. For example, run the built script as a subprocess, or re-source the relevant module inside the example. They must cover:
   - `detail` yielding `QUIET=0`
   - a non-detail verb yielding `QUIET=1`
   - an exported caller `QUIET=0` not leaking into a non-detail verb

   The existing Phase-5 examples all start with `QUIET=`, which is why they never caught the bug. At least one of the new examples must fail on the pre-fix code.
6. **Make the "unconditional default" comments accurate.** Several comments say `QUIET=1` is `src/utils.sh`'s *unconditional* default. Reword each one so it stays accurate: non-detail verbs default to `QUIET=1` via `parse_options` Phase 5. Do not change what any of these comments or the code they describe actually do. The sites are:
   - `src/claude-credentials.sh` around lines 551 and 796
   - `test/unit/ai_sandbox_spec.sh` around lines 6411, 6429, 6438, 6513, 6646, 7204, 7644, and 7994
   - `test/integration/docker_proxy_dropped_profile_spec.sh` around line 67

   Leave the stdout-leak comments in `web_search_spec.sh`, `lan_access_spec.sh`, `docker_proxy_teardown_spec.sh`, and `docker_proxy_start_drift_spec.sh` alone. Task 002 owns those.
7. **Confirm the blast radius empirically.** Record in the task's Status section what visible output, if any, `detail` gains at `QUIET=0`. Planning found no `qecho` reachable on the detail path. If you find a newly visible line that looks like noise rather than intended verbose output, report it; do not suppress it silently.
8. Do not edit `bin/ai-sandbox.sh`; it is the rollup output. Edit `src/` and run `make build`.

## Validation

- `make build` succeeds.
- `make lint` passes. Any new shellcheck disable carries an inline reason.
- `make test.unit` passes with zero failures. Run it as its own invocation, not through `make qa`.
- The new vDYY regression examples fail when run against the pre-fix `src/utils.sh`/`src/options.sh`, and pass after the fix. Record the observed failure-then-pass in the task Status.
- Probe the result directly by sourcing `src/index.sh` with `__SOURCED__=1`, stubbing `instance_exists`, and calling `parse_options`:
  - `parse_options foo detail` gives `QUIET=0`.
  - `parse_options foo detail --json`, `parse_options foo user-exec true`, and `parse_options foo stop` each give `QUIET=1`.
  - The same `foo stop` probe run with `QUIET=0` exported in the calling environment still gives `QUIET=1`.
- `grep -n 'QUIET' src/*.sh` shows no remaining unguarded numeric `-eq`/`-ne` read of `QUIET`, except the `do_clean_images()` line task 002 owns.
- `grep -rn 'unconditional' src/ test/ | grep -i quiet` returns no stale "QUIET=1 is the unconditional default" claims.

## Assumptions

- The intended contract is the one `src/options.sh:101` and `CLAUDE.md` document: only `detail` defaults to verbose. The user request loosely called it "verbose by default". Making *every* command verbose by default would be a user-visible behavior change well beyond vDYY, and this task must not do it. If you find evidence that the broader reading was intended, halt and report instead of guessing.
- `make test.integration` is not required for this task. The changed behavior is confined to `parse_options` and the `QUIET` readers, and unit tests cover it. Task 002 runs the integration suites against this task's result.

## References

- [the quiet investigation note](../notes/quiet-investigation.md): wiring analysis, blast radius, and the list of comment sites.
- `src/utils.sh:1-8, 55-68`: the source-time default, `qecho`, and `download_tool`.
- `src/options.sh:101, 356-404, 640-667, 948-967`: the QUIET flag parsing and the Phase 5 default.
- `test/unit/ai_sandbox_spec.sh`: `parse_options` QUIET examples around lines 3344 and 3531-3549, and 3660-3790.
- `CLAUDE.md`, "Conventions": the `qecho` and `status` verbosity contract.

## Checkpoint hints

- After the `src/utils.sh` and `src/options.sh` wiring change, with the unit suite green.
- After adding the vDYY regression examples.
- After the comment rewording sweep.
