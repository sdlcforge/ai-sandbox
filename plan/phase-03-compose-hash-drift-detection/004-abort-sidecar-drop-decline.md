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

## Status

- **Outcome:** succeeded, 2026-09-27.
- **Changed files:** `src/utils.sh` (`start_consent_gate()`: new sidecar-drop detection and abort on the stopped-decline branch, header comment updated); `test/unit/ai_sandbox_spec.sh` (six new examples extending the `start_consent_gate()` coverage, plus a same-diff self-fix of a pre-existing SC2209 shellcheck warning unrelated to this task's own change).
- **Design:** `start_consent_gate()` now reads the already-exported global `EFFECTIVE_PROXY` (`src/index.sh`) alongside the existing `SSH_RECORDED_SOCK_DEAD`/`SANDBOX_NAME` globals. On the stopped path, before the recreate prompt, it computes `sidecar_will_drop` from `[ "${EFFECTIVE_PROXY:-false}" != "true" ] && is_docker_proxy_label_true`, printing a new explanatory stderr line (mirroring the existing dead-socket one) only when that's true. On decline, the existing dead-socket check runs first (unchanged priority/message when only it applies); if not dead-socket but `sidecar_will_drop`, a new error is printed (naming the sandbox, and pointing at `--yes`/`y`) and the function returns 1 instead of falling through to `START_UP_MODE=keep`. The running branch and the confirmed-recreate branch (either state) are untouched, per Requirement 2.
- **Validation:**
  - `make build`: ok.
  - `make lint`: ok (after the same-diff self-fix below).
  - `make test.unit`: 837 examples, 0 failures.
  - Manual pty check (real Docker, staged `HOME`, `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` — see `flagged_for_manager`/decisions below): created `sbdrop-<ts>` with `--profile docker`, stopped it, then `start --profile base` under `(sleep 20; printf '<answer>\n') | script -q ... start` (input delayed past the hioY spurious-rebuild window):
    - Declined (`n`): explanatory line ("Declining this recreate will leave the sandbox unable to start, because dropping the docker capability would remove the docker-socket-proxy sidecar this stopped instance currently depends on.") printed before the prompt; on decline, `Not recreating.` then `Error: sandbox 'sbdrop-<ts>' cannot be started without recreating it, because doing so would drop a capability its running docker-socket-proxy sidecar depends on. Re-run with --yes (or answer 'y') to recreate it with the dropped capability.`; exit 1; `.Id` unchanged; all three containers (`ai-sandbox-<name>`, `-docker-proxy`, `-firewall-init-1`) still present and stopped; `docker-proxy` label still `true`.
    - Confirmed (`y`) on the same instance afterward: recreated normally — `docker-socket-proxy` container removed, `ai.sandbox.docker-proxy` label flipped to `false`, `.Id` changed, container running — matching today's confirmed-recreate sidecar-drop behavior, unregressed.
    - Ordinary stopped-decline with no capability drop (`ANTHROPIC_API_KEY=dummy` only, no `--profile` change): no sidecar explanatory line; decline still reaches `Not recreating.` plus the existing "NOT applied" notice; exit 0; `.Id` unchanged; container running — unaffected by this change.
    - Test instance deleted after the check.
  - Integration guards: `test/integration/docker_proxy_dropped_profile_spec.sh`, `test/integration/docker_proxy_start_drift_spec.sh`, `test/integration/docker_proxy_explicit_profile_override_spec.sh` — 9 examples, 0 failures. Task 002's remaining validation-list specs (`firewall_handshake_restart_spec.sh`, `firewall_handshake_idempotent_start_spec.sh`, `start_ready_wait_spec.sh`, `lifecycle_spec.sh`, `stopped_start_identity_spec.sh`, `ssh_socket_pinning_spec.sh`, `profiles_label_start_no_recreate_spec.sh`) — 64 examples, 0 failures (73 total across both batches, matching task 002's own count; the known, pre-existing, out-of-scope `hioY` flake in `ssh_socket_pinning_spec.sh` did not manifest this run — environment-dependent, not something this task's change affects).
- **Decisions:**
  - `is_docker_proxy_label_true()` is stubbed directly per new unit example (bypassing the `Describe`-level `docker()` stub, which is scoped to the SSH-label lookup), so each example controls the persisted-label result independently of `EFFECTIVE_PROXY` — consistent with how `confirm_stop_running()` and `adopt_ssh_source_for_recreate()` are already stubbed at the `Describe` level.
  - `[same-diff self-fix]` Fixed a pre-existing SC2209 shellcheck warning (`START_UP_MODE=unset` → `START_UP_MODE="unset"`) in `start_consent_gate()`'s existing unit-spec `setup()`, predating this task (landed in task 002), blocking `make lint`. The file was already part of this task's diff and the fix touched no other file.
  - The manual pty check needed `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` (host `flow-manager` claude processes triggered the plugin-conflict preflight); this is an environment condition of the dispatched-agent session, not a code change, and is called out in `flagged_for_manager` only for the manager's awareness — no source change resulted.
- **Assumptions applied:** all three from `## Assumptions` held — task 002 had landed as described; `EFFECTIVE_PROXY` was read as an already-exported global; task 003's real-Docker regression-integration-spec proof is out of this task's scope (this task's own manual pty check plus the listed integration guards is the validation actually performed here).

## Checkpoint hints

- After adding the abort condition to `start_consent_gate()` and updating its header comment.
- After the unit specs.
