# Migrate Already-Named Specs to Per-Run-Unique Convention

## Purpose and scope

Four files in this plan's original enumeration of "specs still using the
shared, unnamed default instance" turn out, on re-verification against the
current checkout, to already use a *named* instance — but with a fixed,
per-spec-literal name (not a per-run-unique one), so two concurrent `make
test.integration` invocations can still collide on the same literal name
even though neither is touching the truly-anonymous default instance:

- `test/integration/static_playground_spec.sh` — fixed name
  `playground-test` (`instance_name="playground-test"`).
- `test/integration/flow_tools_provision_spec.sh` — fixed names
  `flowtoolstest` and (a second nested `Describe`) another fixed literal —
  re-check the file for all `instance_name=` assignments.
- `test/integration/plugin_install_spec.sh` — fixed literal `plugintest`
  (passed directly to `instances create plugintest ...`, no variable).
- `test/integration/firewall_fail_closed_spec.sh` — a distinct case: it
  bypasses the `ai-sandbox` CLI's instance mechanism entirely, calling
  `docker run` directly with fixed literal container names
  (`ai-sandbox-failclosed-test`, `ai-sandbox-failopen-test`) rather than
  `./bin/ai-sandbox.sh instances create`.

**Re-enumerate this list against the current checkout before starting** —
confirm each file's current instance-naming approach; phase 2 lands before
this task runs and, per its own scope (naming-convention/helper plus the six
`docker_proxy_*_spec.sh` files), may or may not have already touched some of
these four files. If phase 2 already migrated any of them, skip that file
and note it in your report rather than re-doing the work.

This is standard developer implementation work; governed by the generic
developer role and this project's shellcheck/shellspec conventions.

## Requirements

### Dependencies (hard, by deliverable — not by task ID)

- Phase 1's staged-HOME fixture mechanism and mount-aware `--test-check`
  must be landed and merged, so this task's validation can run these specs
  live.
- Phase 2's per-run-unique sandbox-instance-naming convention/helper must be
  landed and merged. As of this task's authoring, phase 2's task doc
  (`../phase-02-concurrent-resource-namespacing/001-add-unique-naming-helper.md`)
  specifies a `unique_instance_name <label>` function (expected home:
  `test/spec_helper.sh`, or a sourced support file) that echoes a name
  unique to this test-run process (PID + per-run counter), already validated
  against `validate_sandbox_name()`'s `^[a-z0-9][a-z0-9_-]*$` pattern and the
  40-character length cap. Re-verify the actual landed function
  name/signature against the checkout before converting these files.

### 1. `static_playground_spec.sh`, `flow_tools_provision_spec.sh`, `plugin_install_spec.sh`

