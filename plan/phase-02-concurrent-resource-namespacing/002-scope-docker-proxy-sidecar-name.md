# Scope Docker-Proxy Sidecar Container Name Per Instance

## Purpose and scope

Close followup DvGv: `docker/docker-compose.proxy.yaml`'s docker-socket-proxy
sidecar has a fixed, literal `container_name: ai-sandbox-docker-proxy` — not
derived from `${COMPOSE_PROJECT}` or `${SANDBOX_NAME}` in any way — so any
two concurrent docker-capable runs (two named instances with `--profile
docker`, or a named instance alongside the default instance) collide on the
exact same sidecar container name regardless of `SANDBOX_NAME` namespacing
everywhere else. Six existing integration specs already hardcode this same
literal name (several with comments explicitly acknowledging it as a known,
fixed-name limitation) and must be updated in lockstep with the compose-file
change, or they will break/silently stop cleaning up the correct container
the moment the name becomes instance-scoped.

Scope is the compose file's `container_name:` plus every hardcoded
`ai-sandbox-docker-proxy` reference (including explanatory comments that
describe today's fixed-name limitation and would become stale/inaccurate
once this lands) in the six specs enumerated in Requirement 2. This task
does not touch `src/index.sh`/`src/create.sh` (task 003, this phase) and
does not roll the new per-run-unique naming *convention* (task 001, this
phase) out to any spec — these six specs keep their own existing
already-unique-per-file literal instance names (`docker-td-*`, or the
default/unnamed instance for `docker_proxy_spec.sh`); only their derived
*sidecar* name reference changes.

No dedicated implementation-standard doc applies (bash CLI / Docker Compose
YAML, no matching entry in the technology-standards registry); use the
generic `developer.md` role doc and this project's own shellcheck/style
conventions (`CLAUDE.md`).

## Requirements

1. **Scope the sidecar's container name in `docker/docker-compose.proxy.yaml`**
   (`docker-socket-proxy` service, currently line 11): change
   `container_name: ai-sandbox-docker-proxy` to
   `container_name: ${COMPOSE_PROJECT}-docker-proxy`. `${COMPOSE_PROJECT}` is
   already exported by `src/index.sh` (`COMPOSE_PROJECT="ai-sandbox-${SANDBOX_NAME}"`,
   currently line 533-534) before any `docker compose` invocation runs, and
   is already the established scoping variable for this exact purpose
   elsewhere in the codebase (the `-p "${COMPOSE_PROJECT}"` flag on every
   compose invocation, and the `"${COMPOSE_PROJECT}_playground-overlay"`
   named-volume scoping in `src/index.sh`) — this change is consistent with
   that existing precedent, not a new mechanism. Update the file's header
   comment to note the container name is now instance-scoped (closing
   followup DvGv), rather than leaving stale language implying a single
   fixed sidecar.
