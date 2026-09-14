# Guard Handshake Reset On Idempotent Start/Enter

## Purpose and scope

Phase-boundary correctness review of task 001 (`001-fix-stale-handshake-state-on-restart.md`) found a real, high-confidence regression this fix introduces, verified empirically against a real Docker daemon:

`src/index.sh`'s `start`/`enter` dispatch arm calls the new `reset_firewall_handshake()` (src/utils.sh) unconditionally, immediately before an unconditional `docker compose ... up -d --remove-orphans`, with no branch that skips either step when the `ai-sandbox` container is already running with a matching config (the common `ai-sandbox <name> enter` case against a live session).

In that already-running case, `docker compose up -d` does **not** recreate the already-running `ai-sandbox` service, but it **does** restart the `firewall-init` sidecar service — an already-Exited, `restart: "no"`, `network_mode: service:ai-sandbox` one-shot service. `docker compose up -d` restarts such a service on every invocation even with no config change (confirmed empirically in task 001's review against a real Docker daemon with a minimal reproduction of this exact compose shape). Because `ai-sandbox` itself is not recreated, `docker/rootfs/etc/cont-init.d/03-init-firewall` — which only runs once per `ai-sandbox` container start — never reruns and never regenerates `expected-token`. `reset_firewall_handshake()` has just deleted that file immediately before this same `up -d`, so the restarted `firewall-init` sidecar finds no token file, waits out `AI_SANDBOX_FIREWALL_TOKEN_WAIT_TIMEOUT` (default 30s), and exits 1 with a "did not write a boot token within 30s" error.

Before task 001's fix, the same idempotent `up -d` on an already-running instance restarted the sidecar against the still-valid, unchanged token and it silently reapplied/re-verified successfully — no failure. Task 001's fix turns that previously-harmless idempotent path into a **guaranteed spurious `firewall-init` failure on every plain `ai-sandbox <name> enter` against an already-running instance** — exactly the class of defect (spurious firewall-handshake failure) task 001 exists to eliminate, just triggered by a different, far more frequently-hit path (routine `enter`, not `stop`→`start`).

The `ai-sandbox` container itself keeps running (it never depends on `firewall-init`'s later exit code once past its own boot), so the user's shell session is not disrupted — but the sidecar container is left in a failed state with an alarming error log, and the volume is left without `expected-token`/`applied` until the next real restart.

**Not a deviation from task 001's own instructions**: task 001's task document directed an unconditional `reset_firewall_handshake()` call at this site with no carve-out for the already-running/matching-config case. The implementer followed that direction faithfully; the gap is in this task's own design, being corrected now.

`src/utils.sh`'s `fix_ssh()` and `src/create.sh`'s `do_create()` call sites do **not** have this problem: `fix_ssh()` always force-recreates both `ai-sandbox` and `firewall-init` together (a fresh token is always regenerated), and `do_create()` only runs on genuinely new instances. This task is scoped to the `start`/`enter` arm in `src/index.sh` alone.

## Requirements

1. **Guard the `reset_firewall_handshake()` call in `src/index.sh`'s `start`/`enter` arm** so it does not run — and so the container pair is not spuriously disturbed — when this invocation will not actually cause `ai-sandbox` (and thus `03-init-firewall`) to (re)start. Concretely: skip the `reset_firewall_handshake()` call (and, if it's already side-effect-free in that case, leave `up -d` as-is; `up -d` alone is not the problem when `ai-sandbox` doesn't restart) when the existing `is_container_running()` and `running_config_matches()` helpers (already used elsewhere in `src/index.sh` for equivalent idempotency checks) both indicate the instance is already up and matching. Read how those two helpers are already combined at any existing call site in `src/index.sh` for the established pattern, and reuse it rather than inventing a new check.
2. **Do not weaken task 001's actual fix.** Every case task 001 fixed — a genuine `stop` → `start` cycle, where `ai-sandbox` really does (re)start — must still call `reset_firewall_handshake()` before `up -d`, unchanged. This task only adds a guard for the specific already-running/matching-config no-op case; it must not turn into a broader refactor of the `start`/`enter` arm's control flow.
3. **`fix_ssh()` and `do_create()` are out of scope.** Do not touch `src/utils.sh`'s `fix_ssh()` or `src/create.sh`'s `do_create()` — both are already correct per task 001's review.
4. **Update task 001's own document** (`001-fix-stale-handshake-state-on-restart.md`) is not required — this is a separate, standalone follow-up task addressing a gap found in review, not an amendment to task 001's own requirements.

## Validation

- New regression coverage (unit and/or integration, matching this project's existing conventions — `test/unit/ai_sandbox_spec.sh` for the branch logic, `test/integration/firewall_handshake_restart_spec.sh` or a new sibling spec for a real-Docker check) for: "start/enter against an already-running instance with matching config does not call `reset_firewall_handshake()` and does not cause `firewall-init` to exit non-zero or log a spurious 'did not write a boot token' error."
- Confirm, via a real Docker run if practical (this project's `test.integration` convention), that: (a) `ai-sandbox <name> enter` against a live, already-running, matching-config instance completes with `firewall-init` still in its prior successful state (not re-exited/failed), and (b) a genuine `stop` → `start` cycle still triggers the reset and still succeeds — i.e. task 001's own fix and its existing integration spec (`test/integration/firewall_handshake_restart_spec.sh`) still pass unmodified.
- `make lint` (shellcheck) passes with no new findings.
- `shellspec test/unit/ai_sandbox_spec.sh` passes in full (611+ examples, 0 failures — no regressions in the existing suite).

## Status

**Outcome: succeeded** (2026-09-14).

Added `should_reset_firewall_handshake()` (`src/utils.sh`), a small predicate
combining the existing `is_container_running()` + `running_config_matches()`
helpers (the same combination already used, negated, by the
`confirm_stop_running()` gate a few lines above the call site in
`src/index.sh`) — returns false only when the instance is already running
with a matching config. `src/index.sh`'s `start`/`enter` arm now calls
`reset_firewall_handshake()` only when this predicate is true, guarding
exactly the already-running/matching-config no-op case the phase review
flagged, while every case task 001 fixed (no container running, or a
running-but-mismatched config that will genuinely recreate) still resets
unchanged.

Extracted a named predicate function (rather than inlining the boolean
combination at the call site) to make the guard directly unit-testable —
following this file's own established pattern (`should_restore_config()`,
`should_force_proxy_label_fallback()`) for boolean helpers `src/index.sh`
consumes and `test/unit/ai_sandbox_spec.sh` exercises in isolation.

Validation:
- `make lint` (shellcheck): passed, no new findings.
- `shellspec test/unit/ai_sandbox_spec.sh`: 614 examples, 0 failures (includes
  3 new examples for `should_reset_firewall_handshake()`).
- New integration coverage:
  `test/integration/firewall_handshake_idempotent_start_spec.sh` — exercises,
  against a real Docker daemon: (a) a fresh create boots cleanly and the
  firewall-init sidecar exits 0; (b) a second `enter` against the same,
  already-running, matching-config instance succeeds, and the sidecar's
  unavoidable `up -d` restart (compose restarts the one-shot sidecar on every
  invocation regardless of whether `ai-sandbox` itself changes — confirmed
  empirically, not something this fix can or should prevent) still exits 0
  against the untouched, still-valid token, with no spurious "did not write a
  boot token" error; (c) a genuine `stop` → `start` cycle on the same instance
  still resets and still succeeds. Ran together with the existing
  `test/integration/firewall_handshake_restart_spec.sh` (task 001's own
  regression spec, unmodified): 15 examples, 0 failures, 0 warnings.

Files touched: `src/index.sh`, `src/utils.sh`,
`test/unit/ai_sandbox_spec.sh`,
`test/integration/firewall_handshake_idempotent_start_spec.sh` (new).

## Metadata

architectural_impact: false
