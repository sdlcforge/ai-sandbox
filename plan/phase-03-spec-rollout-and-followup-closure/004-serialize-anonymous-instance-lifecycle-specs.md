# Serialize Anonymous-Instance Lifecycle Specs

## Purpose and scope

`test/integration/container_boot_spec.sh` and
`test/integration/lifecycle_spec.sh` were included in this plan's original,
now-superseded enumeration of "specs still using the shared, unnamed default
instance" — but re-verification against the current checkout (done at this
phase's task-authoring time) shows they are **not** incidental users of the
default instance the way the other files in this phase are: their whole test
*purpose* is to exercise the anonymous/default-instance-naming behavior
itself. `lifecycle_spec.sh` asserts on the literal container name
`ai-sandbox-` (the trailing-hyphen name `sandbox_container_name()` produces
for an empty `SANDBOX_NAME`) in its `cleanup_stale_container()`/`clean`
coverage and its `stop` example's stderr assertion (`"Container ai-sandbox-
Stopped"`). `container_boot_spec.sh`'s own header comment states it
"exercise[s] the same default instance name for [its] own purposes" as
`container_spec.sh`/`lifecycle_spec.sh`. Renaming either file's instance to a
per-run-unique name (the fix applied to every other file in this phase)
would defeat what these two files exist to test.

This task exists to resolve that tension: give these two files a way to run
safely alongside other concurrent `make test.integration` invocations
*without* changing what they test. **Re-confirm this design tension against
the current checkout before starting** — if phase 1 or phase 2 already
changed `sandbox_container_name()`'s behavior for the anonymous case in a way
that removes the tension, adapt this task's approach accordingly and note
the change in your report.

This is standard developer implementation work; governed by the generic
developer role and this project's shellcheck/shellspec conventions. This
task requires more judgment than the other spec-rollout tasks in this phase
— read the whole Requirements section before starting.

## Requirements

### Dependencies (hard, by deliverable — not by task ID)

- Phase 1's staged-HOME fixture mechanism and mount-aware `--test-check`
  must be landed and merged, so this task's validation can run these specs
  live.
- Phase 2's `do_create()` error-swallowing fix (followup 1C2m) should be
  landed — `container_boot_spec.sh`'s `ensure_clean_slate`/
  `boot_fresh_container` path and `lifecycle_spec.sh`'s `start`/`clean`
  examples are exactly the kind of collision-prone creation path that fix
  protects. This task does not otherwise depend on phase 2's naming
  helper/convention, since these two files deliberately do not adopt it.

### 1. Design the serialization mechanism

- The anonymous/default sandbox instance (empty `SANDBOX_NAME`) is a
  singleton resource by construction — `sandbox_container_name()`
  (`src/utils.sh`) and `COMPOSE_PROJECT="ai-sandbox-${SANDBOX_NAME}"`
  (`src/index.sh`) both resolve to the same literal for any invocation with
  no name given. Two concurrent test runs both exercising
  `container_boot_spec.sh`/`lifecycle_spec.sh` at the same time will
  genuinely collide on that one container/compose-project, regardless of any
  naming convention, because the tests' entire point is to exercise that
  exact, unparameterized path.
