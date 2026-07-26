# Convert Container Spec and Fix Volume Drift Assertions

## Purpose and scope

`test/integration/container_spec.sh` is the single biggest and most
consequential file in this phase's spec-rollout scope: its one top-level
`Describe 'Container internals'` block wraps every nested `Describe`
(`sandbox-volumes`, `Go`, `Node.js`, `Bun`, `Claude Code`, `git-delta`,
`Default shell`, `User UID`, `Firewall rules`, `SSH agent forwarding`,
`DEVCONTAINER env`, `Config isolation (default)`) under one shared
`BeforeAll 'start_container'` / `AfterAll 'stop_container'` pair that
currently starts/stops the shared, unnamed default sandbox instance (a bare
`./bin/ai-sandbox.sh start --quiet` / `./bin/ai-sandbox.sh stop --quiet`,
lines 6 and 14 as of this writing — re-verify against the current checkout,
since phase 1 and phase 2 land before this task runs and may have shifted
line numbers). This task has two tightly-coupled concerns that both touch
this one file and belong together: (1) convert the file's shared
instance-provisioning to use phase 2's per-run-unique naming
convention/helper instead of the shared default instance, and (2) fix or
verify the `sandbox-volumes` drift assertions (followup **Jis0**) now that
they run against phase 1's pristine, staged-HOME fixture `~/.config` instead
of the live host's real, drifted one.

Invoke this task as a standard developer implementation task (no dedicated
skill name beyond normal edit-and-validate); this is bash test-suite work,
governed by the generic developer role and this project's shellcheck/shellspec
conventions (see `CLAUDE.md`).

## Requirements

### Dependencies (hard, by deliverable — not by task ID)

- Phase 1's staged-HOME fixture mechanism and mount-aware `--test-check`
  must be landed and merged. This task's own validation needs a real `make
  test.integration`-shaped run against the pristine fixture to confirm the
  Jis0 fix.
- Phase 2's per-run-unique sandbox-instance-naming convention/helper must be
  landed and merged. As of this task's authoring, phase 2's task doc
  (`../phase-02-concurrent-resource-namespacing/001-add-unique-naming-helper.md`)
  specifies a `unique_instance_name <label>` function (expected home:
  `test/spec_helper.sh`, already auto-loaded by ShellSpec for every spec, or
  `test/integration/support/unique-instance-name.sh` sourced from it) that
  echoes a name unique to this test-run process (PID + per-run counter),
  already validated against `validate_sandbox_name()`'s
  `^[a-z0-9][a-z0-9_-]*$` pattern and the 40-character length cap — re-verify
  the actual landed function name/signature against the checkout (phase 2's
  own diff is the source of truth if it differs from this description) before
  converting this file. Do not invent a second, divergent naming mechanism.

### 1. Convert the shared default-instance usage to a named, per-run-unique instance

- Re-verify against the current checkout that `start_container()` /
  `stop_container()` (top of `container_spec.sh`) still provision the bare,
  unnamed default instance (`./bin/ai-sandbox.sh start --quiet` /
  `./bin/ai-sandbox.sh stop --quiet`, no name argument). If phase 2's own
  work already touched this file for an unrelated reason, adapt rather than
  assuming the exact current form.
- Replace the bare `start`/`stop` calls with phase 2's per-run-unique naming
  helper (`unique_instance_name container-spec` or similar descriptive
  label), following the existing precedent shape already in the test suite
  (`test/integration/named_instance_enter_spec.sh`'s `enter-test`,
  `test/integration/clean_container_spec.sh`'s `credtest`, both provisioned
  via `instances create <name> [options]` then torn down via `<name> delete
  --quiet`) — but using phase 2's generalized *per-run-unique* name rather
  than either of those files' fixed per-spec literals.
- Every nested `It`/`When call` in this file that invokes
  `./bin/ai-sandbox.sh --quiet user-exec ...` (or similar) against the
  implicit default instance must be updated to target the newly-named
  instance instead (e.g. by inserting the instance name into the command, or
  by using whatever the phase 2 helper's calling convention is — some
  existing named-instance specs interpolate the name once into a shared
  helper function rather than repeating it in every `It`; prefer that
  shape here given the number of call sites in this file).
- Because `instances create <name> ...` is required to provision a
  brand-new name (see `clean_container_spec.sh`'s comment on
  `parse_options()`'s Phase 3.5 verb-gating), confirm the converted
  `start_container()` uses `instances create` rather than a bare `<name>
  start` if the name does not already exist as an instance.
- Preserve every other structural and behavioral aspect of the file — this
  is a scoping change, not a test-content change (except where Requirement 2
  below explicitly touches the `sandbox-volumes` assertions).

### 2. Fix/verify the `sandbox-volumes` drift assertions (followup Jis0)

- Followup **Jis0** (`plan/followups.yaml`) records that
  `container_spec.sh`'s `Describe 'sandbox-volumes'` block's `'reports clean
  status on an untouched overlay'` test (around line 51 as of this writing)
  and `'shows a diff for the drifted path'` test (around line 68) fail
  because they diff against the live host's real, non-pristine `~/.config`
  (confirmed drift sources at the time of filing: a live iTerm2 socket file,
  dangling `node_modules` symlinks). Re-verify current line numbers against
  the checkout before editing — they will have shifted by the time phase 1
  and phase 2 land.
