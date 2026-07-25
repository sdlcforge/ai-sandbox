# Roll Out Naming to Capability and Proxy Specs

## Purpose and scope

Convert a second batch of integration specs that currently provision the
shared, unnamed default sandbox instance to phase 2's per-run-unique naming
convention/helper. At task-authoring time (before phase 1/phase 2 land),
this batch is confirmed to be: `test/integration/web_search_spec.sh`,
`test/integration/multi_capability_spec.sh`, and
`test/integration/docker_proxy_spec.sh`. **Re-enumerate this list against
the current checkout before starting** — confirm each file still provisions
the bare, unnamed default instance rather than trusting this list verbatim;
phase 1 and phase 2 land before this task runs.

`docker_proxy_spec.sh` carries an extra wrinkle described in Requirement 3
below: it is one of the six specs that already hardcode the docker-proxy
sidecar's fixed container name (`ai-sandbox-docker-proxy`), which phase 2's
sidecar-scoping task (followup DvGv) will already have touched — but because
`docker_proxy_spec.sh` itself was still using the *unnamed* default instance
when phase 2 made that edit, its sidecar-name computation will need a
further update once this task gives it a named instance.

This is standard developer implementation work (no dedicated skill beyond
edit-and-validate); governed by the generic developer role and this
project's shellcheck/shellspec conventions.

## Requirements

### Dependencies (hard, by deliverable — not by task ID)

- Phase 1's staged-HOME fixture mechanism and mount-aware `--test-check`
  must be landed and merged, so this task's validation can run these specs
  live.
- Phase 2's per-run-unique sandbox-instance-naming convention/helper AND its
  docker-proxy sidecar-scoping fix must both be landed and merged before this
  task starts. As of this task's authoring, phase 2's task docs
  (`../phase-02-concurrent-resource-namespacing/001-add-unique-naming-helper.md`,
  `002-scope-docker-proxy-sidecar-name.md`) specify: a `unique_instance_name
  <label>` function (`test/spec_helper.sh` or a sourced support file) for the
  naming helper, and — for the sidecar fix —
  `docker/docker-compose.proxy.yaml`'s `container_name:` changed to
  `${COMPOSE_PROJECT}-docker-proxy`. Phase 2's task 002 explicitly does
  **not** migrate `docker_proxy_spec.sh` off the shared default instance (it
  only updates that file's sidecar-teardown line to
  `docker rm -f ai-sandbox--docker-proxy` — the literal, double-dash result
  of `${COMPOSE_PROJECT}-docker-proxy` when `SANDBOX_NAME` is empty/default —
  matching the new compose formula for the still-unnamed default instance);
  converting `docker_proxy_spec.sh` to a named instance is explicitly left to
  this task. Re-verify both landed mechanisms against the checkout before
  proceeding.

### 1. `web_search_spec.sh` and `multi_capability_spec.sh`

- Replace the bare, unnamed `start`/`stop` calls (profile-flag variants:
  `--profile web-search`, `--profile web-search --profile host-access`,
  plain `--profile base`) with a call to `unique_instance_name <label>`
  (e.g. `web-search`, `multi-capability`), following the
  `named_instance_enter_spec.sh`/`clean_container_spec.sh` precedent shape,
  generalized to the per-run-unique name.
- `multi_capability_spec.sh` has its own outer-scope
  `stop_host_listener`/`start_host_listener` pair (host-side TCP listener,
  unrelated to the container instance) — leave that untouched, same as
  `host_access_spec.sh` in the sibling task.
- Preserve every test's existing semantics (profile combinations, on/off
  pairing, host-listener assertions) — this is a scoping change only.

### 2. `docker_proxy_spec.sh` naming conversion

- Replace `start_with_proxy()`/`stop_with_proxy()`'s bare
  `./bin/ai-sandbox.sh start --profile docker --quiet` /
  `./bin/ai-sandbox.sh stop --profile docker --quiet` with a call to
  `unique_instance_name docker-proxy` (or similar), matching the other files
  in this batch. Since `instances create <name> ...` is required to
  provision a brand-new name (per `clean_container_spec.sh`'s
  `parse_options()` Phase 3.5 comment), switch to `instances create` here
  too.