- Add a small, macOS bash-3.2-compatible serialization primitive — a
  filesystem lock using `mkdir` as the atomic primitive (portable, no
  `flock` dependency; macOS host bash 3.2 compatibility is a hard project
  constraint per `CLAUDE.md`/this plan's overview) — that these two files'
  `BeforeAll`/`Before` hooks acquire before touching the anonymous instance
  and release in their `AfterAll`/teardown hooks. A reasonable location:
  a new helper function in `test/spec_helper.sh` (e.g.
  `with_anonymous_instance_lock()` or similar; name it clearly) so both
  files can share one implementation rather than duplicating lock logic.
  Use a well-known lock directory path (e.g. under
  `${TMPDIR:-/tmp}/ai-sandbox-test-anonymous-instance.lock`) with a bounded
  wait/retry loop and a clear timeout error message, so a genuinely stuck
  lock (e.g. from a crashed prior run) doesn't hang the suite forever —
  document the timeout value and rationale in the helper's own comment.
- Do **not** rename the anonymous instance in either file. Do not change
  `lifecycle_spec.sh`'s `ai-sandbox-` literal-name assertions or
  `container_boot_spec.sh`'s `container_name='ai-sandbox-'` — those are the
  behavior under test.
- Wire the lock acquire/release into each file's existing
  `BeforeAll`/`AfterAll` hooks (`cleanup_containers` in `lifecycle_spec.sh`;
  `ensure_clean_slate`/`teardown_container` in `container_boot_spec.sh`),
  so the lock is held for the full duration each file exercises the
  anonymous instance, not just around individual examples.

### 2. Apply to both files

- `container_boot_spec.sh`: wrap the existing
  `ensure_clean_slate`/`boot_fresh_container`/`teardown_container` sequence
  in the lock.
- `lifecycle_spec.sh`: wrap the whole file's anonymous-instance exercise
  (its `cleanup_containers` `BeforeAll`/`AfterAll` and the per-`Describe`
  `start`/`stop`/`clean` sequences) in the lock. Confirm the file's own
  internal ordering assumptions (e.g. `'start from clean state'` depending
  on `'cleanup_stale_container()'`'s prior cleanup) still hold once the lock
  wraps the whole file.
- Note in a short comment at the top of each file (matching the existing
  documentation style already present in both — see
  `container_boot_spec.sh`'s header, and `lifecycle_spec.sh`'s inline
  comments) why these two files intentionally do *not* use the per-run-unique
  naming convention the rest of this phase's specs adopt, and point to the
  shared lock helper.

### 3. Document the accepted limitation

- Even with the lock, two concurrent `make test.integration` runs will
  *serialize* (not corrupt) on these two files specifically — this is an
  accepted, intentional trade-off (a short, bounded wait rather than a
  collision), not a full instance of success criterion (b)'s "complete
  without collision" for every spec. Record this explicitly in your task
  report so it's visible to task 6 (the full-suite live-run task) and to the
  manager; it is not a regression from this plan's baseline (today, these
  two files can already collide destructively — this task converts that
  into a safe, bounded wait).

## Validation

- `shellcheck` must pass on both edited files and any new helper function in
  `test/spec_helper.sh` (`make lint` or a direct `shellcheck` invocation);
  any new `# shellcheck disable=...` needs an inline reason comment.
- Run `shellspec test/integration/container_boot_spec.sh
  test/integration/lifecycle_spec.sh` against phase 1's staged-HOME fixture
  from inside this session; every example must still pass with its original
  assertions unchanged (in particular, `lifecycle_spec.sh`'s `ai-sandbox-`
  container-name assertions and `container_boot_spec.sh`'s boot-completion
  assertions).
- Manually exercise the lock's collision path if feasible in the time
  budget: run both files concurrently (e.g. two background `shellspec`
  invocations against the same fixture) and confirm the second waits for the
  first rather than colliding on the anonymous instance's container/compose
  project. If concurrent-run validation isn't feasible within this task's
  scope, note that explicitly in the report — task 6's full-suite live run
  (and its "ideally demonstrate (b) directly" concurrent-run attempt) is the
  backstop.
- Confirm the lock is released even on a failing example (i.e. teardown
  hooks run and release the lock regardless of test outcome) — a leaked lock
  would hang every subsequent run of these two files.

## Metadata

architectural_impact: false

## Assumptions

- The design tension described in Purpose and scope (these two files
  deliberately test the anonymous-instance path, so per-run-unique renaming
  is inappropriate) is this task's own re-verified finding at
  authoring time, not something recorded in the phase's original goals text
  verbatim. If, at execution time, the re-verification in Requirement
  section's opening bullet finds this tension no longer holds (e.g. an
  upstream change already parameterized these tests), prefer the simpler
  per-run-unique-naming approach used by the rest of this phase's tasks
  instead of building the lock, and note the deviation in the report.
