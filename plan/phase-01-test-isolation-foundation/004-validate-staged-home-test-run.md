# Validate Staged Home Test Run

## Purpose and scope

Exercise the full phase-1 mechanism (task 001's home-aware image tagging,
task 002's staged-HOME fixture, task 003's mount-aware `--test-check`) end
to end, at small scale, via a real (non-mocked) `make test.integration`-shaped
invocation run from inside this very live session — proving success
criterion (a) (`make test.integration` runnable from inside a live Claude
Code session) before phase 3 commits to a full-suite rollout. This is
primarily a validation/verification task, not new source-code development;
any code changes should be limited to small fixes surfaced by the
validation itself (see [Error handling](#assumptions) below for the
boundary between "fix forward" and "flag for the manager").

Depends on tasks 001, 002, and 003 all being merged. Do not start this task
until all three are complete.

No dedicated implementation-standard doc applies; use the generic
`developer.md` role doc. This task is unusually procedural/manual (it is
inherently a live-session verification exercise), so it includes a
`## Procedure` section below in addition to the standard `## Requirements`.

## Requirements

1. Confirm criterion (a): using the staged-HOME fixture and helper script
   from task 002, invoke `./bin/ai-sandbox.sh detail --test-check` with
   `HOME` set to the staged fixture path, from inside this live session
   (which is itself a live host `claude` process). Confirm it exits 0 —
   today, before this phase lands, this exact invocation exits 1.
2. Confirm criterion (c) is not weakened: invoke the same
   `./bin/ai-sandbox.sh detail --test-check` with the real, unstaged `$HOME`
   (no override) from inside this same live session, and confirm it still
   exits 1 — the real hazard check is not bypassed for the case it exists
   to catch.
3. Run a small, representative, low-risk subset of the integration suite
   (one or two specs — a container-boot-style smoke check is a reasonable
   default) against the staged HOME, in `mirror` mode (not `--mode static`
   — static mode doesn't mount `~/.claude` at all, so it would not
   meaningfully exercise the concurrency-invariant mechanism this whole
   plan is about), using a **named, non-default sandbox instance** (not the
   shared default `ai-sandbox-` instance) to avoid disrupting any other
   live/default-instance sandbox usage during validation. Confirm the
   spec(s) pass.
4. Confirm image-cache isolation (task 001's guarantee holds under a real
   build): compare `docker image ls | grep ai-sandbox` (or `docker image
   inspect` on the specific tags) before and after this task's staged-HOME
   build, and confirm the staged-HOME build resolved to a **different**
   image tag than any pre-existing default-`$HOME` `ai-sandbox` image, and
   that neither image was evicted/overwritten by the other.
5. Clean up after validation: tear down the named test instance created in
   Requirement 3 (`./bin/ai-sandbox.sh <name> delete --quiet` or
   equivalent) so no residual container/instance state is left for phase 2
   or phase 3. Leave the staged-HOME fixture directory itself in place
   (task 002 established it as a fixed, reusable path) unless task 002's
   own documentation says otherwise.
6. Record the exact commands run and their pass/fail outcomes (Requirements
   1-4) in this task document under a `## Procedure` / results log, so
   phase 3's full-suite validation work can point back to this as its
   small-scale precedent.

## Procedure

1. Re-verify tasks 001-003 are merged into the branch this task runs from
   (check `git log` for their commits) before starting.
2. Run the staged-HOME `detail --test-check` positive case (Requirement 1).
   Record the exact command and its exit status.
3. Run the unstaged-HOME `detail --test-check` negative/control case
   (Requirement 2). Record the exact command and its exit status.
4. Select the low-risk spec(s) for Requirement 3. `test/integration/container_boot_spec.sh`
   and `test/integration/named_instance_enter_spec.sh` are existing
   candidates worth reviewing first — neither may be an exact fit as-is
   (`container_boot_spec.sh` uses the shared default instance name;
   `named_instance_enter_spec.sh` uses `--mode static`, which doesn't mount
   `~/.claude`) — adapt one, combine ideas from both, or write a small
   ad hoc smoke check scoped to this task if neither fits cleanly. Keep
   runtime short; full-suite rollout is phase 3's job, not this task's.
5. Run the selected spec(s) against the staged HOME via `shellspec` (or the
   equivalent `HOME=<fixture> shellspec test/integration/<spec>.sh`
   invocation matching task 002's Makefile wiring), from inside this live
   session. Record results.
6. Perform the image-cache comparison (Requirement 4).
7. Clean up (Requirement 5).
8. If validation surfaces a small, clearly-scoped bug in tasks 001-003's
   implementation (e.g. an off-by-one in the mount-aware condition, a
   missing fixture file), fix it forward within this task, re-run the
   affected validation step, and note the fix in the task report. If
   validation surfaces a substantial gap (e.g. the mechanism doesn't
   generalize the way the phase summary assumed), do not attempt a
   redesign — halt and flag it for the manager per this task's error
   handling.

## Validation

- All of Requirements 1-6 completed with recorded, reproducible commands
  and outcomes in this task document.
- `make lint` and `make test.unit` still pass (in case Requirement 8's
  fix-forward path touched any `src/` file).
- No residual test-only container/instance left running
  (`./bin/ai-sandbox.sh instances list` or `docker ps` shows no leftover
  named test instance from Requirement 3 after cleanup).
- The task report explicitly states pass/fail for criteria (a) and (c) as
  demonstrated by Requirements 1-2, since phase 3 and the plan's own
  success criteria depend on this being unambiguous.

## Assumptions

- This task runs from inside the same live orchestrating session that is
  authoring/running this plan — that live host `claude` process is exactly
  the condition Requirement 1 must prove survivable, and exactly the
  condition Requirement 2 must prove still correctly blocks the
  real-`$HOME` case.
- Minor, clearly-scoped fixes to tasks 001-003's code are in scope for this
  task if validation surfaces them (fix-forward); a mechanism-level
  redesign is not — halt and report to the manager instead of improvising
  new design decisions here.
- If any live default-instance `ai-sandbox` container exists prior to this
  task, this task must not disrupt it — Requirement 3's named-instance
  choice exists specifically to guarantee that; confirm no command in this
  task's Procedure targets the default (unnamed) instance.

## References

- [Investigation findings](../notes/investigation-findings.md), all sections — full context this whole phase (and this task's validation) is grounded in.
- `plan/phases/test-isolation-foundation.md` — this phase's goals/inputs/outputs, including the explicit call for "a final validation task [that] exercises the full mechanism end-to-end at small scale."
- `test/integration/container_boot_spec.sh`, `test/integration/named_instance_enter_spec.sh` — candidate specs for Requirement 3.

## Metadata

architectural_impact: false
