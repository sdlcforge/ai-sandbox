# Stopped Start Idempotency

## Purpose and scope

This is the phase summary for the plan's implementation phase. Its task breakdown is deferred until the root-cause research lands.

## Goals

- Make `start`/`enter` against a stopped, config-unchanged instance start the existing container rather than recreate it, preserving its writable layer.
- Scope the fix to the root cause demonstrated in `plan/notes/root-cause-investigation.md`.
- Keep stopped-container drift detection architecturally consistent with the running-container path: `running_config_matches()` and the env / label / comparison triad in `docs/architecture.md`'s "Config persistence and restore" section.
- Keep every genuine-drift recreate intact.
- Add test coverage: a no-change stop-then-start keeps `.Id` and `.Created`, and a genuine config change on a stopped instance still recreates.

This phase comes after the research because the fix shape depends entirely on which config-hash input is unstable. The possibilities are making `generate_volume_override()` deterministic, generalizing the drift check to stopped containers and choosing a non-recreating start when it matches, or something else.

## Inputs

- `plan/notes/root-cause-investigation.md`: the demonstrated root cause, with its repro commands and evidence.
- `plan/notes/scope-decisions.md`: the user's answers on policy for deliberately-out-of-identity inputs, and on scope if the symptom does not reproduce.
- Current source: `src/index.sh` (start/enter dispatch arm), `src/utils.sh` (`running_config_matches()`, `is_container_running()`, `should_reset_firewall_handshake()`, `reset_firewall_handshake()`, `wait_for_container_ready()`, `cleanup_stale_container()`, `warn_if_ssh_mount_stale()`), `src/volume-override.sh` (`generate_volume_override()`), `docker/docker-compose.yaml`.
- Existing specs to mirror or extend: `test/integration/profiles_label_start_no_recreate_spec.sh`, `docker_proxy_start_drift_spec.sh`, `firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, `start_ready_wait_spec.sh`, and `test/unit/ai_sandbox_spec.sh`.

## Outputs

- A `src/` change, built into `bin/ai-sandbox.sh` via `make build`, under which a config-unchanged stopped-instance `start`/`enter` restarts the same container.
- Unit and/or integration specs proving (a) no recreate without a change, asserting `.Id` and `.Created`, and (b) a recreate on a genuine change.
- A record of any `docs/architecture.md` statements the change makes stale, for the `doc-updates` phase.
