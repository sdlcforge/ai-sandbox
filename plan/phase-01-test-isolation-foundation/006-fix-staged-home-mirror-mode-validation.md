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

## Status

- **Outcome:** succeeded (2026-07-25).
- **Requirement 1 (remove `--clean`):** removed `--clean` from
  `create_instance()` in
  `test/integration/staged_home_named_instance_boot_spec.sh`; updated the
  spec's header/inline comments to explain why (`--clean` unconditionally
  forces `EFFECTIVE_MODE=static` in `src/index.sh`, independent of any
  `--mode` flag) and why it's safe to drop (a freshly-named, per-run
  instance that `AfterAll` always deletes has no stale-credential state to
  guard against).
- **Requirement 2 (positive mount assertion):** added a `stage_mirror_marker`
  `BeforeAll` step that writes a PID-suffixed marker file into
  `"${HOME}/.claude/mirror-mount-marker"` on the host before the instance is
  created, and a third `It` block that reads the file back from inside the
  running container via `user-exec ... sh -c 'cat ~/.claude/mirror-mount-marker'`
  and asserts the content round-trips exactly. This distinguishes an actual
  mirror-mode bind mount (`docker/docker-compose.mirror-claude.yaml`, which
  binds `${HOST_HOME}/.claude:${HOST_HOME}/.claude`) from a fresh, empty,
  container-local `~/.claude` a static-mode boot would instead see — the gap
  the original spec's boot-completion-only assertions could not detect.
  `~` (not `$HOME`) is used inside the `user-exec` shell, matching
  `clean_container_spec.sh`'s own precedent, so the assertion doesn't depend
  on whether `docker compose exec` itself propagates a `HOME` env var — it
  resolves via the container user's passwd entry
  (`docker/create-user.sh -d "$HOST_HOME"`).
- **Requirement 3 (live re-run):** ran the fixed spec live, from inside this
  same live orchestrating session, under the same named-instance safety
  precautions task 004 established:
  ```
  FIXTURE_HOME="$(test/integration/support/stage-home.sh)"
  HOME="${FIXTURE_HOME}" AI_SANDBOX_SKIP_PLUGIN_CHECK=1 \
    shellspec test/integration/staged_home_named_instance_boot_spec.sh
  ```
  Result: **3 examples, 0 failures** (~15s). The new third example
  positively confirmed the staged-HOME `.claude/` marker file was visible
  inside the running `staged-home-smoke` container at the mirror-mount
  path, i.e. the spec now actually exercises mirror mode end-to-end, unlike
  its pre-fix version.
