# Start Restart Idempotency

## Purpose and scope

This plan does two things.

1. **Close followup `5bp3` part (c) with test coverage.** The reported symptom was that a bare `stop` then `start`, with no config change, recreates the container. It no longer reproduces on current `main`; commit `67b5739` fixed it. The evidence is in the [root-cause investigation](./notes/root-cause-investigation.md). This plan adds tests that lock the fix in.
2. **Fix a separate, currently live drift-detection bug.** Several host-side inputs change Compose's own config-hash but are not compared by `running_config_matches()` (`src/utils.sh`):
   - `SSH_AUTH_SOCK` rotation;
   - `ANTHROPIC_API_KEY` changes;
   - plugin dot-dir auto-mounts;
   - `~/.config/ai-sandbox/volume-maps` edits;
   - profile `network.allow` edits.

   Each one makes a `start`/`enter` silently recreate the container, with no consent prompt, whether it is **running** or **stopped**. That can destroy in-progress work, and it contradicts the documented "never recreate a running container without asking" design in `docs/architecture.md`. The user's decision to fix this in this plan is recorded in [scope decisions](./notes/scope-decisions.md).

**What must change**

- A no-change `stop` then `start` keeps the same container. Tests assert that `docker inspect` `.Id` and `.Created` are unchanged. A genuine config change on a stopped instance, such as a different `--profile`, still recreates.
- An existing container's compose render uses the recorded `ai.sandbox.ssh-auth-sock-host` value rather than the live `SSH_AUTH_SOCK`, subject to the liveness rules in the [resolved design](./notes/resolved-design.md). A rotated socket then triggers the documented warn-and-`fix-ssh` path instead of a silent recreate. `create` and `fix-ssh` keep using the live socket.
- A general drift predicate replaces or augments the field-by-field label comparison as the recreate signal, for both running and stopped containers. The predicate compares Compose's own `config --hash` output for the `ai-sandbox` service with the container's `com.docker.compose.config-hash` label, plus the post-`ensure_image` image ID with the container's `.Image`. Drift goes through a consent gate instead of silently recreating.
- Regression tests cover each of the five inputs above, against both a stopped and a running container.

**What must not change**

- A genuine, explicitly requested config change still takes effect ("explicit invocation always wins").
- The fail-closed firewall boot. `firewall-init` re-applies rules to a restarted container's fresh network namespace. `should_reset_firewall_handshake()`, `reset_firewall_handshake()`, and `wait_for_container_ready()` stay correct, including the `2ST6` stale-token window.
- `fix-ssh` keeps force-recreating.
- `--remove-orphans` still tears down a dropped capability's sidecar (followup `iLwl`).
- `confirm_stop_running()` still auto-confirms under `--yes` or a non-TTY stdin.
- `up -d --no-recreate` / `docker compose start` are never the default path. They are acceptable only as the branch taken after a user declines a recreate.

**Hard constraints** (from `CLAUDE.md`)

- Edit `src/` modules only, never `bin/ai-sandbox.sh`. Run `make build` after `src/` edits.
- `shellcheck` must pass. Any disabled check needs an inline reason comment.
- Use `qecho` for informational output. Use plain `echo`/`printf` for errors and required output.
- Never use `git stash` in a task worktree.
- Validate with separate `make lint` and `make test.unit` invocations, not `make qa`.
- `make test.integration` requires `./bin/ai-sandbox.sh detail --test-check` to pass first. It normally does, via the staged `HOME` from `test/integration/support/stage-home.sh`.

**Out of scope** (each already filed as its own followup, or already done)

- Perpetual rebuild once a profile YAML is newer than the first build (followup `hioY`).
- The `network.allow` docs/label mismatch in `docs/ai-sandbox-profiles-spec.md` (followup `80fo`).
- The raw Docker error on `start` with `SSH_AUTH_SOCK` unset (followup `i3hO`).
- Followup `5bp3` parts (a) and (b), which already landed in commit `79db192`.

## Current status

Planning is complete. All research has landed and every user decision is recorded:

- the [scope decisions](./notes/scope-decisions.md);
- the [stopped-drift consent policy](./notes/stopped-drift-consent-policy.md);
- the [SSH bind-source liveness](./notes/ssh-bind-source-liveness.md) research.

The consolidated behaviour this plan implements, including two planner resolutions for cases the sources left open, is in the [resolved design](./notes/resolved-design.md). The static findings gathered before the research are in [current-state findings](./notes/current-state-findings.md), and the live evidence is in the [root-cause investigation](./notes/root-cause-investigation.md).

Phase 1 and phase 2's first task have no open dependencies and can start in parallel.

## Overview

### Phase 1: stopped-start idempotency (5bp3(c) closure)

Tests only. Details are in the [phase summary](./phases/stopped-start-idempotency.md).

- `001-stopped-start-identity-specs` (`sonnet-med`): a no-change `create` → `stop` → `start` keeps `.Id` and `.Created`, for a default instance and the existing profile instance; a stopped instance started with a different `--profile` still recreates. The report declares `5bp3(c)` closeable.

This phase has no dependencies. It can run in parallel with phase 2's task 001, and every later task must keep it green.

### Phase 2: SSH socket pinning

Details are in the [phase summary](./phases/ssh-socket-pinning.md).

- `001-pin-ssh-bind-source` (`sonnet-high`): a dedicated compose variable for the SSH label and bind source; a socket-liveness helper; render-source selection for existing instances (pin when running, or when stopped with a live recorded socket; fall back to the live socket and set an SSH-dead indicator when stopped with a dead one; fail with `fix_ssh()`'s message when both are dead); a consented recreate adopts the live socket. Unit specs.
- `002-ssh-rotation-integration-specs` (`sonnet-med`, depends on 001): real-agent specs for running and stopped rotation, `fix-ssh`, and the dead-recorded-socket cases.

The phase comes before phase 3 so that phase 3's hash comparison never sees an SSH-only difference.

### Phase 3: Compose-hash drift detection

Details are in the [phase summary](./phases/compose-hash-drift-detection.md).

- `001-compose-hash-drift-predicate` (`sonnet-high`): a config-hash plus image-ID plus label drift predicate for running and stopped containers; `should_reset_firewall_handshake()` inherits it. Unit specs.
- `002-gate-start-enter-on-drift` (`opus-med`, depends on 001): reorder the `start`/`enter` arm so the gate follows `ensure_image`; add the consent gate for both states with the decline branches from the resolved design; skip the mounts-state write on a declined start.
- `003-drift-regression-integration-specs` (`sonnet-high`, depends on 002): pty-harness specs for `ANTHROPIC_API_KEY`, plugin dot-dir, `volume-maps` and `network.allow` drift, each stopped and running, plus the SSH-dead prompt and a full integration run re-verifying the firewall, readiness, handshake and `--remove-orphans` guards.

Tasks in this phase run sequentially.

### Phase 4: documentation updates

- `001-update-architecture-docs` (`sonnet-high`): update `docs/architecture.md` ("SSH agent forwarding is decoupled from the host path", "Config persistence and restore", "Binding the marker to this boot", "Plugin mount generation") and `docs/ai-sandbox-profiles-spec.md` (the declared-mounts "outside container identity" statements) to match the landed behaviour. Followup `80fo`'s `network.allow` label sentence is explicitly left alone.