- Replace each fixed per-spec literal instance name with the output of
  `unique_instance_name <label>` (e.g. `unique_instance_name
  static-playground`, `unique_instance_name flow-tools`, `unique_instance_name
  plugin-install`, using a distinct label per file/scenario), so two
  concurrent runs of the same spec file (or a test run alongside another
  concurrent worktree's run) don't collide on
  `playground-test`/`flowtoolstest`/`plugintest`.
- Preserve every other behavior: `static_playground_spec.sh`'s
  `--static-playground` overlay-volume assertions (note its
  `overlay_volume="${compose_project}_playground-overlay"` derivation —
  confirm this still resolves correctly once `compose_project` is derived
  from the new per-run-unique name), `flow_tools_provision_spec.sh`'s
  marker-file polling and multiple named-instance scenarios (enabled
  marker-write, idempotent re-run, absent-case, non-fatal-on-failure boot —
  re-verify how many distinct `instance_name` assignments the file has and
  convert each), and `plugin_install_spec.sh`'s plugin-list polling.
- Where a file's existing comment explains *why* it uses a distinct fixed
  name (e.g. `flow_tools_provision_spec.sh`'s "Distinct instance name...to
  avoid colliding with... other named instances other specs create"),
  update the comment to reflect the per-run-unique mechanism rather than
  leaving a stale rationale in place.

### 2. `firewall_fail_closed_spec.sh` — raw-`docker run` case

- This file does not go through the `ai-sandbox` CLI's `instances
  create`/`COMPOSE_PROJECT` mechanism at all (see its header comment: it
  runs the built image directly via `docker run` to control the sidecar's
  absence and the firewall-wait timeout without going through the launcher's
  full compose assembly), so phase 2's `instances create`-oriented naming
  helper does not directly apply here.
- Give `fail_closed_container` (`ai-sandbox-failclosed-test`) and
  `fail_open_container` (`ai-sandbox-failopen-test`) per-run-unique names.
  Phase 2's `unique_instance_name <label>` returns an already-valid,
  already-unique (PID + per-run counter) token shaped for
  `validate_sandbox_name()`'s constraints (`^[a-z0-9][a-z0-9_-]*$`, <= 40
  chars) — those constraints are a strict subset of what Docker itself
  accepts for a raw container `--name`, so calling
  `unique_instance_name firewall-failclosed` /
  `unique_instance_name firewall-failopen` directly as the two `docker run
  --name` values is simpler than deriving a separate ad hoc suffix, even
  though this file never calls `instances create`. Confirm at execution time
  that `unique_instance_name` is callable standalone (no side effects
  beyond echoing a name) before relying on it this way; if it turns out to
  have `instances create`-specific side effects, fall back to a lightweight
  local suffix (e.g. derived from `$$` and/or a timestamp, kept macOS
  bash-3.2-compatible) instead and note the deviation in the report.
- Preserve every other aspect of the file: the `resolve_ai_sandbox_image()`
  fallback build, the `wait_until_stopped`/`container_is_running`/
  `try_exec_session`/`container_logs` helpers, and both `Describe` blocks'
  assertions.

## Validation

- `shellcheck` must pass on every edited file (`make lint` or a direct
  `shellcheck` invocation); any new `# shellcheck disable=...` needs an
  inline reason comment.
- Run `shellspec test/integration/static_playground_spec.sh
  test/integration/flow_tools_provision_spec.sh
  test/integration/plugin_install_spec.sh
  test/integration/firewall_fail_closed_spec.sh` (or file-by-file) against
  phase 1's staged-HOME fixture from inside this session; every example must
  pass, including `flow_tools_provision_spec.sh`'s previously-blocked-live
  scenarios (followup **RUNI** — see the followup-reference note below).
- Grep each of the three CLI-based files for the old fixed literals
  (`playground-test`, `flowtoolstest`, `plugintest`, and any other literal
  `instance_name=` value found during re-enumeration) — none should remain
  as hardcoded values after conversion.
- Grep `firewall_fail_closed_spec.sh` for the old fixed literals
  (`ai-sandbox-failclosed-test`, `ai-sandbox-failopen-test`) — confirm they
  are now suffixed/derived rather than bare literals.
- Confirm `static_playground_spec.sh`'s overlay-volume name derivation
  still resolves to a real, existing named volume after the instance-name
  change (`docker volume ls | grep playground-overlay` against the running
  test instance, or equivalent).

### Followup reference

`flow_tools_provision_spec.sh`'s scenarios are the direct subject of
followup **RUNI** ("the live-Docker shellspec
test/integration/flow_tools_provision_spec.sh run... has not been executed
against real containers... needs to be run in an environment where
./bin/ai-sandbox.sh detail --test-check reports clean"). This task's job is
the naming-convention migration only; state in your task report whether you
were also able to run the file live end-to-end as part of this task's own
validation (informing, but not substituting for, task 6's formal
full-suite live run and RUNI retirement).

## Metadata

architectural_impact: false

## Assumptions

- Phase 2's naming helper (and, if it exists, a standalone per-run-unique
  token generator independent of `instances create`) is assumed to exist and
  be discoverable by the time this task executes. If wholly absent, halt and
  report rather than inventing a parallel mechanism.
- This task is parallel-eligible with the other spec-rollout tasks in this
  phase — its file set is disjoint from all of them.

## References

- `plan/notes/investigation-findings.md` — finding 4's "existing precedent
  to generalize" bullet (naming precedent survey) and the six
  `docker_proxy_*_spec.sh` files phase 2 itself converts (a useful reference
  for the intended calling convention of phase 2's helper, even though none
  of those six files are in this task's own scope).
- `plan/followups.yaml` — followup `RUNI` for exact current tags/text.
- `test/integration/named_instance_enter_spec.sh`,
  `test/integration/clean_container_spec.sh` — the original fixed-literal
  precedent these four files' current approach also follows; phase 2's
  helper is what generalizes all of it to per-run-uniqueness.