- **Requirement 4 (correct task 004's record):** updated
  `plan/phase-01-test-isolation-foundation/004-validate-staged-home-test-run.md`'s
  `## Status` section only, adding a leading "Correction" bullet explaining
  the `--clean`/`EFFECTIVE_MODE=static` defect and cross-referencing this
  task as the corrected re-validation. No other section of task 004's
  document was modified; task 004's `git`/digest history in `plan/TODO.yaml`
  was left untouched (out of this task's scope, per this task's own
  Requirement 4 and the manager's `apply-task-report` ownership).
- **Requirement 5 (re-confirm image-cache isolation):** captured
  `docker image ls | grep ai-sandbox` immediately before and immediately
  after Requirement 3's live run. `diff` of the two snapshots was empty —
  all 7 pre-existing images (including task 004's own
  `ai-sandbox:profile-49a9dbc1-homed268276c`, home-hash-tagged) were
  byte-identical before and after, confirming the staged-HOME build resolved
  to the already-cached home-tagged image (a full build-cache hit — every
  Dockerfile step reported `CACHED`) rather than evicting or rebuilding any
  image, and no non-home-tagged (default-`$HOME`) image was touched. This
  re-confirms task 001/004's image-cache isolation guarantee still holds
  under this corrected (now-actually-mirror-mode) run.
- **Cleanup:** the spec's own `AfterAll` (`instances staged-home-smoke
  delete --quiet --yes`) ran automatically; verified via `docker ps -a`
  showing no `staged-home-smoke` container afterward. One residual
  artifact found and removed manually, matching task 004's own precedent
  exactly: `docker volume rm ai-sandbox-staged-home-smoke_firewall-handshake`
  (the pre-existing, project-wide `delete`-does-not-remove-named-volumes gap
  task 004 already flagged for the manager — not fixed here, for the same
  reason task 004 gave: a real fix would touch `src/index.sh`'s `delete`
  dispatch, outside this task's diff). Confirmed throughout, via a
  `docker ps -a` snapshot before and after this task's work, that the
  pre-existing default (unnamed) `ai-sandbox-` instance/container was never
  started, stopped, or otherwise touched (`Exited (0)`, identical
  "5 hours ago" timestamp both times).
- **Validation results:**
  - Fixed spec passes live, in mirror mode, with the new positive mount
    assertion — **passed** (see Requirement 3 above).
  - `make lint` — **passed** (shellcheck clean across `src/`, `docker/`,
    `test/`, including the modified spec).
  - `make test.unit` — **371 examples, 7 failures**, the same 7
    pre-existing, unrelated dispatch-command failures already documented in
    task 004's own Status section (`teardown commands survive an
    unresolvable restored profile` x3, `dropped custom profile ... does not
    orphan the sidecar` x3, `fix-ssh on a clean-slate instance preserves
    credentials across --force-recreate` x1). This task's diff never
    touches `src/`, only `test/integration/staged_home_named_instance_boot_spec.sh`
    and the `## Status` sections of this doc and task 004's doc, so these
    failures cannot be a regression from this task's changes.
  - No residual test-only container/instance left running — **passed**
    (see Cleanup above).
  - Task 004's `## Status` section corrected — **passed** (see Requirement 4
    above).
- **Assumptions applied:**
  - Ran from inside the same live orchestrating session task 004 used, per
    this task's own Assumptions section.
  - Task 005 (hardening `home_differs_from_canonical_system_home()`) had not
    landed in this worktree's history at the time this task ran (confirmed
    via `git log`); per this task's Assumptions, that's expected and this
    task does not depend on it. No interaction between the two tasks' diffs
    was observed — this task's diff never touches
    `home_differs_from_canonical_system_home()` or any other `src/`
    predicate.
  - Removing `--clean` surfaced no new, unrelated failure in the mirror-mode
    boot path — the re-run passed cleanly on the first attempt, so the
    Assumptions section's "flag a different unrelated failure" branch did
    not apply.
- **Decisions made:**
  - Used a PID-suffixed marker-file content string
    (`staged-home-mirror-mount-check-$$`) rather than a fixed constant, so a
    stale marker left behind by a hypothetically interrupted prior run can't
    be misread as this run's own successful mount.
  - Wrote the marker via a dedicated `stage_mirror_marker` `BeforeAll` step
    (rather than folding it into `create_instance`) to keep the "arrange
    fixture content" and "provision the instance" concerns separately named
    and independently readable, matching this file's existing
    one-function-per-concern style (`create_instance`, `delete_instance`,
    `wait_for_full_boot`, `container_running`).
  - Added the mount assertion as a third, separate `It` block rather than
    folding it into the existing "stays running" example, so a future
    reader/reviewer can see boot-completion and mirror-mount-correctness as
    two independently-reportable outcomes.
- **Flagged for manager:**
  - (Not a new finding — reconfirming task 004's own flag still applies)
    the pre-existing, project-wide gap where `delete`'s `docker compose ...
    down` never removes the compose-project-scoped `firewall-handshake`
    named volume was observed again on this task's own named instance and
    manually cleaned up, exactly as task 004 already flagged. No new fix
    attempted here, for the same out-of-scope reasoning task 004 gave.
  - Minor, unrelated observation noticed while working: the untracked
    per-run log file `create_instance()` writes
    (`./.ai-sandbox.staged-home-smoke.log`, stderr from `instances create`)
    is not covered by `.gitignore`'s existing
    `/.ai-sandbox*.startup.log` pattern (that pattern only matches
    `*.startup.log` filenames; this spec's redirect target is
    `.ai-sandbox.staged-home-smoke.log`, which doesn't end in
    `.startup.log`). This redirect line was already present, unchanged, in
    the spec before this task's diff — not introduced here — so fixing
    `.gitignore` would mean touching a file outside this task's own diff.
    Manually removed the stray file this run produced before finalizing;
    worth a small follow-up to broaden the `.gitignore` pattern (e.g.
    `/.ai-sandbox*.log`) so future live runs of any named-instance spec
    don't leave an untracked log file behind.
