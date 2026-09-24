# Investigate Dropped-Profile Delete Output Flake

## Purpose and scope

Closes followup `olny` (needs investigation). Run this task **after** task 4
(`004-batch-github-cidr-rules-via-iptables-restore.md`) lands — this is a
hard sequencing requirement, not a suggestion, per the change request: this
task's own investigation must determine whether task 4's refactor already
changed or exposed the observed symptom, and that determination requires
task 4's change to already be present.

`test/integration/docker_proxy_dropped_profile_spec.sh:62` (`It 'succeeds
(no hard-abort, task 002) when deleting with no --profile flag against the
now-unresolvable profile'`) was observed to fail in a full `make
test.integration` run: the assertion `The output should include "deleted"`
found `"ai-sandbox-docker-td-capdrop_firewall-handshake"` instead. This was
never root-caused by the `lifecycle-egress-fixes` plan that first observed
it (see `plan/plan-summary-lifecycle-egress-fixes.md`'s "Follow-up items"
section). This task reproduces the failure, determines its root cause, and
either fixes it directly, confirms and records that task 4 already
organically fixed/exposed it, or documents precisely why it is out of scope
for this plan and should be re-filed as its own followup.

## Requirements

1. **Reproduce first.** Run `shellspec test/integration/docker_proxy_dropped_profile_spec.sh`
   in isolation and separately run the full `make test.integration` suite;
   record whether the failure reproduces in each context, matching the
   original report's framing ("fails in a full `make test.integration`
   run"). If it does not reproduce in either context now that task 4 has
   landed, that is itself a finding — record it precisely (exact commands
   run, exact output) rather than assuming success means "fixed by task 4"
   without further reasoning.