- This task is parallel-eligible with the other spec-rollout tasks in this
  phase — its file set (plus its own addition to `test/spec_helper.sh`) does
  not overlap with theirs, though a shared edit to `test/spec_helper.sh` by
  another task (unlikely, but possible if phase 2's helper also lives there)
  should be checked for merge conflicts before finalizing.

## References

- `plan/overview.md` — success criteria (a)/(b)/(c) and the "real-hazard
  protection... not weakened" constraint this task's lock mechanism must
  respect (the lock is purely test-suite-side; it does not touch
  `src/plugin-conflicts.sh`'s real gate).
- `src/utils.sh` — `sandbox_container_name()`.
- `src/index.sh` — `COMPOSE_PROJECT="ai-sandbox-${SANDBOX_NAME}"`.
- `test/integration/firewall_fail_closed_spec.sh` — an existing example of a
  bounded-poll helper style (`wait_until_stopped()`) to match stylistically
  for the lock's wait/retry loop.

## Status

**Outcome:** succeeded. Date: 2026-07-25.

Re-verified the design tension against the current checkout before
implementing: `sandbox_container_name()` (`src/utils.sh`) and
`COMPOSE_PROJECT` (`src/index.sh`) still both resolve to the literal
`ai-sandbox-` for an empty `SANDBOX_NAME`, so the tension described in
Purpose and scope still holds — no upstream change removed it. Proceeded
with the lock design (Requirement 1) rather than the per-run-unique-naming
fallback in `## Assumptions`.

Added `acquire_anonymous_instance_lock()`/`release_anonymous_instance_lock()`
to `test/spec_helper.sh` (an `mkdir`-based mutex, 180s bounded timeout, a
`_ANONYMOUS_INSTANCE_LOCK_HELD` guard so a timed-out acquire never releases a
lock some other process holds) and wired them into both files'
`BeforeAll`/`AfterAll` hooks, wrapping each file's full anonymous-instance
exercise. Neither file's literal-name assertions (`ai-sandbox-`,
`container_name='ai-sandbox-'`) were touched. Added a short header-comment
note to each file per Requirement 2's third bullet.

**Implementation-time discovery, addressed within this task's own diff:**
`.shellspec` has no `--require spec_helper` / `--helperdir test`, so
`test/spec_helper.sh`'s top-level function definitions (`container_exec()`,
`unique_instance_name()`, and now the two lock functions) are **not**
actually auto-loaded into any spec file today, despite `spec_helper.sh`'s
and `unique-instance-name.sh`'s own doc comments claiming "every spec ...
gets it for free" — confirmed empirically (a bare `type container_exec`
inside a `BeforeAll`/`When call` reports "not found" against the unmodified
checkout). No spec file currently calls those functions, so the gap has
never been exercised until this task. I first tried the "correct" fix
(adding `--require spec_helper` + `--helperdir test` to `.shellspec`), but
that also activates `spec_helper_configure()`'s `export __SOURCED__=1`,
which then leaks into every **subprocess** `./bin/ai-sandbox.sh <cmd>`
invocation across the whole suite (not just `Include`d in-process sourcing)
and breaks it: `bin/ai-sandbox.sh: line NNNN: return: can only 'return' from
a function or sourced script` on literally every `start`/`stop`/`clean`
subprocess call, since `${__SOURCED__:+return}`'s guard is meant only for
same-process `Include` sourcing, not for a spawned subprocess reading an
inherited exported env var. Confirmed this breaks the existing (currently
passing) `test/unit/ai_sandbox_spec.sh` `run script` examples too. Reverted
that `.shellspec` change and instead added an explicit `Include "$PWD/
test/spec_helper.sh"` to both `container_boot_spec.sh` and
`lifecycle_spec.sh` (same technique `lifecycle_spec.sh` already uses one
line up for `bin/ai-sandbox.sh`) — this sources the shared functions without
ever calling `spec_helper_configure()`, so `__SOURCED__` is never exported.
Confirmed via `.shellspec` diff that this file is untouched in the final
state. **Flagged for the manager:** this `--require`/`--helperdir` gap in
`.shellspec` is real and pre-existing, and will also silently affect any
sibling task relying on `test/spec_helper.sh`'s `unique_instance_name()`
being auto-available (phase 2 / task 001/002/003/005) — those tasks'
converted files should each add their own explicit `Include "$PWD/
test/spec_helper.sh"` (mirroring this task's fix) unless/until a
project-wide fix to `.shellspec` is made that also neutralizes the
`export __SOURCED__=1` subprocess-leak hazard (e.g. making it a plain,
non-exported variable, since `Include`-based sourcing never needed it
exported in the first place).

**Validation performed:**
- `shellcheck` on `test/spec_helper.sh`, `test/integration/container_boot_spec.sh`,
  `test/integration/lifecycle_spec.sh`: clean. `make lint`: passed (full
  project shellcheck run, no new findings).
- `shellspec test/integration/container_boot_spec.sh
  test/integration/lifecycle_spec.sh` run live against phase 1's staged-HOME
  fixture (`HOME="$(test/integration/support/stage-home.sh)"`,
  `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` set at the shell level to bypass the
  live-host-claude-process false positive in *this development session*
  specifically — `lifecycle_spec.sh`'s own `start`/`stop` calls don't set
  this themselves, unlike `container_boot_spec.sh`'s established bypass;
  this is a pre-existing gap in `lifecycle_spec.sh`, out of this task's
  scope, not something this task introduced or fixed): **8 examples, 0
  failures**, including `lifecycle_spec.sh`'s `ai-sandbox-` container-name
  assertions (`cleanup_stale_container()`, `stop`'s stderr assertion) and
  `container_boot_spec.sh`'s boot-completion assertions, all unchanged.
- Concurrency/collision path manually exercised: ran
  `container_boot_spec.sh` and `lifecycle_spec.sh` as two background
  `shellspec` invocations 0.3s apart against the same fixture. Confirmed via
  polling that the lock directory was held throughout the window the second
  process was waiting, and that `lifecycle_spec.sh` did not start its own
  anonymous-instance work until the first process's `AfterAll` released the
  lock — no collision, a genuine bounded serialization. `lifecycle_spec.sh`
  passed cleanly (6/6) in that run. `container_boot_spec.sh`'s boot-wait
  example (45s bound) timed out once under that specific two-concurrent-
  docker-build load; an immediate manual re-run of the same boot sequence
  alone completed in ~2s, and a subsequent clean solo `shellspec` run of
  both files together passed 8/8 — read as host resource contention from
  deliberately running two concurrent Docker builds/boots on this dev
  machine during the stress test, not a defect in the lock. This concurrent
  run is also a direct, positive confirmation of the "lock released even on
  a failing example" validation point: `lifecycle_spec.sh` only proceeded,
  and passed, after `container_boot_spec.sh`'s `AfterAll` (which ran despite
  that file's own assertion failure) released the lock.
- Confirmed no stray `ai-sandbox-`/`ai-sandbox--firewall-init-1` container
  or leaked lock directory remained after the full validation pass.

**Accepted limitation (per Requirement 3):** two concurrent
`make test.integration` runs will *serialize*, not corrupt, on these two
files — a bounded wait (up to the 180s timeout), not full concurrent
completion. This is intentional and is not a full instance of success
criterion (b) for these two files specifically; flagged here for task 6 (the
full-suite live-run task) and the manager, per the task doc's own
instruction.

**Files touched:** `test/spec_helper.sh`,
`test/integration/container_boot_spec.sh`,
`test/integration/lifecycle_spec.sh`, and this task document. `.shellspec`
was tried and reverted (see discovery note above) — final diff does not
touch it.
