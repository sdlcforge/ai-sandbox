# Fix Staged Home Mirror Mode Validation

## Purpose and scope

Phase 1's boundary review (`phase-review`, correctness lens) found a
critical defect in task 004's live-validation smoke spec
(`test/integration/staged_home_named_instance_boot_spec.sh`): it passes
`--clean` to `instances create`, which this codebase's own documented and
traced behavior (`src/options.sh`, `src/index.sh`) shows forces
`EFFECTIVE_MODE=static` and unconditionally excludes the
`docker-compose.mirror-claude.yaml` host-`~/.claude`-mount fragment,
*regardless of any `--mode` flag*. The spec therefore never actually booted
a container in mirror mode and never mounted the staged-HOME fixture's
`.claude/` directory — directly contradicting its own header comment, task
004's Requirement 3 ("Run ... in mirror mode ... to actually exercise the
concurrency-invariant mechanism"), and task 004's Status section, which
reports Requirement 3 as verified end-to-end in mirror mode. The spec's two
`It` blocks only assert container-boot completion, which passes regardless
of whether the mount happened — so the defect was not caught by the spec's
own assertions.

This task's job is narrow: fix the spec so it actually exercises mirror
mode with a positive mount assertion, re-run it live (real Docker, as task
004 did), and correct task 004's Status section to reflect what was
actually validated. This is the plan's own small-scale proof of success
criteria (a)/(b)/(c) before phase 3 commits to a full-suite rollout — it
must be genuinely true, not just reported as true.

## Requirements

1. **Fix the spec (review finding `correctness-001`, critical, high
   confidence).** Remove `--clean` from
   `staged_home_named_instance_boot_spec.sh`'s `create_instance()`
   invocation. A freshly-named, per-run instance that `AfterAll` always
   deletes needs no clean-slate credential path, so removing `--clean`
   should let `EFFECTIVE_MODE` resolve to `mirror` (the default) and
   include the `~/.claude` mirror mount.
2. **Add a positive mount assertion.** The existing `It` blocks only check
   boot completion / continued running, which cannot distinguish a mirror
   boot from a static boot. Add an assertion (e.g. via `user-exec` into the
   running named instance) that positively confirms the staged-HOME
   fixture's `.claude/` content (from task 002's `stage-home.sh`) is
   actually visible inside the container at the expected mirror-mount path
   — not merely that the container is running.
3. **Re-run live.** Run the fixed spec against the staged-HOME fixture from
   inside this live session (the same live-Docker conditions task 004 used)
   and confirm it passes with the new mount assertion. Perform the same
   named-instance safety precautions task 004's Requirements/Assumptions
   established (non-default named instance only; do not disrupt the default
   instance; clean up the named test instance after).
4. **Correct task 004's record.** Update
   `plan/phase-01-test-isolation-foundation/004-validate-staged-home-test-run.md`'s
   `## Status` section (only that section — the rest of task 004's document
   is historical record of what was done and should not be rewritten) to
   note that Requirement 3's original validation did not actually exercise
   mirror mode due to the `--clean` flag, and cross-reference this task as
   the corrected re-validation. Do not alter task 004's `git`/digest
   history in `plan/TODO.yaml` — that is the manager's job via
   `apply-task-report`, not this task's.
5. Re-confirm Requirement 4 from task 004 (image-cache isolation) still
   holds for the re-run — it is not expected to be affected by this fix,
   but the task doc's own precedent (Requirement 6: record commands/outcomes
   for phase 3 to point back to) means this should be reconfirmed rather
   than assumed.

## Validation

- The fixed spec passes live, in mirror mode, with a positive assertion
  that the staged-HOME `.claude/` content is actually mounted inside the
  container (not merely that the container booted).
- `make lint` passes.
- `make test.unit` passes (the 7 pre-existing, unrelated dispatch-command
  failures documented across this phase's other task reports are expected
  to remain and are not a regression).
- No residual test-only container/instance left running after cleanup
  (mirrors task 004's own Requirement 5 / Validation bullet).
- Task 004's `## Status` section is corrected per Requirement 4 above.

## Assumptions

- This task runs from inside the same live orchestrating session, per task
  004's own Assumptions section — that live host `claude` process is
  exactly the condition the whole phase-1 mechanism must prove survivable.
- If task 005 (hardening `home_differs_from_canonical_system_home()`) has
  not yet landed when this task starts, this task does not depend on it —
  the `--clean`/`EFFECTIVE_MODE` defect is independent of that predicate's
  internal comparison logic. Do not block on task 005; note in the report
  if both tasks' diffs interact in any unexpected way.
- If re-running with `--clean` removed surfaces a *different*, unrelated
  failure in the mirror-mode boot path, treat it as a discovery worth
  flagging to the manager (per this phase's fix-forward-vs-flag boundary
  established in task 004) rather than improvising a broader fix here.

## References

- [Investigation findings](../notes/investigation-findings.md)
- `plan/phase-01-test-isolation-foundation/004-validate-staged-home-test-run.md` — the task this corrects.
- `src/options.sh`, `src/index.sh` — `CLEAN_SLATE` / `EFFECTIVE_MODE` / compose-file assembly logic.
- `test/integration/clean_container_spec.sh` — existing precedent confirming `--clean` → static-mode, no-mount semantics.
- `test/integration/staged_home_named_instance_boot_spec.sh` — the spec this task fixes.

## Metadata

architectural_impact: false
