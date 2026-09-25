# Start Restart Idempotency

## Purpose and scope

This plan fixes followup `5bp3` part (c). A `<name> start` (or `enter`) against a **stopped** instance can recreate the container through `docker compose up -d --remove-orphans` (`src/index.sh`, start/enter dispatch arm) even when no configuration change was requested. Anything in the container's writable layer is then silently lost. After this plan, a config-unchanged `start`/`enter` against a stopped instance is a true restart: the same container, with the same `docker inspect .Id` and `.Created`, is started again. A genuine config change must still recreate, exactly as today.

**What must change**

1. Establish a concrete, demonstrated root cause before designing any fix. The evidence must be one of:
   - a reproduction showing Compose's recreate decision on current source;
   - the specific differing config-hash input, such as a byte-for-byte diff of `docker compose config` output or of `docker-compose.generated.yaml` across two config-identical invocations, or a label or bind-source diff between the stopped container and the would-be container;
   - a demonstrated non-reproduction.
2. Add a stopped-container idempotency path, scoped to that root cause, so a matching-config stopped instance is started rather than recreated. It must mirror the existing running-container drift check architecturally: `running_config_matches()` in `src/utils.sh`, and the environment-entry / `ai.sandbox.<field>` label / comparison-dimension triad documented in `docs/architecture.md`'s "Config persistence and restore" section. Running-container and stopped-container drift detection must stay one consistent mechanism, not two.
3. Add test coverage:
   - (a) A stopped instance with **no** config change survives `start` without being recreated. The test asserts `docker inspect .Id` and `.Created` are unchanged, not merely that the container ends up running.
   - (b) A stopped instance **with** a genuine config change, such as a different `--profile`, is still recreated. This is a regression guard.

**What must not change**

- Existing drift-detection semantics. A real config change still recreates. The running-container `confirm_stop_running()` gate is unchanged.
- The fail-closed firewall boot. `firewall-init` must re-apply rules to the restarted container's fresh network namespace, and the handshake reset and readiness wait must stay correct.
- `fix-ssh` keeps force-recreating.
- `--remove-orphans` still tears down a dropped capability's sidecar.

**Hard constraints** (from `CLAUDE.md`)

- Edit `src/` modules only, never `bin/ai-sandbox.sh`. Run `make build` after `src/` edits.
- `shellcheck` must pass. Any disabled check needs an inline reason comment.
- Use `qecho` for informational output. Use plain `echo`/`printf` for errors and required output.
- Never use `git stash` in a task worktree.
- Validate with separate `make lint` and `make test.unit` invocations, not `make qa`.
- `make test.integration` requires `./bin/ai-sandbox.sh detail --test-check` to pass first. It normally does, via the staged `HOME` from `test/integration/support/stage-home.sh`.

**Out of scope**

- Followup `5bp3` parts (a) and (b). These have in fact already landed in commit `79db192`; see [current-state findings](./notes/current-state-findings.md).

## Current status

Planning is in progress and task decomposition is deferred. A prior fix, commit `67b5739`, already targeted this exact symptom via the `ai.sandbox.profiles` label and added a stop-then-start no-recreate integration spec. Whether the symptom still reproduces on current source is unknown. The [current-state findings](./notes/current-state-findings.md) list that history and several Compose config-hash inputs outside `running_config_matches()`, most notably the `SSH_AUTH_SOCK` bind and label and the `docker-compose.generated.yaml` content. The root-cause research, recorded in [root-cause investigation](./notes/root-cause-investigation.md), must land before the fix phase's tasks can be written. Policy and scope answers go in [scope decisions](./notes/scope-decisions.md).

## Overview

### Pre-phase: root-cause research

This is a research request, not a plan task. Its output, [root-cause investigation](./notes/root-cause-investigation.md), gates everything else. No fix design may assume a mechanism that note has not demonstrated.

### Phase 1: stopped-start idempotency

This phase fixes the confirmed root cause and adds the (a) and (b) test coverage described above. The phase goals are in the [phase summary](./phases/stopped-start-idempotency.md). The task breakdown is deferred until the research lands. The expected shape is one fix task plus test coverage, possibly one task or two parallel ones. A `doc-updates` phase will likely follow, since `docs/architecture.md`'s "Config persistence and restore" and "SSH agent forwarding" sections describe the recreate behavior this plan changes.
