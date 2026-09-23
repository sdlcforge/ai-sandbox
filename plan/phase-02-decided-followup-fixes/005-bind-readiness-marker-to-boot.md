# Bind Readiness Marker To Boot Start

## Purpose and scope

This task fixes a **major security finding** from Phase 2's boundary-gate security review of task 003 (fFSX, `003-block-start-until-cont-init-completes.md`). This is a novel, security-critical fix — not a quick patch — so the `## Procedure` in that same task's role docs applies with the same rigor.

`wait_for_container_ready()` (`src/utils.sh`) treats the presence of the `boot-complete` marker on the persistent `firewall-handshake` named volume as proof the *current* boot has finished. The only thing that clears a previous lifecycle's marker is `reset_firewall_handshake()`, called from the `start`/`enter` arm only when `should_reset_firewall_handshake()` returns true — which it does not when the container is already running and `running_config_matches()` reports a match.

`running_config_matches()` compares only the image tag string and the `ai.sandbox.*` labels. It does **not** see every reason Docker Compose can recreate a container: a `volume-maps` edit, a new `~/.<plugin>` dot-dir, a changed `file://` marketplace path, or a same-tag image rebuild can all change Compose's own service config hash and trigger a silent recreate that `should_reset_firewall_handshake()` never detects. `docs/ai-sandbox-profiles-spec.md`'s "Why a file, not a label" section already documents that Compose can recreate a container `running_config_matches()` says still matches — this task closes the consequence of that known gap for the readiness marker specifically.

On that path: the recreated container mounts the same volume, which still holds the old `boot-complete` marker (and the stale `expected-token` from the pre-existing followup `2ST6` window). `wait_for_container_ready()`'s first `docker exec test -f` succeeds immediately. `start` exits 0, or `enter` attaches a shell, while the new boot's cont-init chain — including the firewall handshake — is still running or about to halt. This is exactly the failure mode fFSX was written to close (a launcher reporting success on a boot that then halts); it does not hold on this path.

In scope:

- `src/utils.sh`'s `wait_for_container_ready()`: bind marker acceptance to the current container start, not only to a clear that happened beforehand.
- Any small helper needed to read the container's boot start time and the marker's write time.
- Unit and integration specs proving the fix.
- `docs/ai-sandbox-profiles-spec.md`'s "Persisted mounts state for `detail`" / readiness-marker documentation, if it needs a note about this binding (check first; may not need one).

Out of scope:

- `running_config_matches()` itself, or making it detect every Compose recreate trigger. The recommended fix works regardless of *why* Compose recreated the container.
- The `2ST6` stale-`expected-token` window — pre-existing, tracked separately, and the fix below does not need to touch it (though it may incidentally narrow it; note if so, don't chase it).
- The in-container-root forgery residual (a session with root inside the container can still `sudo touch` the marker or its timestamp) — flagged separately by the same review as a lower-severity, accepted residual of the whole readiness-signal design (the signal was never meant to defend against a hostile *in-container* root, only against benign boot-timing races). Document this limit; do not try to solve it here.

## Requirements

1. **Bind the marker to this boot.** In `wait_for_container_ready()`, before trusting a `test -f` success on the marker, confirm the marker was written at or after the *current* container's start:
   - Read the container's `.State.StartedAt` via `docker inspect`.
   - Read the marker's write time inside the container, e.g. `docker exec -u root <c> stat -c %Y <marker>` (or an equivalent that doesn't require a new binary in the image).
   - Both timestamps come from the same Docker VM kernel clock, so a direct comparison is valid without clock-skew handling.
   - Accept the marker only when its mtime is `>=` `StartedAt`. Otherwise, treat it exactly as "not yet present" and keep polling (it may still be written fresh before the timeout) — do not treat a stale marker as an immediate failure, since the current boot may legitimately still be in progress and about to write a fresh one.
2. **Preserve the idempotent fast path.** The common case — an already-running container whose marker was written by *this* start — must still return promptly (no added sleep, no extra round trip beyond the one new `docker inspect`/`stat` pair).
3. **No change to the marker producer.** `docker/rootfs/etc/cont-init.d/12-mark-boot-complete` is unaffected; this is a reader-side fix only.
4. **Tests.**
   - Unit (`test/unit/ai_sandbox_spec.sh`, extend the `wait_for_container_ready()` Describe block): a marker mtime before `StartedAt` is treated as absent and polling continues; a marker mtime at/after `StartedAt` returns success; `docker inspect`/`stat` calls stubbed per the file's existing `CALL_LOG` convention.
   - Integration: reproduce the actual failure mode — start an instance, then trigger a Compose recreate that `running_config_matches()` would not catch (e.g. edit `volume-maps` between two `start` calls, or force a config-hash change some other way that doesn't change the image tag or `ai.sandbox.*` labels) and assert `start` now waits for the new boot's marker instead of returning immediately on the stale one. If a config-hash-changing recreate can't be triggered deterministically in the test harness, a `docker exec`-stubbed unit example that directly forces a stale-mtime marker into the volume is an acceptable substitute for the integration case — justify whichever you pick in the report.
5. **Docs.** If `docs/ai-sandbox-profiles-spec.md` or `docs/architecture.md` describe the readiness signal's guarantee in a way this fix changes (e.g. from "never stale" to "never stale across a start this code path observes"), correct the wording. Do not expand scope beyond what's already there.

## Validation

- `make lint` and `make test.unit` pass.
- The new/extended unit example(s) pass, and demonstrate both the stale-marker-ignored and fresh-marker-accepted paths.
- The reproduction case from Requirement 4 (integration or unit substitute) passes and, run against the pre-fix code, fails (red-then-green).
- Existing `start_ready_wait_spec.sh` and `firewall_fail_closed_launcher_spec.sh` examples still pass unmodified in behavior (only the internal implementation of `wait_for_container_ready()` changes).

## Metadata

architectural_impact: true

## Assumptions

- The container and its Docker VM share one kernel clock, so `StartedAt` and the marker's mtime are directly comparable with no skew handling needed.
- `docker inspect -f '{{.State.StartedAt}}'` and a `stat`-equivalent are both available without adding new binaries to the image (busybox/coreutils `stat` should already be present; verify and record in the report if not).

## References

- Phase 2 boundary-gate security review, finding `security-001` (major, medium confidence): stale readiness marker across an undetected Compose recreate.
- `plan/phase-02-decided-followup-fixes/003-block-start-until-cont-init-completes.md`: the original fFSX implementation and its Status section (the mechanism this task hardens).
- `docs/ai-sandbox-profiles-spec.md`: "Why a file, not a label" (documents the pre-existing gap `running_config_matches()` has relative to Compose's own recreate behavior).
- `src/utils.sh`: `wait_for_container_ready()`, `reset_firewall_handshake()`, `should_reset_firewall_handshake()`, `running_config_matches()`.

## Checkpoint hints

- After the `StartedAt`/mtime binding is implemented and the unit examples pass.
- After the reproduction case (integration or unit substitute) is green.

## Status

(to be filled in by the implementing agent)