2. **Update every hardcoded `ai-sandbox-docker-proxy` reference in the six
   dependent specs** to compute the correctly-scoped name from each spec's
   own instance name. Re-grep
   (`grep -rn 'ai-sandbox-docker-proxy' test/integration/`) before editing
   to confirm current line numbers, since they may have drifted from the
   list below:
   - `test/integration/docker_proxy_explicit_profile_override_spec.sh` —
     `INSTANCE_NAME="docker-td-explicit-override"` (line ~53); its
     `docker rm -f ai-sandbox-docker-proxy` cleanup (line ~65) becomes
     `docker rm -f "ai-sandbox-${INSTANCE_NAME}-docker-proxy"` (or an
     equivalent `COMPOSE_PROJECT`-derived local variable — match whichever
     style the spec already uses for its other instance-scoped
     cleanup/assertions, if any).
   - `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh` —
     `INSTANCE_NAME="docker-td-fixsshoverride"` (line ~36); same fix at its
     `docker rm -f ai-sandbox-docker-proxy` (line ~48).
   - `test/integration/docker_proxy_start_drift_spec.sh` —
     `INSTANCE_NAME="docker-td-startdrift"` (line ~51); same fix at its
     `docker rm -f ai-sandbox-docker-proxy` (line ~81); also update the
     explanatory comment at line ~44 ("The sidecar container name is a
     fixed literal...") since it will no longer be accurate.
   - `test/integration/docker_proxy_dropped_profile_spec.sh` — no
     `INSTANCE_NAME` variable; the literal instance name `docker-td-capdrop`
     is used directly at its `instances create` call (line ~40). Update its
     `docker rm -f ai-sandbox-docker-proxy` (line ~53) to
     `docker rm -f ai-sandbox-docker-td-capdrop-docker-proxy`; also update
     the explanatory comment at line ~24 ("container name is a fixed
     literal...").
   - `test/integration/docker_proxy_teardown_spec.sh` — four separate named
     instances in one file (`docker-td-delete`, `docker-td-stop`,
     `docker-td-fixssh`, `docker-td-clean`), each with its own
     `docker rm -f ai-sandbox-docker-proxy` cleanup (lines ~46, ~84, ~118,
     ~161) that must become `ai-sandbox-docker-td-delete-docker-proxy`,
     `ai-sandbox-docker-td-stop-docker-proxy`,
     `ai-sandbox-docker-td-fixssh-docker-proxy`, and
     `ai-sandbox-docker-td-clean-docker-proxy` respectively. There is also a
     direct assertion at line ~101
     (`docker ps -a --filter 'name=ai-sandbox-docker-proxy' --format
     '{{.State}}'`, within the `docker-td-stop` block) that must use the
     same `ai-sandbox-docker-td-stop-docker-proxy` name as its sibling
     cleanup at line ~84 — keep the two consistent. Also update the
     explanatory comment at line ~19.
   - `test/integration/docker_proxy_spec.sh` — this spec uses the shared
     default/unnamed instance (no `instances create <name>` call; `SANDBOX_NAME`
     is empty), so its `COMPOSE_PROJECT` is the pre-existing literal
     `ai-sandbox-` (trailing dash — see
     [investigation finding 4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home)).
     Update its `docker rm -f ai-sandbox-docker-proxy` (line ~21) to
     `docker rm -f ai-sandbox--docker-proxy` (double dash — the literal
     result of `${COMPOSE_PROJECT}-docker-proxy` when `SANDBOX_NAME` is
     empty), matching the new compose-file formula for the default
     instance. Do **not** migrate this spec off the shared default instance
     here — that broader rollout (per
     [investigation finding 4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home))
     is phase 3's job, not this task's.
3. **Final verification sweep.** After all edits,
   `grep -rn 'ai-sandbox-docker-proxy' docker/ test/integration/` must return
   zero matches — every remaining reference must have become either the
   `${COMPOSE_PROJECT}-docker-proxy` compose variable form or one of the six
   fully-qualified per-instance literal forms above (none of which contain
   `ai-sandbox-docker-proxy` as a contiguous substring, so this grep is a
   clean, unambiguous check — verify this is actually true for each edited
   literal before relying on it).
4. Run `make build` — this task edits a `docker/` compose file, not `src/`,
   so `make build` is not expected to change `bin/ai-sandbox.sh`, but confirm
   this rather than assuming (run it anyway; if it does produce a diff,
   investigate why before proceeding).

## Validation

- `make lint` passes (shellcheck across `src/`, `docker/`, `test/`); no new
  `shellcheck disable` is expected from this change, but include an inline
  reason comment if one becomes necessary.
- The Requirement 3 grep sweep
  (`grep -rn 'ai-sandbox-docker-proxy' docker/ test/integration/`) returns
  zero matches.
- Confirm the four stale explanatory comments identified in Requirement 2
  (docker_proxy_start_drift_spec.sh, docker_proxy_dropped_profile_spec.sh,
  docker_proxy_teardown_spec.sh, docker_proxy_explicit_profile_override_spec.sh)
  no longer describe the sidecar name as an un-scoped fixed literal.
- `docker compose -f docker/docker-compose.proxy.yaml config` with
  `COMPOSE_PROJECT` set to a representative instance-scoped value (e.g.
  `COMPOSE_PROJECT=ai-sandbox-docker-td-delete docker compose -f
  docker/docker-compose.proxy.yaml config`, run from `docker/` or with an
  appropriately adjusted `-f` path) resolves `container_name:` to the
  expected `ai-sandbox-docker-td-delete-docker-proxy` value — this requires
  only Docker Compose's YAML-interpolation/config-rendering step, not a live
  Docker daemon or an actual container start, so it should be runnable
  regardless of this task's own live-Docker constraints.
- Live-Docker confirmation (best-effort): if a Docker daemon is reachable
  and this task's own environment is not itself blocked by the
  `--test-check` live-session preflight (see this plan's phase 1 for that
  mechanism; if blocked, this step is not required — note whichever applies
  in the task report), run the six affected specs directly:
  `shellspec test/integration/docker_proxy_spec.sh
  test/integration/docker_proxy_teardown_spec.sh
  test/integration/docker_proxy_dropped_profile_spec.sh
  test/integration/docker_proxy_explicit_profile_override_spec.sh
  test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh
  test/integration/docker_proxy_start_drift_spec.sh` and confirm all pass,
  in particular the teardown/cleanup assertions that depend on the
  corrected sidecar name. If a live run isn't feasible from this task's
  environment, the `docker compose config` dry-run check above plus the
  grep sweep are the minimum bar for task completion; note in the task
  report that the live run was not performed and why.

## Assumptions

- `${COMPOSE_PROJECT}` is available for Compose variable interpolation
  inside `docker/docker-compose.proxy.yaml` at the point this file is
  included in `COMPOSE_FILES` and passed to `docker compose`, exactly as
  `${HOST_HOME}` already is for the other compose overlays — confirmed by
  `src/index.sh` exporting `COMPOSE_PROJECT` (line 534) before any `docker
  compose` call in `src/create.sh`/`src/index.sh` runs.
- The six specs' own instance names (`docker-td-explicit-override`,
  `docker-td-fixsshoverride`, `docker-td-startdrift`, `docker-td-capdrop`,
  `docker-td-delete`/`docker-td-stop`/`docker-td-fixssh`/`docker-td-clean`)
  are left unchanged by this task; only the derived sidecar-name references
  change.

## Checkpoint hints

- After the `docker/docker-compose.proxy.yaml` `container_name:` change.
- After `docker_proxy_spec.sh` and `docker_proxy_dropped_profile_spec.sh`
  (the two single-instance-name specs).
- After `docker_proxy_explicit_profile_override_spec.sh`,
  `docker_proxy_fix_ssh_explicit_override_spec.sh`, and
  `docker_proxy_start_drift_spec.sh` (the three `INSTANCE_NAME`-variable
  specs).
- After `docker_proxy_teardown_spec.sh` (four named instances in one file).
- After the final grep sweep confirms no stale literal reference remains.

## References

- [Investigation finding 4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home) — full file/line detail this task is based on (the fixed-sidecar-name bullet); re-verify line numbers against the current checkout.
- `docs/architecture.md`'s "Docker access: proxy, not socket or DinD" section — background on the sidecar's role; does not currently document its exact container-naming scheme, so no update is expected there.
- `plan/followups.yaml` (main working branch) followup **DvGv** — the tracked followup this task closes (closure itself is recorded by the manager via `apply-task-report`, not by this task directly).

## Status

- **Outcome:** succeeded (2026-07-25).
- **Summary:** Scoped the docker-socket-proxy sidecar's `container_name` in
  `docker/docker-compose.proxy.yaml` from the fixed literal
  `ai-sandbox-docker-proxy` to `${COMPOSE_PROJECT}-docker-proxy`, and updated
  every hardcoded `ai-sandbox-docker-proxy` reference (cleanup commands,
  direct assertions, and four stale explanatory comments) across the six
  dependent specs to compute the correctly-scoped per-instance name. Closes
  followup DvGv.
- **Validation:**
  - `make lint` — passed, no new shellcheck disables needed.
  - `grep -rn 'ai-sandbox-docker-proxy' docker/ test/integration/` — zero
    matches (confirmed).
  - The four stale explanatory comments (docker_proxy_start_drift_spec.sh,
    docker_proxy_dropped_profile_spec.sh, docker_proxy_teardown_spec.sh,
    docker_proxy_explicit_profile_override_spec.sh) no longer describe the
    sidecar name as an un-scoped fixed literal — confirmed.
  - `COMPOSE_PROJECT=ai-sandbox-docker-td-delete docker compose -f
    docker/docker-compose.yaml -f docker/docker-compose.proxy.yaml config`
    resolves `docker-socket-proxy.container_name` to
    `ai-sandbox-docker-td-delete-docker-proxy` as expected — confirmed
    (had to include the base `docker-compose.yaml` alongside the proxy
    overlay for `docker compose config` to resolve the `ai-sandbox` service
    referenced by `depends_on`; the proxy overlay alone is not a
    self-contained compose project).
  - `make build` — ran; produced no diff to `bin/ai-sandbox.sh`, as expected
    for a `docker/`+`test/`-only change.
  - Live-Docker run (best-effort): a Docker daemon was reachable and this
    task's own `--test-check` preflight passed (via the staged-HOME
    mechanism), so all six affected specs were run directly:
    `shellspec test/integration/docker_proxy_spec.sh
    test/integration/docker_proxy_teardown_spec.sh
    test/integration/docker_proxy_dropped_profile_spec.sh
    test/integration/docker_proxy_explicit_profile_override_spec.sh
    test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh
    test/integration/docker_proxy_start_drift_spec.sh`. Result: 27 examples,
    26 passed. The one failure
    (`docker_proxy_dropped_profile_spec.sh:66`, "The output should include
    'deleted'" — actual output empty) is unrelated to this task's diff: it
    asserts on `delete --quiet`'s stdout text, a codepath this task does not
    touch (`qecho` in `src/index.sh`), the assertion is unchanged from the
    pre-task version of the spec, and it reproduced identically on a
    standalone re-run of just that file. All teardown/cleanup assertions
    that depend on the corrected sidecar name passed, including the
    project-scoped container/network absence checks and the
    `docker_proxy_teardown_spec.sh` sidecar-stopped-state assertion. See
    `flagged_for_manager` in this task's structured report for detail.
- **Affected files:** `docker/docker-compose.proxy.yaml`,
  `test/integration/docker_proxy_spec.sh`,
  `test/integration/docker_proxy_dropped_profile_spec.sh`,
  `test/integration/docker_proxy_explicit_profile_override_spec.sh`,
  `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh`,
  `test/integration/docker_proxy_start_drift_spec.sh`,
  `test/integration/docker_proxy_teardown_spec.sh`.

## Metadata

architectural_impact: false
