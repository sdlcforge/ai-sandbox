# Compose Hash Drift Detection

## Purpose and scope

This is the phase summary for the general drift-detection fix. Today, `running_config_matches()` (`src/utils.sh`) compares a hand-maintained list of 17 `ai.sandbox.*` labels plus the image tag. Compose, however, recreates `ai-sandbox` whenever the hash of the **entire** rendered service config, or the image ID, differs from what the existing container carries. Any input in the second set but not the first silently recreates the container. The research confirmed four such inputs still live once the SSH socket is pinned (the previous phase):

- `ANTHROPIC_API_KEY` set or changed;
- plugin dot-dir auto-mounts (`installed_plugins.json` plus an existing `~/.<plugin>`);
- `~/.config/ai-sandbox/volume-maps` edits;
- profile `network.allow` edits.

For a **running** container this happens with no consent prompt, which contradicts the documented "never recreate a running container without asking" design. For a **stopped** container there is no gate at all. Evidence and the recommended design ("Candidate A") are in [root-cause investigation](../notes/root-cause-investigation.md). The user's decision to fix this in this plan is in [scope decisions](../notes/scope-decisions.md).

## Goals

- Introduce a general drift predicate for an existing `ai-sandbox` container, running **or** stopped. The predicate is "`up -d` would recreate it": either the expected config-hash from `docker compose -p "$COMPOSE_PROJECT" $COMPOSE_FILES config --hash ai-sandbox` differs from the container's `com.docker.compose.config-hash` label, or the container's `.Image` differs from `docker image inspect -f '{{.Id}}' "$AI_SANDBOX_IMAGE_TAG"`.
  - The researcher verified that the two hash values match byte for byte in practice.
  - The image-ID half must be evaluated **after** `ensure_image`. Today the consent gate runs before `ensure_image` (`src/index.sh`, the start/enter arm), so the gate has to move to after it.
  - Keep the existing label comparison as a diagnostic aid, for example to explain in the prompt what differs, or fold it in. Either way, running-container and stopped-container detection must be **one** mechanism, not two.
- Gate the start/enter arm on the new predicate for both container states. The consent policy for the **stopped** case, and the decline branch for each state, are specified in [resolved design](../notes/resolved-design.md). Firm constraints:
  - No silent recreate of an existing container on host-state drift.
  - `confirm_stop_running()`'s existing auto-confirm under `AUTO_YES` or a non-TTY stdin is unchanged, so scripted and test runs behave as today.
  - Do **not** use `up -d --no-recreate` or `docker compose start` as the default path. The research found that `--no-recreate` applies to every service, so `firewall-init` would restart with a stale `AI_SANDBOX_GITHUB_CIDRS`, and that it would silently ignore an explicit `start --profile X`. `docker compose start` also skips `--remove-orphans`. `up -d --no-recreate --remove-orphans` is acceptable **only** as the branch taken after a user explicitly declines a recreate.
- `should_reset_firewall_handshake()` should inherit the stricter predicate. The handshake reset then runs on every real `ai-sandbox` restart or recreate, including the ones that are silent today, which closes the reopened `2ST6` stale-token window. It must still **not** run when `up -d` is a no-op against a running, matching container. That is the phase-01/002 constraint documented in its header comment.
- Re-verify against the actual diff:
  - `firewall-init` still re-applies rules to a restarted container's fresh network namespace, on both the recreate path and any declined, no-recreate path;
  - `wait_for_container_ready()` still behaves correctly, including the `StartedAt`-freshness marker check;
  - `should_reset_firewall_handshake()` / `reset_firewall_handshake()` behave as stated above;
  - `--remove-orphans` semantics (followup `iLwl`) are preserved.
  - Existing guards: `test/integration/firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, `start_ready_wait_spec.sh`, `docker_proxy_start_drift_spec.sh`, `docker_proxy_dropped_profile_spec.sh`, and the previous phases' specs.
- Add regression specs for each of the four inputs above, against both a stopped and a running container. Each spec proves that the input now goes through the consent gate instead of silently recreating:
  - with a declining answer, the container ID is unchanged and the prompt was shown;
  - with a confirming answer (or non-TTY auto-confirm), the container is recreated.
  - The research's harness for observing the gate is `printf 'n\n' | script -q /dev/null <cli> <name> start`, which provides a real pty. The research also suggests `AUTO_YES` inversion. The phase decomposer should pick whichever works reliably inside `shellspec`.

## Inputs

- The previous phase's SSH socket pinning. Without it, this phase's predicate would prompt on every socket rotation.
- [Root-cause investigation](../notes/root-cause-investigation.md): Q2, Q3, Q4 ("Candidate A", "Candidate D", "Suggested shape for the plan"), and the harness details under "Environment".
- [Scope decisions](../notes/scope-decisions.md), plus the user's answer in [stopped-drift consent policy](../notes/stopped-drift-consent-policy.md).
- Source: `src/index.sh` (the start/enter arm: gate, `ensure_image`, `cleanup_stale_container`, handshake reset, `up -d --remove-orphans`), and in `src/utils.sh`: `running_config_matches()`, `should_reset_firewall_handshake()`, `confirm_stop_running()`, `is_container_running()`, `is_container_running_or_stopped()`, `ensure_image()`, `reset_firewall_handshake()`, `wait_for_container_ready()`, `cleanup_stale_container()`. Also `src/volume-override.sh` (`generate_volume_override()`) and `docker/docker-compose.yaml`.
- Existing unit coverage of `running_config_matches()` / `should_reset_firewall_handshake()` in `test/unit/ai_sandbox_spec.sh`, which will need updating for the new predicate.

## Outputs

- A `src/` change, built with `make build`, implementing the Compose-hash plus image-ID drift predicate and the gate for both container states.
- Updated unit specs for the predicate and the handshake-reset guard.
- Integration regression specs for `ANTHROPIC_API_KEY`, plugin dot-dir, `volume-maps`, and `network.allow` drift, stopped and running.
- A list of `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` statements made stale, for the `doc-updates` phase. Known candidates:
  - "Config persistence and restore" (the `running_config_matches()` dimension enumeration and its "explicit invocation always wins" prose);
  - "Binding the marker to this boot", which names `volume-maps` / plugin dot-dir / same-tag rebuild as undetected recreate triggers;
  - "Plugin mount generation" / the declared-mounts sections' "outside container identity" statements.

## Resolved question

The user accepted the recommended stopped-drift policy: a stopped instance with drift gets the same consent prompt as a running one, a declined stopped instance starts as-is with `up -d --no-recreate --remove-orphans` plus a not-applied notice, and a declined running instance still aborts. The answer is in [stopped-drift consent policy](../notes/stopped-drift-consent-policy.md). The full gate table, including the planner's resolution for a declined stopped instance whose recorded SSH socket is dead (abort, because starting as-is is impossible), is in [resolved design](../notes/resolved-design.md).

## Out of scope

- The "perpetual rebuild" finding (followup `hioY`). An image-ID change remains a legitimate recreate trigger here.
- The `network.allow` docs/label mismatch (followup `80fo`).
- The raw `docker compose` catch-all passthrough in `src/index.sh`, for example a bare `ai-sandbox <name> up`, which has never had a consent gate. It is noted for the manager, not changed here.