- Once this file's `BeforeAll`/instance provisioning runs against phase 1's
  staged, guaranteed-pristine fixture `~/.config` (not the live host's real
  one), re-run the `sandbox-volumes` block and confirm whether `'reports
  clean status on an untouched overlay'` now passes *meaningfully* — i.e.
  the fixture truly has no pre-existing drift, not merely "the assertion
  happens not to crash."
- If the pristine-fixture behavior differs from what the assertions were
  originally written against (a live, drifted host `~/.config`), adjust the
  assertions to match the pristine-fixture reality rather than leaving stale
  live-host-authored expectations in place. Record what changed and why in
  this task's eventual report.
- The `'detects drift after a container-side write'` and `'shows a diff for
  the drifted path'` tests intentionally dirty the overlay mid-block
  (`sv_probe_dir`/`sv_probe_file`) — confirm this synthetic drift still
  produces the expected `status`/`diff` output against the pristine fixture
  baseline, and that the ordering comment at the top of the `Describe
  'sandbox-volumes'` block (tests must run in the documented order because
  later tests dirty the overlay for earlier ones to detect) still holds
  after your naming-conversion edits.

### Followup reference

This task's work is the direct closure mechanism for followup **Jis0**
(`plan/followups.yaml`: "sandbox-volumes tests fail on ~/.config drift").
State explicitly in your task report whether Jis0's underlying condition is
now resolved (assertions pass meaningfully against the pristine fixture) so
the manager can retire it via `apply-task-report`'s resolved-followup scan.

## Validation

- `make build` after any `src/` edit this task turns out to need (expected:
  none — this task is test-file-only, but confirm before finishing).
- `shellcheck` must pass on the edited file: run it directly (`shellcheck
  test/integration/container_spec.sh`) or via `make lint`, matching the
  project's existing `# shellcheck disable=...` inline-reason-comment
  convention for any new disables.
- Run `shellspec test/integration/container_spec.sh` directly against
  phase 1's staged-HOME fixture (per phase 1's documented invocation
  mechanism) from inside this session; do not rely solely on
  `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`/`--force` to bypass the real check —
  the point of phase 1's fixture is that the check should pass cleanly.
- Confirm every `It` example in the file passes, with particular attention
  to the full `Describe 'sandbox-volumes'` block (including the two
  previously-failing Jis0 assertions) and the `Describe 'Firewall rules'`
  block (previously blocked entirely per followup nJNu — this task doesn't
  need to fully validate the Firewall block's live-run story, that's task 6's
  job, but it must not newly break it).
- `make qa` (lint + tests) should be run before reporting done if time
  budget allows; at minimum `make lint` and a full
  `shellspec test/integration/container_spec.sh` run are required.
- Grep the file afterward for any remaining bare `./bin/ai-sandbox.sh
  start`/`./bin/ai-sandbox.sh stop`/`./bin/ai-sandbox.sh user-exec` call with
  no instance name — none should remain.

## Metadata

architectural_impact: false

## Assumptions

- Phase 2's naming helper is assumed to exist and be documented/discoverable
  in the checkout by the time this task executes (phase 3 depends on phase 2
  having landed). If it is not present, halt and report rather than
  inventing a parallel naming scheme.
- The exact current line numbers cited above (6, 14, 51, 68) are taken from
  the plan's investigation notes and this task's own authoring-time read;
  they are expected to drift once phase 1/phase 2 land and are provided as
  orientation, not as literal targets.

## References

- `plan/notes/investigation-findings.md` — finding 4 (shared-resource
  collisions) and the followups.yaml Jis0 entry's original failure
  description.
- `plan/followups.yaml` — followup `Jis0` (id) for exact current tags/text;
  re-verify status before closing.
- `test/integration/named_instance_enter_spec.sh`,
  `test/integration/clean_container_spec.sh` — existing named-instance
  precedent this task's conversion should follow stylistically, generalized
  through phase 2's per-run-unique helper rather than a fixed literal.

## Status

