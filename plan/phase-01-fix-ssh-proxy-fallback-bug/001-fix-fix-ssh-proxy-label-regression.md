# Fix Fix-Ssh Proxy Label Regression

## Purpose and scope

Root-cause and fix the bug behind follow-up `RA5E`: `test/integration/
docker_proxy_fix_ssh_explicit_override_spec.sh` fails 2 of its 3 examples.
After running `fix-ssh --profile base` against a docker-capable instance
(created with `--profile docker`), the recreated `ai-sandbox` container:

1. keeps its persisted `ai.sandbox.docker-proxy` Docker label at `'true'`
   (expected: `'false'`, since `--profile base` explicitly carries no
   `docker` capability), and
2. still resolves `DOCKER_HOST` to `tcp://docker-socket-proxy:2375` inside
   the container (expected: unset — the docker-socket-proxy sidecar access
   should have been dropped).

This reproduces identically against the pre-ssh-socket-pinning base commit
`2590148` (i.e. before any of that plan's phase-02 SSH-pinning changes), so
it is confirmed **pre-existing and unrelated to SSH pinning**. It is not a
test-only artifact: it is a real regression in how an explicit,
capability-dropping `fix-ssh --profile <non-docker>` invocation is honored,
and must be fixed at the root cause, not worked around in the test.

Scope: `src/utils.sh` and `src/index.sh` only (the gating/compose-assembly
logic this bug lives in), plus regression test coverage. Do not touch
`docs/architecture.md` in this task — that is Phase 02's job
(`phase-02-ssh-render-source-doc/001-document-ssh-pin-with-liveness-fallback-pattern.md`),
an independent, parallel task with no dependency on this one.

## Requirements

1. **Reproduce the failure** against a live, docker-capable instance
   (`shellspec test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh`,
   per `AGENTS.md`/`CLAUDE.md`'s test conventions — `AI_SANDBOX_SKIP_PLUGIN_CHECK=1`
   may be needed, as the spec file itself already sets for its own
   `fix-ssh` call). Confirm the same 2/3 failure the follow-up describes
   before making any change.

2. **Root-cause the defect.** A static read of the current code (already
   done during planning; do not just re-derive the same conclusion and stop
   there — it did not explain the failure) shows the following chain
   *should* already work correctly for `fix-ssh --profile base`:
   - `src/options.sh`'s `--profile` handling sets `CONFIG_FLAGS_PROVIDED=true`
     unconditionally (not gated by `CMD`), so a `fix-ssh --profile base`
     invocation should have `CONFIG_FLAGS_PROVIDED=true`.
   - `restore_saved_config()` (`src/utils.sh`, its top-level guard around
     line 1032: `if [ "${CONFIG_FLAGS_PROVIDED}" != "true" ] && ...`) should
     therefore skip restoring the persisted `PROFILES`, leaving `PROFILES`
     as the explicitly-supplied `["base"]`.
   - `profiles/base.yaml` carries no capabilities (in particular, no
     `docker`), so profile resolution should set `EFFECTIVE_PROXY=false`
     (`src/index.sh` ~line 365-369).
   - `should_force_proxy_label_fallback()` (`src/utils.sh:641-647`) should
     return false for `fix-ssh` when `CONFIG_FLAGS_PROVIDED=true` (its `case`
     arm: `fix-ssh|start|enter|up) [ "${2:-}" != "true" ] ;;`), so
     `src/index.sh`'s label-fallback block (~line 406-410) should NOT
     override `EFFECTIVE_PROXY` back to `true`.
   - `COMPOSE_FILES` assembly (`src/index.sh` ~line 703-705) should therefore
     exclude `docker/docker-compose.proxy.yaml`, so the recreated container
     should not get `DOCKER_HOST` (defined only in that overlay,
     `docker/docker-compose.proxy.yaml:45,59`) and the `ai.sandbox.docker-proxy`
     label (`docker/docker-compose.yaml:77`, templated from
     `${EFFECTIVE_PROXY:-false}`) should bake in as `'false'`.

   Since this chain reads correctly on paper yet the live behavior
   contradicts it, the actual defect is in a place static reading did not
   surface — likely something that diverges from this expected chain only at
   runtime. Concretely trace the *actual* runtime values (e.g. via temporary
   `set -x` or targeted `echo`/`qecho` debug lines removed before the final
   commit) for a real `fix-ssh --profile base` run against a docker-capable
   instance:
   - `CONFIG_FLAGS_PROVIDED` and `PROFILES` right after option parsing.
   - `EFFECTIVE_PROXY` right after profile-capability resolution (~line
     365-369) and again right after the label-fallback block (~line
     406-410).
   - The final `COMPOSE_FILES` value `fix_ssh()` (`src/utils.sh:2233-2279`)
     actually uses in its `docker compose ... up -d --force-recreate --no-deps
     ai-sandbox firewall-init` call.

   Candidate areas to check if the trace shows the expected chain actually
   *does* hold logically but the container still ends up wrong regardless
   (i.e. the bug is downstream of `COMPOSE_FILES` being correct):
   - Whether `docker compose ... --force-recreate --no-deps` genuinely
     re-merges the full `-f` file list passed *this* invocation, or whether
     some cached/generated artifact (`GENERATED_COMPOSE`,
     `${XDG_CACHE_HOME:-$HOME/.cache}/ai-sandbox/<name>/
     docker-compose.generated.yaml`, written by `generate_volume_override()`,
     `src/volume-override.sh`) retains proxy-network wiring from the original
     `create --profile docker` invocation. (A grep of
     `src/volume-override.sh` for `docker-proxy`/`DOCKER_HOST`/
     `EFFECTIVE_PROXY` during planning found no matches, but confirm this
     against the actual generated file content for a real instance, not just
     the generator source.)
   - Whether Docker Compose's own service-config-hash change detection
     interacts with `--force-recreate --no-deps` in a way that leaves the
     `docker-proxy` network attachment or environment stale even though the
     container is nominally recreated.
   - Whether some other code path re-derives or re-applies `EFFECTIVE_PROXY`
     or the `ai.sandbox.docker-proxy` label after the point this task's trace
     confirms it was correct.

3. **Fix the root cause** in `src/utils.sh` / `src/index.sh` (or wherever the
   trace locates it — do not assume it is confined to those two files if the
   trace points elsewhere in `src/` or `docker/`). The fix must be a genuine
   behavioral correction, not a change to the test's assertions or timing.

4. **Add regression coverage.** At minimum, the existing
   `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh` must
   pass all 3 examples cleanly after the fix. If the root cause is isolable
   to a single bash function's logic (e.g. an ordering or caching bug), also
   add or extend a `test/unit/` spec that exercises that function/logic
   directly, so the regression is caught without requiring a live Docker
   daemon in the common case. Do not remove or weaken the existing
   integration spec's assertions to make it pass.

5. **Do not regress the sibling spec**
   `test/integration/docker_proxy_explicit_profile_override_spec.sh` (the
   `start --profile` analog this spec's own header comment cites as
   precedent) or `test/integration/docker_proxy_teardown_spec.sh` (which
   covers the bare-`fix-ssh`-preserves-capability case that
   `should_force_proxy_label_fallback()` must keep working). Run both after
   the fix to confirm no regression.

## Validation

- `shellspec test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh`
  passes all 3 examples (previously 1/3 passed, 2/3 failed).
- `shellspec test/integration/docker_proxy_explicit_profile_override_spec.sh`
  and `shellspec test/integration/docker_proxy_teardown_spec.sh` still pass
  (no regression from the fix).
- Any new/extended `test/unit/` coverage added for the root cause passes:
  `make test.unit` (or the targeted `shellspec test/unit/<file>_spec.sh`).
- `make lint` passes (shellcheck across any touched `src/`/`docker/` files).
- `make build` was run after any `src/` edit (per `CLAUDE.md`: never edit
  `bin/ai-sandbox.sh` directly).
- The task document's own `## Status`/outcome note (added at task
  completion per the implementing skill's standard closing step) describes
  the actual root cause found, so the record is useful to whoever reviews or
  later references this fix.
- In the task's completion report, note explicitly that follow-up `RA5E`
  should be removed via `followups_remove` once this task's branch merges
  — do not remove it from `plan/followups.yaml` as part of this task; that
  is the manager's job after merge.

## Assumptions

- A live, docker-capable Docker daemon is available in the task's execution
  environment (the same assumption the existing integration spec already
  makes — it creates a real `--profile docker` instance).
- The static-analysis chain traced in Requirement 2 above was verified
  during planning by reading the current `src/utils.sh`/`src/index.sh`
  source; it is provided to save the implementer from re-deriving it from
  scratch, not as a claim that it identifies the bug — the actual defect
  requires live tracing to find, as described.

## References

- Follow-up `RA5E` (`plan/followups.yaml`, project root) — the original
  report, including its own hypothesis (since shown by planning-time static
  reading to not obviously hold, per Requirements above) that the bug is
  "likely in `should_force_proxy_label_fallback()`/`CONFIG_FLAGS_PROVIDED`
  gating for fix-ssh, phase-01-fix-orphaned-sidecar-teardown/005 area."
- `plan/plan-summary-fix-orphaned-sidecar.md` (project root) — the prior
  plan that built `should_force_proxy_label_fallback()` and its
  `CONFIG_FLAGS_PROVIDED` gating across tasks 001-005; useful history for
  understanding why the gating is shaped the way it is, even though it
  appears not to be the direct cause here.
- `docs/architecture.md`'s "Config persistence and restore" section —
  documents the `ai.sandbox.config` persistence/restore model this bug's
  gating logic interacts with.

## Checkpoint hints

- After confirming the reproduction and capturing the live trace (Requirement
  1-2).
- After landing the fix and confirming the target spec passes (Requirement
  3-4).
- After confirming the two sibling specs are unaffected (Requirement 5).
