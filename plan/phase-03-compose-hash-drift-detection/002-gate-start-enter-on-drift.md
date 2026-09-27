# Gate Start Enter On Drift

## Purpose and scope

This task wires the drift predicate from `phase-03-compose-hash-drift-detection/001-compose-hash-drift-predicate.md` into the `start`/`enter` arm of `src/index.sh`, for both running and stopped containers. The result is that no existing container is recreated without consent. It implements the user's consent policy ([stopped-drift consent policy](../notes/stopped-drift-consent-policy.md)) with the planner resolutions recorded in the [resolved design](../notes/resolved-design.md), section "Consent gate (phase 3)". That note is authoritative. It changes `src/index.sh`, `src/utils.sh` and unit specs. Use the standard `implement-task` flow.

## Requirements

1. **Reorder the arm.** The current order is: gate (running only), `ensure_image`, `cleanup_stale_container`, handshake reset, `up -d --remove-orphans`, mounts-state write, `wait_for_container_ready`, `warn_if_ssh_mount_stale`, `run_enter_shell_if_requested`. The new order is:
   1. `ensure_image`;
   2. `cleanup_stale_container`;
   3. evaluate the drift predicate once, and record the container state (running or stopped) once;
   4. the consent gate (requirement 2);
   5. on a confirmed recreate, call phase 2's `adopt_ssh_source_for_recreate` (moving it from its phase 2 location);
   6. the handshake reset, guarded by `should_reset_firewall_handshake()`. Evaluate that guard from the already-computed state and drift result instead of re-running the predicate, if that can be done without duplicating logic;
   7. `up -d` with the branch's flags (requirement 3);
   8. the mounts-state write, **only** on the plain and recreate branches;
   9. `wait_for_container_ready || exit 1`, `warn_if_ssh_mount_stale`, `run_enter_shell_if_requested`, as today.
2. **Consent gate**, for an existing container with drift. Reuse `confirm_stop_running()` so `AUTO_YES` and non-TTY auto-confirm behave exactly as today.
   - **Running:** keep today's prompt text (`stop the running sandbox and recreate it with the requested options`). Decline: exit 1 with the container untouched. This is unchanged.
   - **Stopped:** use a prompt reason that does not claim the sandbox is running, for example `recreate the stopped sandbox with the changed configuration (anything changed inside the container outside mounted volumes will be lost)`. Decline: see requirement 3.
   - **Stopped, and phase 2's SSH-dead indicator is set:** before the prompt, print a line (plain stderr, not `qecho`) saying the SSH agent socket the container was created with (the recorded path) is gone, so the container can only be started by recreating it, and that `ai-sandbox <name> fix-ssh` does this non-interactively.
   - Without drift, do not prompt, in either state.
3. **Branch flags.**
   - Plain (no drift) or confirmed recreate: `up -d --remove-orphans`, as today.
   - Declined, stopped, SSH-dead indicator **not** set: `up -d --no-recreate --remove-orphans`, then print a notice to stderr (plain `echo`, so `--quiet` does not hide it) that the requested or detected configuration changes were **not** applied and the container was started as it was created.
   - Declined, stopped, SSH-dead indicator set: exit 1 before any `up -d`, with the container untouched, and a message naming `fix-ssh` and re-running with `--yes` (planner resolution, see the resolved design).
4. **Decline-branch invariants** (stopped, `--no-recreate`):
   - the handshake reset still runs, because `ai-sandbox` genuinely restarts;
   - `_vo_write_mounts_state` must not run (followup `fism` write-after-success: the container kept its creation-time binds);
   - `wait_for_container_ready` still runs and still gates the exit code;
   - a stale `firewall-init` environment (for example `AI_SANDBOX_GITHUB_CIDRS`) is the accepted cost.
