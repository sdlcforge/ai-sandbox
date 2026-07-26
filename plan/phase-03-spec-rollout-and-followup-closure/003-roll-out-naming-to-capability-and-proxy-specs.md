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

## Status

**Outcome: succeeded.** 2026-07-25.

Re-enumeration confirmed the three-file scope from Purpose and scope was
still accurate against the current checkout (no additions/removals):
`test/integration/web_search_spec.sh`, `test/integration/multi_capability_spec.sh`,
`test/integration/docker_proxy_spec.sh`. Phase 2's `unique_instance_name()`
helper (`test/integration/support/unique-instance-name.sh`) and the
docker-proxy sidecar compose-scoping fix (`docker/docker-compose.proxy.yaml`'s
`container_name: ${COMPOSE_PROJECT}-docker-proxy`, plus
`docker_proxy_spec.sh`'s pre-existing `docker rm -f ai-sandbox--docker-proxy`
teardown line reflecting the new formula for the still-unnamed default) were
both present and landed as the task doc's Assumptions/Dependencies expected.

All three files converted to `unique_instance_name()`-derived per-run-unique
instance names, following the `named_instance_enter_spec.sh`/
`clean_container_spec.sh` precedent (`instances create` for first
provisioning, since a bare `<name> start` against an unknown name is
rejected by `parse_options()`'s Phase 3.5 verb-gating). `web_search_spec.sh`
computes one instance name shared by both its "with"/"without" Describe
blocks (the second block intentionally reuses the same instance to exercise
`restore_saved_config()`'s persisted-profile behavior — see that block's own
comment). `docker_proxy_spec.sh`'s sidecar-teardown line was updated from the
stale unnamed-instance literal `ai-sandbox--docker-proxy` to
`ai-sandbox-${instance_name}-docker-proxy`, matching the five already-
converted sibling `docker_proxy_*_spec.sh` files' established pattern
(`ai-sandbox-<INSTANCE_NAME>-docker-proxy`) — this is the last remaining
piece of followup **DvGv**'s closure; the manager can fold this into DvGv's
retirement once task 6's full-suite run confirms no regression.

**Environment finding (not part of this task's file scope, flagged for the
manager):** `.shellspec` carries no project-wide `--require spec_helper`,
so `test/spec_helper.sh` (and therefore `unique_instance_name()`) is not
auto-loaded into any spec — confirmed by a live `shellspec` dry-run
reproduction (calling `unique_instance_name` at Describe top-level, and even
from inside a `BeforeAll` hook, both raised `command not found` without an
explicit `Include`). All three converted files now carry an explicit
`Include "$PWD/test/spec_helper.sh"`, the same technique
`lan_access_spec.sh` already uses to reach `compute_lan_cidr()` from
`bin/ai-sandbox.sh` without relying on any auto-require. This same gap will
affect every other phase-3 spec-rollout task (001/002/004/005) the first
time any of them actually calls `unique_instance_name()` from a spec file —
recommend the manager either confirm each sibling task independently adds
the same `Include` line, or consider adding `--require spec_helper` to
`.shellspec` once during phase-3 integration for consistency.

Validation, run live against phase 1's staged-HOME fixture from inside this
task's own session:
- `shellcheck` (`make lint`): clean on all three edited files, no new
  disables needed.
- `shellspec test/integration/web_search_spec.sh
  test/integration/multi_capability_spec.sh
  test/integration/docker_proxy_spec.sh`: all 11 examples pass. (Live runs
  from an interactive session with host `claude` processes present also
  needed `AI_SANDBOX_SKIP_PLUGIN_CHECK=1` on the `start`/`enter`-mirror-mode
  paths -- a pre-existing environmental precondition of running "start"
  verbs from a live Claude session, identical to the bypass
  `docker_proxy_start_drift_spec.sh`/`docker_proxy_explicit_profile_override_spec.sh`
  already use for the same reason; not something this task's naming change
  introduced, since the original bare `start --profile base --quiet` call
  in `web_search_spec.sh` would have hit the identical gate.)
- No orphaned `<project>-docker-proxy`-style container after the run
  (`docker ps -a --filter 'name=docker-proxy'` showed only the converted
  files' own main/firewall-init containers, no bare `-docker-proxy`-suffixed
  sidecar).
- Grep for stray bare `start`/`stop`/`user-exec` calls and the stale
  `ai-sandbox--docker-proxy` literal: both zero matches across the three
  files.

Three pre-existing "unasserted output" ShellSpec warnings surfaced in
`web_search_spec.sh`'s firewall-block assertions (`The status should not be
success` with no accompanying `The output`/`The stderr should ...`
assertion) — reproduces with or without this task's naming change (the
assertion bodies were untouched), so left as-is per "preserve every test's
existing semantics."
