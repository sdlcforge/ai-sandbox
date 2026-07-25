# Phase: Concurrent Resource Namespacing

## Goals

Close the shared-resource collisions that block *concurrent* runs
(criterion (b)) independent of the HOME-staging mechanism phase 1
establishes: today, two simultaneous invocations of `make test.integration`
(or a test run alongside normal interactive `ai-sandbox` usage) can collide
on container names, compose-project-scoped volumes, and a fixed sidecar
container name, regardless of whether either side has a HOME override in
play. This phase is largely independent of phase 1's mechanism in
substance — it fixes naming/scoping bugs that exist today even for two
plain interactive `ai-sandbox` sessions — so it may be dispatched
concurrently with phase 1 once both phases' task documents exist, though in
practice landing it after or alongside phase 1 (rather than strictly before)
is fine since phase 3 depends on both regardless.

Per [investigation finding
4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home),
three pieces:

1. **A systematic per-run-unique instance-naming convention.** The test
   suite already has a proven, low-risk precedent for named instances
   (`named_instance_enter_spec.sh`'s `enter-test`,
   `clean_container_spec.sh`'s `credtest`, the `docker_proxy_*_spec.sh`
   files' `docker-td-*` names, all provisioned via `instances create <name>
   [options]`) — this task generalizes that pattern into a shared
   convention/helper (e.g. in `test/spec_helper.sh` or a new support file)
   that derives a name unique *per test run* (not just per spec file), so
   two concurrent `make test.integration` invocations don't collide on the
   same literal name the way today's fixed per-spec names (`credtest`,
   `enter-test`) still could. Phase 3 rolls this convention out to the
   remaining specs still using the shared, unnamed default instance.
2. **Docker-proxy sidecar scoping (followup DvGv).**
   `docker/docker-compose.proxy.yaml`'s fixed `container_name:
   ai-sandbox-docker-proxy` collides across any two concurrent docker-capable
   runs. Scope it to the invoking instance's `${COMPOSE_PROJECT}` (or drop
   the explicit `container_name:` and rely on Compose's own per-project
   default naming), and update the six existing specs that already
   hardcode the old literal name to compute the same per-instance name
   their own `instances create <name> ...` calls use.
3. **`do_create()` error-swallowing fix (followup 1C2m).** `src/index.sh`'s
   `do_create || exit $?` currently suppresses `set -e` inside
   `do_create()`'s own body (a documented bash compound-command exception),
   silently masking a real creation failure such as a container-name
   conflict — exactly the failure mode a concurrent-creation race would
   trigger. Fixed so the concurrency-focused validation this plan adds
   (phase 3) can trust `do_create()`'s reported success/failure.

## Inputs

- [Investigation finding
  4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home)
  (exact file/line references for `SANDBOX_NAME` defaulting, the docker-proxy
  sidecar's fixed name and its six referencing specs, and the `do_create()`
  bug).
- `src/options.sh` (`SANDBOX_NAME` default), `src/utils.sh`
  (`sandbox_container_name()`), `src/index.sh` (`COMPOSE_PROJECT`,
  `do_create || exit $?` call site), `src/create.sh` (`do_create()`),
  `docker/docker-compose.proxy.yaml`.
- The already-precedented named-instance test files:
  `test/integration/named_instance_enter_spec.sh`,
  `test/integration/clean_container_spec.sh`,
  `test/integration/docker_proxy_teardown_spec.sh`,
  `test/integration/docker_proxy_dropped_profile_spec.sh`,
  `test/integration/docker_proxy_explicit_profile_override_spec.sh`,
  `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh`,
  `test/integration/docker_proxy_start_drift_spec.sh`,
  `test/integration/docker_proxy_spec.sh`.
- Project conventions: shellcheck-clean, macOS-first bash 3.2 compatibility
  for any new host-side shell helper code.

## Outputs

- A documented, reusable per-run-unique naming convention/helper that phase
  3's spec-rollout task consumes directly, rather than each spec inventing
  its own scheme.
- `docker/docker-compose.proxy.yaml`'s sidecar container name scoped per
  compose project, plus the six dependent specs updated to match — closing
  followup DvGv.
- `do_create()`'s failure signal made trustworthy (`src/index.sh` /
  `src/create.sh`) — closing followup 1C2m.
- Consumed by phase 3, which depends on both this phase and phase 1 before
  its full-suite validation run can proceed meaningfully.