- Update every nested `It`'s `./bin/ai-sandbox.sh user-exec --profile docker
  --quiet ...` call to target the newly-named instance.

### 3. `docker_proxy_spec.sh` sidecar-name coupling (part of followup DvGv's
   full closure)

- Re-read `stop_with_proxy()`'s `docker rm -f ...` line (line 21 as of this
  writing, pre-phase-2/pre-this-task). By the time this task starts, phase 2
  will have already updated it to `docker rm -f ai-sandbox--docker-proxy`
  (the double-dash literal result of `${COMPOSE_PROJECT}-docker-proxy` when
  `SANDBOX_NAME` is empty — phase 2's task 002 explicitly leaves
  `docker_proxy_spec.sh` on the default instance and only updates this one
  line to match the new compose formula for that still-unnamed case).
  Re-derive the current form from the checkout rather than assuming the
  exact line number, since phase 2 may land with different wording.
- After this task's own naming conversion (Requirement 2), confirm the
  sidecar-name computation correctly reflects the *newly-named* instance's
  `${COMPOSE_PROJECT}` (i.e. `${COMPOSE_PROJECT}-docker-proxy` or whatever
  exact scoping convention phase 2's compose-file fix established — check
  `docker/docker-compose.proxy.yaml` and the five other converted
  `docker_proxy_*_spec.sh` files for the established pattern to match). The
  goal: `docker_proxy_spec.sh`'s teardown never targets a stale/wrong
  sidecar name after this task's edit.
- This is the last remaining piece of followup **DvGv**'s closure — phase
  2's compose-file fix plus its five other spec updates land the mechanism,
  and this task's sidecar-name-recomputation-after-renaming is the final
  dependent-spec update. State explicitly in your task report that this
  piece is complete so the manager can fold it into DvGv's retirement
  (formally recorded by task 6 in this phase after the live full-suite run
  confirms no regression).

## Validation

- `shellcheck` must pass on every edited file (`make lint` or a direct
  `shellcheck` invocation); any new `# shellcheck disable=...` needs an
  inline reason comment per project convention.
- Run `shellspec test/integration/web_search_spec.sh
  test/integration/multi_capability_spec.sh
  test/integration/docker_proxy_spec.sh` (or file-by-file) against phase 1's
  staged-HOME fixture from inside this session; every example must pass,
  including `docker_proxy_spec.sh`'s "pulls and runs hello-world
  end-to-end" and "denies disallowed endpoints (swarm)" examples, which
  exercise the real docker-socket-proxy sidecar.
- After the run, confirm no orphaned `<project>-docker-proxy`-style
  container is left behind (`docker ps -a --filter
  'name=docker-proxy'`) — the sidecar-name coupling in Requirement 3 is
  correct if and only if teardown actually finds and removes the sidecar
  belonging to this spec's own named instance.
- Grep each edited file afterward for any remaining bare
  `./bin/ai-sandbox.sh start`/`stop`/`user-exec` call with no instance name
  preceding the verb, and for the stale literal `ai-sandbox-docker-proxy` in
  `docker_proxy_spec.sh` — neither should remain.
- If the re-enumeration in Purpose and scope turns up additional or fewer
  files than the three listed, adjust scope accordingly and note the
  discrepancy in the task report.

## Metadata

architectural_impact: false

## Assumptions

- Phase 2's naming helper and docker-proxy sidecar-scoping fix are assumed
  to exist and be discoverable by the time this task executes. If either is
  absent, halt and report rather than inventing a parallel mechanism.
- This task is parallel-eligible with the other spec-rollout tasks in this
  phase — its file set is disjoint from all of them.

## References

- `plan/notes/investigation-findings.md` — finding 4, in particular the six
  specs hardcoding `ai-sandbox-docker-proxy`
  (`docker_proxy_start_drift_spec.sh:81`, `docker_proxy_spec.sh:21`,
  `docker_proxy_explicit_profile_override_spec.sh:65`,
  `docker_proxy_dropped_profile_spec.sh:53`,
  `docker_proxy_teardown_spec.sh:46,84,101,118,161`,
  `docker_proxy_fix_ssh_explicit_override_spec.sh:48`) and the DvGv/1C2m
  followup context.
- `docker/docker-compose.proxy.yaml` — the sidecar `container_name:`
  definition phase 2 rescopes.
- `test/integration/docker_proxy_start_drift_spec.sh`,
  `test/integration/docker_proxy_teardown_spec.sh`,
  `test/integration/docker_proxy_dropped_profile_spec.sh`,
  `test/integration/docker_proxy_explicit_profile_override_spec.sh`,
  `test/integration/docker_proxy_fix_ssh_explicit_override_spec.sh` — the
  five sibling specs phase 2 already converts; match their post-conversion
  sidecar-name computation pattern exactly.
