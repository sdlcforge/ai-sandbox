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

## Status

**Outcome:** succeeded. 2026-09-24.

**Wiring change.** `src/utils.sh:4`'s source-time line now resets `QUIET` to
the empty string (`export QUIET=`, still exported) instead of `export
QUIET=1`, so Phase 5 of `parse_options()` (`src/options.sh`) is the only
place that decides the default. Both `-z "${QUIET}"` guards in
`src/options.sh` (help early-return and Phase 5 proper) are now nounset-safe
(`-z "${QUIET:-}"`). `qecho()` and `download_tool()` now read QUIET via `[
"${QUIET:-1}" = "0" ]`, treating empty/unset/non-numeric as quiet.
`do_clean_images()`'s inverted check (`src/utils.sh`, `do_clean_images`) was
left untouched, per Requirement 3 (task 002 owns it).

**Validation summary (all green):**
- `make build`: succeeds.
- `make lint`: passes (no new shellcheck disables were needed).
- `make test.unit`: 750 examples, 0 failures (747 pre-existing + 3 new vDYY
  regression examples), run as its own invocation.
- Direct probe (sourcing `src/index.sh` with `__SOURCED__=1`, stubbing
  `docker` so `instance_exists` resolves): `parse_options foo detail` ->
  `QUIET=0`; `parse_options foo detail --json` -> `QUIET=1`; `parse_options
  foo user-exec true` -> `QUIET=1`; `parse_options foo stop` -> `QUIET=1`;
  the same `foo stop` probe with `QUIET=0` exported in the calling
  environment beforehand still yields `QUIET=1`.
- `grep -n 'QUIET' src/*.sh | grep -E '\-eq|\-ne'` -> only
  `src/utils.sh`'s `do_clean_images()` line remains (task 002's scope).
- `grep -rn 'unconditional' src/ test/ | grep -i quiet` -> no matches.

**vDYY regression coverage (`test/unit/ai_sandbox_spec.sh`, new Describe
"QUIET real source-time default (regression: vDYY)"):** three new examples
that do not pre-clear `QUIET`, unlike every pre-existing Phase-5 example.
Verified failure-then-pass directly: with `src/utils.sh`/`src/options.sh`
reverted to their pre-fix content (`git show HEAD:...`) and rebuilt, the
"detail yields QUIET=0" example failed (`expected: 0, got: 1`), the other
two passed unaffected (neither depends on the bug being present); with the
fix restored and rebuilt, all three pass. The third example ("an exported
caller QUIET=0 does not leak into a non-detail verb, end to end") drives the
real built `bin/ai-sandbox.sh` as a subprocess (`When run script`) with
`QUIET=0` exported beforehand, because this spec file's own top-level
`Include` (line 6) already runs the source-time reset once before any
example body executes, so a same-process re-source would double-source the
rollup and collide with its `readonly FORWARDING_VERBS` declaration.

**Blast radius (Requirement 7), confirmed empirically.** Ran the built
`bin/ai-sandbox.sh` twice against a stubbed `docker` (via `PATH`), once as
plain `detail` (new default `QUIET=0`) and once as `detail --quiet`
(`QUIET=1`), and diffed stdout/stderr: byte-for-byte identical in both
streams. `do_status` (`src/status.sh`) prints exclusively via plain
`echo`/`printf`, never `qecho`, and `src/status.sh`/`src/profiles.sh`
contain no `qecho` call at all, matching the investigation note's
prediction. No newly-visible noise; the fix changes no visible output for
any command.

**Comment rewording (Requirement 6).** Reworded the "unconditional QUIET=1
default" claims to point at `parse_options()` Phase 5 instead, at:
`src/claude-credentials.sh` (~551, ~796), `test/unit/ai_sandbox_spec.sh`
(~7204, ~7644, ~7994), and `test/integration/docker_proxy_dropped_profile_spec.sh`
(~68, which also now notes the site actually forces `QUIET=1` via an
explicit `--quiet` flag on top of the Phase-5 default). The task doc's other
listed sites in `test/unit/ai_sandbox_spec.sh` (~6411, ~6429, ~6438, ~6513,
~6646) were inspected and found already accurate -- each already cites
"`parse_options()` Phase 5" rather than claiming an unconditional
`src/utils.sh` default -- so they were left unchanged.

**Assumptions applied.** Used the detail-only reading of "verbose by
default" (task doc's own Assumptions section): `src/options.sh`'s own
header comment states "`detail` is the sole spelling for the status-report
verb -- there is no remaining alias or normalization step," and nothing in
the codebase suggests a broader "every command verbose by default" reading
was ever intended. No evidence for the broader reading was found; the
narrower fix was implemented as specified.

**Affected files:** `src/utils.sh`, `src/options.sh`,
`src/claude-credentials.sh`, `test/unit/ai_sandbox_spec.sh`,
`test/integration/docker_proxy_dropped_profile_spec.sh`,
`plan/phase-01-quiet-wiring/001-fix-quiet-default-wiring.md` (this file).
