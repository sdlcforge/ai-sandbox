# Compose Hash Drift Predicate

## Purpose and scope

`running_config_matches()` (`src/utils.sh`) decides "would `up -d` recreate the container?" by comparing a hand-maintained list of 17 `ai.sandbox.*` labels plus the image tag. Compose actually recreates whenever the hash of the **whole** rendered service config, or the image ID, differs. The research confirmed four inputs that still slip through once SSH pinning is in place: `ANTHROPIC_API_KEY`, plugin dot-dir auto-mounts, `~/.config/ai-sandbox/volume-maps` edits, and profile `network.allow` edits.

This task adds a general drift predicate based on Compose's own config-hash plus the image ID. It works for running **and** stopped containers. It changes `src/utils.sh` and the unit specs only. Wiring the predicate into the `start`/`enter` arm is the next task (`phase-03-compose-hash-drift-detection/002-gate-start-enter-on-drift.md`). Use the standard `implement-task` flow.

## Requirements

1. **Predicate.** Add a function in `src/utils.sh`, for example `container_config_drifted`, that returns:
   - `2` when no `ai-sandbox` container exists for this instance;
   - `0` (drifted) when the container exists and **any** of these holds:
     - the output of `docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} config --hash ai-sandbox` (take the hash field of its `<service> <hash>` output) differs from the container's `com.docker.compose.config-hash` label;
     - the container's `.Image` differs from `docker image inspect -f '{{.Id}}' "${AI_SANDBOX_IMAGE_TAG}"`;
     - the existing label comparison reports a mismatch (see requirement 2);
   - `1` (no drift) otherwise.
   - If the hash cannot be computed (the `config --hash` call fails or prints nothing) or the image cannot be inspected, treat that as drift (return 0) and print a one-line `warn:` to stderr naming what failed. Failing toward a prompt is safer than failing toward a silent recreate.
   - Read the container's state, labels and `.Image` in a single `docker inspect` where practical (the followup `4DzF` pattern already used by `running_config_matches()`).
   - The researcher verified the two hash values match byte for byte (`93b2452e…` and `c910e610…` in [root-cause investigation](../notes/root-cause-investigation.md), Q2). Confirm this against a live container while implementing and report the check.
2. **One mechanism, not two.** Refactor `running_config_matches()`'s label comparison so it no longer requires a running container: extract it into a helper usable for both states (for example `container_labels_match`), and have the predicate include it. Keep `running_config_matches()` only if another caller needs it; otherwise replace its call sites. The label comparison stays because its fields can explain *what* differs. Optionally expose the first mismatching dimension so the next task can show it in the prompt, but that is not required.
3. **Handshake reset inherits the predicate.** Change `should_reset_firewall_handshake()` to "not (container is running and the predicate reports no drift)". Update its header comment. The phase-01/002 constraint, which forbids a reset before a no-op `up -d` against a running, matching container, must still hold.
4. **Call-order contract.** The predicate is only meaningful after `ensure_image` (a rebuild can change the image ID) and after the SSH render source has been exported (phase 2). State this in the function's header comment. Do not move any call site in this task. The next task does that.
5. **Unit specs** in `test/unit/ai_sandbox_spec.sh`, mocking `docker` in the existing style:
   - no container: returns 2;
   - running container, hash and image match, labels match: returns 1;
   - stopped container, same: returns 1;
   - hash differs (running and stopped): returns 0;
   - image ID differs: returns 0;
   - hash matches but one label differs: returns 0;
   - `config --hash` fails: returns 0 and warns;
   - `should_reset_firewall_handshake()`: false only for running and not drifted, true for running and drifted, stopped, and no container.
   - Update or replace the existing `running_config_matches()` examples (around lines 1959 to 2730) so every dimension they cover is still covered through the new helper. Do not delete coverage.
6. Run `make build` after the edits.

## Validation

- `make build` succeeds.
- `make lint` passes, run on its own.
- `make test.unit` passes, run on its own, with no net loss of label-dimension coverage. Compare the count of label-comparison examples before and after, and list it in the report.
- The live hash-equality check from requirement 1 is reported: for a freshly created instance, the `config --hash ai-sandbox` output equals the container's `com.docker.compose.config-hash` label.
- Existing integration guards still pass: `test/integration/firewall_handshake_restart_spec.sh`, `test/integration/firewall_handshake_idempotent_start_spec.sh`, `test/integration/start_ready_wait_spec.sh`, and phase 1's and phase 2's specs.

## Metadata

architectural_impact: true

## Assumptions

- Phase 2 has landed. Without SSH pinning, this predicate would report drift on every socket rotation.
- Until the next task lands, the existing running-only confirm gate in `src/index.sh` still calls whatever `running_config_matches()` became. Keep that gate behaviourally equivalent or stricter in this task. It must not start prompting on a no-change `start` or `enter`.

## References

- [Resolved design](../notes/resolved-design.md), "Terms" (drift definition) and "Handshake reset".
- [Root-cause investigation](../notes/root-cause-investigation.md): Q2, Q3, Q4 "Candidate A".
- [Phase summary](../phases/compose-hash-drift-detection.md).
- Source: `src/utils.sh` (`running_config_matches`, `should_reset_firewall_handshake`, `is_container_running`, `is_container_running_or_stopped`, `ensure_image`); `test/unit/ai_sandbox_spec.sh`.
