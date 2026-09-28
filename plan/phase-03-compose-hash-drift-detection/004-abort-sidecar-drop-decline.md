# Abort Decline On Sidecar Drop

## Purpose and scope

`phase-03-compose-hash-drift-detection/002-gate-start-enter-on-drift.md`'s Requirement 5 reproduced a real regression and, per that task's Status, left it unfixed on purpose: when a user declines an explicit `start --profile <X>` that drops a sidecar-bearing capability (for example, a `docker`-capability instance later started with a non-docker profile set) on a **stopped** instance, `start_consent_gate()` (`src/utils.sh`) falls through to `START_UP_MODE=keep`, and `start_compose_up()`'s `up -d --no-recreate --remove-orphans` then tears down the `docker-socket-proxy` sidecar while the unchanged `ai-sandbox` container still expects it — `firewall-init` restarts against the missing sidecar, fails, and the container exits. The user's decision (already obtained, see "Recent discussion and work" for this plan): treat this exactly like the existing dead-recorded-SSH-socket decline case — **abort before `up -d`**, printing a message and leaving the container untouched — rather than running the sidecar-dropping `--no-recreate --remove-orphans`. This task adds that abort condition to `start_consent_gate()`'s stopped-decline branch. It changes `src/utils.sh` and unit specs only. Use the standard `implement-task` flow.

## Requirements

1. **Detect the case.** In `start_consent_gate()` (`src/utils.sh`), the persisted container's actual docker-proxy capability is read via `is_docker_proxy_label_true()` (reads the container's `ai.sandbox.docker-proxy` label — the instance's real, persisted state). This invocation's resolved composition is `EFFECTIVE_PROXY` (`src/index.sh`, computed and exported before command dispatch, so it is already set by the time `start_consent_gate()` runs — read it as a global, the same way the function already reads `SSH_RECORDED_SOCK_DEAD` and `SANDBOX_NAME`). The case to detect: the persisted container currently has the sidecar (`is_docker_proxy_label_true` true) but this invocation's resolved composition would drop it (`EFFECTIVE_PROXY` not `"true"`).
2. **Scope: stopped-decline only.** This condition is only reachable on the branch that would otherwise set `START_UP_MODE=keep` — i.e. after `confirm_stop_running` on the stopped path returns false (declined). Do not touch:
   - the **running**-container branch (declining there already aborts, unchanged);
   - the **confirmed**-recreate branch, on either state (`START_UP_MODE=recreate` already correctly drops the sidecar via `--remove-orphans` — this is the intentional "drop-and-confirm" behavior `test/integration/docker_proxy_dropped_profile_spec.sh` already covers, followup `iLwl`).
