# Stopped Start Idempotency

## Purpose and scope

This is the phase summary for the plan's first phase: test coverage that closes followup `5bp3` part (c). No `src/` change is expected in this phase. The [root-cause investigation](../notes/root-cause-investigation.md) showed that the original symptom (a bare `stop` then `start`, with no input change, recreates the container) no longer reproduces on current `main`. Commit `67b5739` fixed it. This phase locks that fix in with tests. The user's decision to shrink `5bp3(c)` to test coverage is recorded in [scope decisions](../notes/scope-decisions.md).

## Goals

- Prove that a stopped instance with no config change survives `start` as the **same** container. The spec must assert that `docker inspect` `.Id` **and** `.Created` are unchanged, not merely that the container ends up running. It should also assert that the `start` output contains no `Recreate`.
  - Cover at least the default instance (no profiles). The existing `test/integration/profiles_label_start_no_recreate_spec.sh` already covers a `--profile base --profile mirror` instance for `.Id` only; extend or complement it so `.Created` is asserted too.
- Add a regression guard: a stopped instance started with a genuine config change, such as a different `--profile`, is still recreated (`.Id` changes).
  - Integration specs run without a TTY, so `confirm_stop_running()` auto-confirms. The guard therefore stays valid whether or not a later phase adds a consent prompt on the stopped path.
- Once this phase lands, followup `5bp3(c)` can be reported as closeable, fixed by `67b5739`. The manager removes it from `plan/followups.yaml` through `apply-task-report`; tasks in this phase do not edit that file.

This phase comes first because it has no dependencies. It also sets a baseline that later phases must keep green: the drift-detection changes must not turn a no-change `start` into a recreate or a prompt.

## Inputs

- Current `main` source, which already contains `67b5739`.
- [Root-cause investigation](../notes/root-cause-investigation.md), sections Q1 and Q5: the setups tried and the snapshot fields worth asserting.
- Existing specs to extend or mirror: `test/integration/profiles_label_start_no_recreate_spec.sh`, `test/integration/lifecycle_spec.sh`, and `test/integration/docker_proxy_explicit_profile_override_spec.sh` (explicit `--profile` override on an existing instance).
- `test/integration/support/stage-home.sh`, the staged-`HOME` fixture.

## Outputs

- Integration spec(s) asserting unchanged `.Id` and `.Created` across `create` → `stop` → `start` with no input change.
- An integration spec asserting a stopped instance started with a different `--profile` is recreated.
- A task report stating that `5bp3(c)` is closeable as fixed by `67b5739`.