- **Outcome:** succeeded
- **Date:** 2026-07-25
- **Implementation:** Converted `test/integration/container_spec.sh`'s
  shared `BeforeAll`/`AfterAll` provisioning from the bare, unnamed default
  instance to a per-run-unique named instance
  (`unique_instance_name container-spec`, `instances create`/`delete`
  instead of bare `start`/`stop`). Added `user_exec()`/`root_exec()` wrapper
  functions (interpolating `INSTANCE_NAME` once) and converted every one of
  the file's ~34 `user-exec`/`root-exec` call sites to go through them,
  replacing the old, already-unused `container_exec()`. Fixed followup Jis0:
  the `sandbox-volumes` "reports clean status on an untouched overlay" test
  now passes meaningfully against phase 1's pristine staged-HOME fixture
  (verified `~/.config` is genuinely absent/empty on the host side, not
  merely non-crashing), and "shows a diff for the drifted path" was adjusted
  to diff the drifted *file* rather than its containing probe directory
  (see inline comment — GNU diffutils 3.12's `diff -urN` hard-errors with
  "Is a directory"/exit 2 when the top-level argument is a directory on one
  side and entirely absent on the other; `-N` only rescues an absent *file*,
  not an absent top-level directory). **Jis0's underlying condition is
  resolved** — both previously-failing assertions now pass meaningfully
  against the pristine fixture.
- **Infrastructure gap discovered (not this task's file scope, flagged
  below):** `test/spec_helper.sh` (and therefore its sourced
  `unique_instance_name()`) is never actually auto-loaded by a plain
  `shellspec <path>` invocation in this project — `.shellspec` lacks both
  `--helperdir test` and `--require spec_helper` (ShellSpec's helper-loading
  default is literally `--helperdir spec`, unrelated to `--default-path`,
  and auto-load only fires with an explicit `--require spec_helper`).
  Confirmed empirically (a throwaway spec asserting on `$__SOURCED__`, which
  `spec_helper_configure()` sets, came back unset under a bare `shellspec
  <file>` run; adding both flags fixed it). This contradicts phase 2 task
  001's "already auto-loaded by ShellSpec for every spec" assumption — that
  task's own validation only `source`d the helper file directly in a bare
  shell, never through a live `shellspec` run, so the gap was never
  exercised. Worked around locally in this file via an explicit `Include
  "$PWD/test/integration/support/unique-instance-name.sh"` (matching
  `lan_access_spec.sh`'s existing precedent of directly `Include`-ing
  `bin/ai-sandbox.sh` rather than depending on implicit auto-load). This is
  very likely to affect phase 3 tasks 002–005 too (converting other spec
  files to the same helper) unless they adopt the same local workaround or a
  repo-wide `.shellspec` fix lands first.
- **Validation summary:** `shellcheck test/integration/container_spec.sh`
  and full `make lint` both pass with 0 findings. Live
  `shellspec test/integration/container_spec.sh`, run directly against phase
  1's staged-HOME fixture (`HOME="$(test/integration/support/stage-home.sh)"
  shellspec test/integration/container_spec.sh`), passes all 31 examples (0
  failures) on two consecutive full runs; a third run hit one transient
  network-timeout failure on the pre-existing "still allows egress to
  proxy.golang.org" probe, which passed cleanly on immediate re-run and is
  attributed to concurrent sibling-task network contention (this plan's
  phase-3 tasks 002–005 are running `make test.integration`-shaped Docker
  workloads concurrently against the same host), not a regression from this
  task's changes. `make test.unit` shows the same 7 pre-existing failures
  with and without this task's diff (`git stash` A/B comparison), confirming
  no unit-test regression. `make qa`'s full `test.integration` (every spec
  file, not just this one) was not run, per the task doc's "at minimum
  `make lint` and a full `shellspec test/integration/container_spec.sh` run
  are required" — running the entire suite was judged unnecessary
  incremental cost/risk given the targeted validation already passed and
  given concurrent sibling tasks are exercising Docker resources on the same
  host. Grep confirms no remaining bare
  `./bin/ai-sandbox.sh start`/`stop`/`user-exec`/`root-exec` call with no
  instance name.
- **Anomaly encountered during implementation (resolved, noted for
  awareness):** mid-validation, an unexplained modification to `.shellspec`
  appeared in this worktree's working tree (adding the `--helperdir
  test`/`--require spec_helper` fix described above, content-identical to
  what this task's own investigation had independently concluded was
  needed) at the same time this task's own `container_spec.sh` edits were
  reverted to their pre-task state. Neither change was made deliberately via
  this session's edit tools at that point in the transcript. Recovered by
  reverting `.shellspec` (out of this task's scope) and rewriting
  `container_spec.sh` from the full content already validated earlier in
  the same session; re-ran shellcheck and the live suite afterward to
  reconfirm the recovered file is correct (both green). Root cause not
  determined; flagged for the manager in case it recurs or indicates
  something worth investigating in the execution environment.
- **Assumptions applied:** both `## Assumptions` bullets — phase 2's
  `unique_instance_name()` helper (`test/integration/support/unique-instance-name.sh`)
  was present and used as documented, and no line-number targets from the
  task doc's authoring-time read were treated as literal (they had all
  shifted, as expected).
- **Affected files:**
  - `test/integration/container_spec.sh` (converted to per-run-unique named
    instance + fixed Jis0 assertions)
  - `plan/phase-03-spec-rollout-and-followup-closure/001-convert-container-spec-and-fix-volume-drift-assertions.md` (this file)