3. **Abort, don't keep.** When the case from Requirement 1 is detected on the stopped-decline branch, do not set `START_UP_MODE=keep`. Instead:
   - before the `confirm_stop_running` prompt, print an explanatory line (plain `echo` to stderr, not `qecho` — mirroring the existing dead-socket explanatory line just above it — so `--quiet` does not hide it) saying that declining this recreate will leave the sandbox unable to start, because dropping the docker capability would remove the proxy sidecar this stopped instance currently depends on;
   - on decline, print an error (plain `echo` to stderr, mirroring the existing dead-socket abort message's shape) naming the sandbox, stating it cannot be started without recreating it because doing so would drop a capability its running proxy sidecar depends on, and pointing at re-running with `--yes` (or answering `y`) to recreate with the dropped capability;
   - `return 1` (the caller, `src/index.sh`, already `exit 1`s on this, leaving the container untouched — unchanged mechanism, same as the dead-socket abort).
4. **Interaction with the existing dead-socket abort.** Both conditions independently force an abort on the stopped-decline branch. If both apply at once (recorded SSH socket dead *and* this decline would drop the sidecar), aborting is correct either way — do not attempt to merge the two messages into one; printing both explanatory lines before the single prompt, and letting whichever check runs first also produce the error message on decline, is acceptable. Keep the existing dead-socket behavior's message and priority unchanged when only it applies.
5. **Unit specs** in `test/unit/ai_sandbox_spec.sh`, extending `start_consent_gate()`'s existing coverage. At minimum, cover:
   - stopped, drift, `EFFECTIVE_PROXY=false`, `is_docker_proxy_label_true` true, declined: returns 1, `START_UP_MODE` is not left as `keep`, the explanatory line and the error both appear;
   - stopped, drift, `is_docker_proxy_label_true` false (no persisted sidecar), declined: unchanged existing `keep` behavior (regression check — ordinary declines must still work);
   - stopped, drift, `EFFECTIVE_PROXY=true` (this invocation keeps the capability), declined: unchanged existing `keep` behavior (nothing is being dropped, so no abort);
   - stopped, drift, the sidecar-drop condition true, **confirmed** (`y` or non-TTY auto-confirm): `START_UP_MODE=recreate`, unchanged — this task must not touch the confirmed path.
6. **Update `start_consent_gate()`'s header comment** to document the new abort condition alongside the existing dead-socket one in its "Returns 1" list.
7. Run `make build` after the `src/` edit.

## Validation

- `make build` succeeds.
- `make lint` passes, run on its own.
- `make test.unit` passes, run on its own.
- Manual pty check against a real Docker daemon, with a staged `HOME`, reproducing task 002's Requirement-5 scenario: create an instance with `--profile docker`, stop it, run `start --profile base` under the pty harness (`printf 'n\n' | script -q /dev/null ./bin/ai-sandbox.sh <name> start`, input delayed past the spurious-rebuild window per followup `hioY`) and answer `n`.
  - Confirm the explanatory line and the abort message both print, exit code is 1, `.Id` is unchanged, the container is still stopped, and the `docker-socket-proxy` sidecar is untouched (not removed).
  - Then answer `y` (or re-run with `--yes`): confirm the container recreates, the sidecar is dropped as today's confirmed-recreate behavior already does, and `.Id` changes.
  - Also check an ordinary stopped-decline with no capability drop involved (e.g. `ANTHROPIC_API_KEY` changed only) still reaches `keep` and prints the existing not-applied notice, unaffected by this change.
  - Report the observed outputs.
- Every existing integration guard from task 002's validation list still passes, plus `test/integration/docker_proxy_dropped_profile_spec.sh`, `test/integration/docker_proxy_start_drift_spec.sh`, and `test/integration/docker_proxy_explicit_profile_override_spec.sh` explicitly (the confirmed-recreate sidecar-drop path this task must not regress).

## Metadata

architectural_impact: true

## Assumptions

- Phase 3 task 002 (`gate-start-enter-on-drift`) has landed with `start_consent_gate()` and `start_compose_up()` as described in its own Status section — this task extends that function, it does not re-derive it.
- `EFFECTIVE_PROXY` is read as an already-exported global inside `start_consent_gate()`, consistent with how the function already reads `SSH_RECORDED_SOCK_DEAD` and `SANDBOX_NAME` rather than taking them as parameters.
- Phase 3 task 003 (`drift-regression-integration-specs`), not yet dispatched, will add the real-Docker integration proof for this corrected behavior; that is that task's job, not this one's. This task's own validation (manual pty check plus the existing integration guards) is sufficient for this task's own report.
- Out of scope: `src/index.sh`'s separate, pre-existing `EFFECTIVE_PROXY`-fallback mechanism (`should_force_proxy_label_fallback()`, ~line 406) for the *implicit* case (no explicit composition change this run). That mechanism already works correctly for its own case and is unrelated to this task's *explicit*-decline case.

## References

- Phase 3 task 002's own Status section ("Dropped-capability decline check (requirement 5)") for the exact reproduction this task fixes.
- `src/utils.sh`: `start_consent_gate()`, `start_compose_up()`, `is_docker_proxy_label_true()`, `profile_has_capability()`.
- `src/index.sh`: the `EFFECTIVE_PROXY` computation and its existing fallback (~lines 363-410); the start/enter dispatch block that calls `start_consent_gate()` (~lines 825-893).
- `test/integration/docker_proxy_dropped_profile_spec.sh` — existing coverage for the confirmed-recreate sidecar-drop path (followup `iLwl`), which this task must not regress.

## Checkpoint hints

- After adding the abort condition to `start_consent_gate()` and updating its header comment.
- After the unit specs.
