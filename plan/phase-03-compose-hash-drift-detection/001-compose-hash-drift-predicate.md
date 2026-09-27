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

## Status

**Outcome: succeeded** (2026-09-27).

- Added `container_config_drifted()` (`src/utils.sh`): returns 2 (no container), 0 (drift: compose config-hash mismatch, image-ID mismatch, or a `container_labels_match()` mismatch), or 1 (no drift). Compares Compose's own `docker compose -p "${COMPOSE_PROJECT}" ${COMPOSE_FILES} config --hash ai-sandbox` output against the container's `com.docker.compose.config-hash` label, and `docker image inspect -f '{{.Id}}' "${AI_SANDBOX_IMAGE_TAG}"` against the container's `.Image`, both read together with the existence check in one `docker inspect -f '{{.Image}}<sep>{{config-hash}}'` call. On a failed/empty `config --hash` or a failed image inspect, fails toward drift (returns 0) and prints a one-line `warn:` to stderr.
- Requirement 2 ("one mechanism, not two"): extracted `running_config_matches()`'s label/derived-value comparison body into `container_labels_match()` (no existence/running-state check of its own, so it works for a stopped container too). `running_config_matches()` is kept as a thin wrapper (`is_container_running() || return 2; container_labels_match()`) because `src/index.sh`'s existing recreate-confirmation gate (line ~829) still calls it directly and this task does not touch `src/index.sh` (Requirement 4 / Assumption 2) — its 2/1/0 contract and behavior are unchanged.
- Requirement 3: `should_reset_firewall_handshake()` now reads `! { is_container_running && ! container_config_drifted; }`, inheriting the general predicate. The phase-01/002 "running AND NOT drifted -> skip reset" constraint is preserved and covered by its own spec examples.
- Requirement 4: call-order/header comments added to `container_config_drifted()` documenting it is only meaningful after `ensure_image()` and after phase 2's SSH render source export. No call site was moved; `src/index.sh` is unchanged by this task.
- Task-caused drift fix (bucket 3, `[task-caused-drift]`): updated a comment above `wait_for_container_ready()` (`src/utils.sh`, near the freshness-check rationale) that asserted `should_reset_firewall_handshake()`'s check "does not see" volume-maps/plugin-dot-dir/marketplace-path/same-tag-rebuild triggers -- now false since `should_reset_firewall_handshake()` uses `container_config_drifted()`, which does see all four. Updated to state this and reframe the freshness check as defense in depth.
- Live hash-equality check (Requirement 1, last bullet): confirmed against a real, throwaway instance created and deleted during implementation (isolated staged `HOME`, `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`). `docker compose -p ... config --hash ai-sandbox` printed `ai-sandbox fdf07b07de97c53710bc9ca5a337710709129603e6b88cdd0d1022a1fb019383`; the container's `com.docker.compose.config-hash` label was `fdf07b07de97c53710bc9ca5a337710709129603e6b88cdd0d1022a1fb019383` -- byte-for-byte match, consistent with the researcher's finding. The throwaway instance and its network were deleted afterward; nothing was left in `docker ps -a`.
- Label-dimension coverage count (Requirement 5 / Validation): before this task, `running_config_matches()`'s Describe block held 28 examples (1 "no container" existence-gate example + 27 label/derived-value dimension examples). After: `container_labels_match()`'s new Describe block holds all 27 dimension examples (moved, `docker()` mocks simplified to drop the now-unneeded `.State.Status` branch since this helper makes no `is_container_running()` call); `running_config_matches()`'s Describe block now holds 3 thin-wrapper examples (the original "no container" example plus 2 new stub-based match/mismatch examples). Net: no loss of label-dimension coverage (27 before, 27 after). Total spec-file `It` count went from 600 to 612 (+12: the 27 label-dimension examples net to 0 change in count since they moved rather than duplicated; the net +12 is 2 new `running_config_matches()` wrapper examples + 10 new `container_config_drifted()` examples + 0 net change to `should_reset_firewall_handshake()`'s 3 examples, which were updated in place, not added).

### Validation run

- `make build`: succeeds.
- `make lint`: clean, 0 findings.
- `make test.unit` (full suite, run on its own): 688 examples, 0 failures.
- `shellspec test/integration/firewall_handshake_restart_spec.sh test/integration/firewall_handshake_idempotent_start_spec.sh test/integration/start_ready_wait_spec.sh` (staged `HOME`): 17 examples, 0 failures.
- Phase 1's and phase 2's specs (staged `HOME`): `shellspec test/integration/stopped_start_identity_spec.sh test/integration/profiles_label_start_no_recreate_spec.sh test/integration/ssh_socket_pinning_spec.sh`: 41 examples, 1 failure. The failure is `ssh_socket_pinning_spec.sh`'s "a running container the recorded socket then dies with no other drift: a running-container start is a no-op exits 0" example, exiting 1 instead of 0. This is the **same pre-existing failure phase-02 task 002's own Status section already documents** ("The one failure is the 'Running, recorded socket dead, no drift' example (exits 0): it got exit 1") -- this task changes only `src/utils.sh` (the drift predicate and label-comparison helper) and `test/unit/ai_sandbox_spec.sh`; it does not touch `src/index.sh`'s SSH-render-source selection logic that this failure lives in, so it is unrelated and confirmed pre-existing, not a regression introduced here.
- No leftover `ai-sandbox-*` containers/networks/volumes from any of the above runs or from the live hash-equality check's throwaway instance were found in `docker ps -a` after the runs.