5. **Dropped-capability decline check.** Verify what happens when a user declines an explicit `start --profile <X>` that drops a sidecar-bearing capability (for example a `docker`-capability instance started with a non-docker profile set) on a stopped instance. `--remove-orphans` would tear down the proxy sidecar while the unchanged `ai-sandbox` container still expects it. Record the observed behaviour in the task report. If the container is left in a broken state, do **not** design a fix in this task: report it in `flagged_for_manager` with the reproduction.
6. **Update the arm's comments** to describe the new order and why the gate must follow `ensure_image`. Keep the `--remove-orphans` (followup `iLwl`) and handshake (followup `2ST6`, phase-01/002) rationale.
7. **Unit specs** in `test/unit/ai_sandbox_spec.sh`, for whatever parts of the arm can be exercised in isolation (a function extracted from the arm, if you choose to extract one, makes this easier). At minimum, cover: the stopped prompt text, the SSH-dead explanatory line and abort, and the decline branch skipping the mounts-state write.
8. Run `make build` after the `src/` edits.

## Validation

- `make build` succeeds.
- `make lint` passes, run on its own.
- `make test.unit` passes, run on its own.
- Manual pty check against a real Docker daemon, with a staged `HOME`, using the harness `printf 'n\n' | script -q /dev/null ./bin/ai-sandbox.sh <name> start`:
  - stopped instance plus `ANTHROPIC_API_KEY=dummy`: the prompt is shown, `.Id` is unchanged, the container is running, and the not-applied notice is printed;
  - running instance plus the same change: the prompt is shown, `Aborted.`, exit 1, `.Id` unchanged;
  - a no-change `start` on either state: no prompt.
  - Report the observed outputs.
- Every existing integration guard passes: `test/integration/firewall_handshake_restart_spec.sh`, `test/integration/firewall_handshake_idempotent_start_spec.sh`, `test/integration/start_ready_wait_spec.sh`, `test/integration/docker_proxy_start_drift_spec.sh`, `test/integration/docker_proxy_dropped_profile_spec.sh`, `test/integration/docker_proxy_explicit_profile_override_spec.sh`, `test/integration/lifecycle_spec.sh`, and phase 1's and phase 2's specs.

## Metadata

architectural_impact: true

## Assumptions