2. **Investigate this lead first, since it was found during this plan's
   own planning-time investigation and directly matches the observed
   symptom.** `src/index.sh`'s `delete` command arm (and its `clean` arm)
   contains:
   ```bash
   docker volume rm "${COMPOSE_PROJECT}_firewall-handshake" 2>/dev/null || true
   ```
   This redirects only stderr to `/dev/null`; on success, `docker volume rm`
   prints the removed volume's name to **stdout** — e.g.
   `ai-sandbox-docker-td-capdrop_firewall-handshake`, which is exactly the
   string the failing assertion observed instead of "deleted". Separately,
   `qecho "Sandbox '${SANDBOX_NAME}' deleted."` (the line that is presumably
   meant to satisfy the assertion) only prints when `QUIET=0`; trace
   `QUIET`'s actual value on the `delete` code path (`src/utils.sh` sets
   `export QUIET=1 # default` at source time, and `src/options.sh`'s "Phase
   5: QUIET default" block only assigns a value `if [ -z "${QUIET}" ]` —
   confirm whether that condition can ever be true given `utils.sh`'s
   unconditional default, and note `src/claude-credentials.sh`'s own comment
   near line 796, "`QUIET=1` is `src/utils.sh`'s unconditional default,"
   which suggests this may be intentional/known-established behavior rather
   than a bug specific to this test). Determine concretely:
   - Whether `qecho "Sandbox '${SANDBOX_NAME}' deleted."` ever actually
     prints on this test's exact invocation (`delete --quiet`), in isolation
     and in a full-suite run.
   - Whether the unredirected `docker volume rm` stdout is the actual
     content the test's `The output should include ...` assertion is
     capturing (ShellSpec's `The output` matcher scope — confirm it
     captures the whole `When call`'s stdout, not something narrower).
   - Why the same command's behavior would differ between an isolated run
     and a full-suite run, if the root cause identified is deterministic
     regardless of suite context (e.g. is there a difference in whether
     `docker volume rm` succeeds vs. is a no-op depending on suite
     ordering/parallelism/prior state — a `docker volume rm` on an
     already-removed volume, or one that failed for a different reason,
     could plausibly produce different stdout content).
   Do not assume this lead is the whole answer — verify it empirically
   against a real Docker daemon before concluding it is the root cause.

3. **If the lead in Requirement 2 is confirmed as the root cause (or a
   contributing cause), fix it directly if in reasonable scope**: the
   most direct fix is redirecting `docker volume rm`'s stdout too (matching
   this script's existing best-effort `2>/dev/null || true` pattern, e.g.
   `>/dev/null 2>&1 || true`) at both call sites in `src/index.sh` (`delete`
   and `clean` arms) so leftover Docker CLI chatter never leaks into a
   command's semantic output, and confirm (or fix separately, flagging
   if it turns out to be a deliberate, unrelated design choice) whether
   `qecho "Sandbox '${SANDBOX_NAME}' deleted."` is expected to actually
   print under the test's invocation — if `QUIET` truly is unconditionally
   1 for `delete` today (per Requirement 2's investigation), decide whether
   the correct fix is changing that line to a plain, always-shown
   `echo`/`printf` (matching this script's `qecho`-for-informational /
   plain-`echo`-for-must-always-show convention this project's `CLAUDE.md`
   states), or whether the test's own assertion should instead rely on
   something that is reliably present in `QUIET=1` output. Prefer the
   smallest correct fix; do not restructure `QUIET`'s broader default
   logic (`src/options.sh`'s "Phase 5: QUIET default" block, which affects
   every command, not just `delete`) unless the investigation shows that is
   unavoidably part of the fix — if it is, stop and flag it via
   `flagged_for_manager` rather than making a wide, cross-cutting change to
   `QUIET` semantics inside a task scoped to one integration spec's flake.

4. **If task 4's refactor is confirmed to have organically fixed or
   exposed a different, more specific symptom**, record exactly how (e.g.
   timing, output content, or process-count changes that plausibly interact
   with this test) and re-verify the test passes cleanly, both in isolation
   and in a full-suite run, before closing this task.

5. **If investigation shows this is unrelated to anything in this batch**
   (the GitHub CIDR mechanism, task 4's refactor, or any of tasks 1-3/6's
   changes) and the fix is not in reasonable scope for this task (e.g. it
   requires touching `QUIET`'s cross-cutting default logic, per Requirement
   3's escalation path, or some other wide-reaching change), do not fix it
   here. Instead: document the precise root cause found, why it is out of
   scope for this plan, and recommend it be re-filed as its own followup —
   do not leave it silently unaddressed. Record this clearly in the task's
   Status section and in the task report's `flagged_for_manager`/notes.

6. **Whatever the outcome, this task must not weaken or delete the
   regression coverage** `docker_proxy_dropped_profile_spec.sh` provides for
   its actual subject (phase-01/003's capability-loss-on-profile-drop fix —
   see the spec file's own header comment). If the specific "deleted"
   assertion is changed, it must still meaningfully assert that `delete`
   succeeded without a hard-abort against the now-unresolvable profile
   (the test's actual regression-coverage purpose), not merely be loosened
   to stop failing.

## Validation

- `make lint` passes (if any source file is touched).
- `make build` succeeds if `src/` is touched (`npm install` first if
  dependencies are not yet installed in this worktree).
- `shellspec test/integration/docker_proxy_dropped_profile_spec.sh` passes,
  both run in isolation and as part of a full `make test.integration` run
  (the second run is required specifically because the original failure was
  only observed in the full-suite context — an isolated pass alone does not
  validate this task).
- `make test.integration` full-suite run introduces no new failures relative
  to the pre-this-plan baseline (the only expected pre-existing anomaly was
  this test itself).
- If a fix was made in `src/index.sh`, confirm the equivalent `clean` arm's
  `docker volume rm` call is handled consistently (Requirement 3), and that
  no other `docker volume rm`/`docker rm`/`docker network rm` call elsewhere
  in `src/index.sh` has the same unredirected-stdout pattern leaking into
  another command's output (a quick `grep -n "docker volume rm\|docker rm\|docker network rm" src/index.sh`
  sweep, reviewing each hit for the same `2>/dev/null` without stdout
  handling).
- The task's Status section records: whether the failure reproduced (both
  contexts), the confirmed root cause (or the explicit statement that none
  was confirmed with reasonable confidence), and which of Requirements 3/4/5
  applied.

## Assumptions

- This plan's own investigation during planning found the `docker volume rm`
  unredirected-stdout lead (Requirement 2) as a strong candidate that
  matches the observed symptom string exactly, and separately found that
  `qecho`'s "deleted" message may never print at all under this test's
  invocation regardless of full-suite vs. isolated context (per
  `src/claude-credentials.sh`'s own comment describing `QUIET=1` as `src/
  utils.sh`'s "unconditional default"). Neither lead was live-verified
  against a real Docker daemon during planning (this planning session did
  not have a live `ai-sandbox` instance to test against) — this task must
  verify, not merely trust, these leads.
- The dispatch environment for this task should have Docker access (this is
  an integration-spec investigation task); if it does not, say so explicitly
  in the task report rather than fabricating a live-verified conclusion.

## References

- `test/integration/docker_proxy_dropped_profile_spec.sh` — the failing
  spec, especially the `It` block at line 62 and the `delete_docker_td_capdrop`/
  `cleanup_docker_capdrop` helpers above it.
- `src/index.sh` — the `delete` command arm (near line 925) and `clean` arm
  (near line 962), specifically the `docker volume rm
  "${COMPOSE_PROJECT}_firewall-handshake"` calls and the `qecho "Sandbox
  '${SANDBOX_NAME}' deleted."` line.
- `src/utils.sh` — `qecho()` (near line 6) and the `export QUIET=1 #
  default` line (near line 4).
- `src/options.sh` — the `QUIET` handling in Phase 1 (`--quiet`/`-q`, near
  line 364), the `--help` early-return branch (near line 399), and "Phase 5:
  QUIET default" (near line 948).
- `src/claude-credentials.sh` — the comment near line 796 describing
  `QUIET=1` as `src/utils.sh`'s "unconditional default."
- `plan/plan-summary-lifecycle-egress-fixes.md` — followup `olny`'s original
  text and the "Follow-up items" section recording it was observed but
  undiagnosed.