- The previous task (the predicate) and all of phase 2 have landed.
- Integration specs run with a non-TTY stdin, so they auto-confirm. Existing specs that rely on a recreate of a stopped instance (for example phase 1's `--profile` example and `test/integration/docker_proxy_dropped_profile_spec.sh`) must keep passing unchanged.
- `confirm_stop_running()` keeps its name. Renaming it is out of scope.

## References

- [Resolved design](../notes/resolved-design.md), sections "Consent gate (phase 3)", "Declining when the recorded socket is dead" and "Decline-branch constraints on a stopped instance".
- [Stopped-drift consent policy](../notes/stopped-drift-consent-policy.md), the user's answer.
- [Root-cause investigation](../notes/root-cause-investigation.md): Q4 "Candidate A" and "Candidate D", and "Environment" (the pty harness).
- [SSH bind-source liveness](../notes/ssh-bind-source-liveness.md): Q1(d) (why `--no-recreate` cannot start a stopped container whose recorded socket is dead).
- Source: `src/index.sh` (the `start`/`enter` arm, near line 812); `src/utils.sh` (`confirm_stop_running`, `should_reset_firewall_handshake`, `reset_firewall_handshake`, `wait_for_container_ready`, `cleanup_stale_container`, `warn_if_ssh_mount_stale`); `src/volume-override.sh` (`_vo_write_mounts_state`).

## Checkpoint hints

- After reordering the arm with the running-only gate behaviour unchanged, confirming that the existing guards pass.
- After adding the stopped-state gate and the decline branches.
- After the unit specs.

## Status

- **Outcome:** succeeded, 2026-09-27. One open item for the manager: requirement 5 reproduced a broken state (see "Dropped-capability decline check" below).
- **Changed files:** `src/index.sh` (the `start`/`enter` arm, reordered), `src/utils.sh` (new `start_consent_gate()` and `start_compose_up()`; `should_reset_firewall_handshake()` accepts precomputed state and drift; `confirm_stop_running()` takes an optional decline text; comment updates), `test/unit/ai_sandbox_spec.sh`.
- **Design:** the arm now runs `ensure_image`, then `cleanup_stale_container`, then `container_config_drifted` and `is_container_running` once each. Next comes `start_consent_gate`, which sets `START_UP_MODE` to `plain`, `recreate` or `keep`, calls `adopt_ssh_source_for_recreate` on a confirmed recreate, and returns 1 on an abort. Then `should_reset_firewall_handshake "$running" "$drift_rc"` and the handshake reset, then `start_compose_up "$START_UP_MODE"`, then the readiness wait, the SSH warning and the shell.
  - `keep` runs `up -d --no-recreate --remove-orphans`, prints the not-applied notice and skips `_vo_write_mounts_state`.
  - A stopped container that is declined while the recorded SSH socket is dead exits 1 before any `up -d`.
  - `confirm_stop_running` prints `Not recreating.` instead of `Aborted.` when a stopped container is declined, because that path does not abort.
  - `running_config_matches()` no longer has a production caller. It is kept for its unit coverage.
- **Validation:**
  - `make build`: ok.
  - `make lint`: ok.
  - `make test.unit`: 832 examples, 0 failures.
  - Integration guards (the 7 listed specs, plus `stopped_start_identity_spec.sh`, `ssh_socket_pinning_spec.sh` and `profiles_label_start_no_recreate_spec.sh`): 73 examples, 1 failure. The failure is the pre-existing, already documented `ssh_socket_pinning_spec.sh` "running, recorded socket dead, no drift" example (hioY: the spurious rebuild's `build --ssh` fails on the dead socket inside `ensure_image`).
- **Manual pty check** (real Docker, staged HOME):
  - Running, no change: no prompt, `.Id` unchanged.
  - Running with `ANTHROPIC_API_KEY=dummy`: `About to stop the running sandbox and recreate it with the requested options. Continue? [y/N] Aborted.`, exit 1, `.Id` unchanged.
  - Stopped with `ANTHROPIC_API_KEY=dummy`, answered n: the stopped prompt is shown, then `Not recreating.`, then the `Notice: ... NOT applied ...` line. Exit 0, `.Id` unchanged, container running, `mounts-state.json` not rewritten.
  - Stopped, no change: no prompt, same `.Id`, running.
  - Stopped with drift, answered y: the container is recreated, and `mounts-state.json` is rewritten.
- **Harness caveat:** input typed before the prompt (`printf 'n\n' | script ...`) is consumed by the `docker compose build` that `ensure_image` now runs before the gate (hioY's spurious rebuild). A pre-typed `y` is therefore read as a decline. The `n` checks are unaffected, because an empty answer is also a decline. Delaying the input until the prompt is shown (`(sleep N; printf 'y\n') | script ...`) works.
- **Dropped-capability decline check (requirement 5):** this reproduces, and it leaves the container broken.
  1. Create an instance with `--profile docker`, then stop it.
  2. Run `start --profile base` and answer n.
  3. `--remove-orphans` removes `ai-sandbox-<name>-docker-proxy`. `ai-sandbox` starts with `--no-recreate`. `firewall-init` restarts with its creation-time docker environment and fails with `iptables ... host/network 'docker-socket-proxy' not found` (exit 2).
  4. `03-init-firewall` never confirms, so every later `cont-init` script refuses to run (fail closed) and the container halts with `Exited (1)`.
  5. The launcher prints the not-applied notice, then `Error: sandbox '<name>' stopped while it was still initializing.`, and exits 1.
  6. A later plain `start` (no `--profile`) recovers without a prompt: the proxy is recreated and the container starts normally.
  This is reported to the manager and not fixed here, as the task requires.
