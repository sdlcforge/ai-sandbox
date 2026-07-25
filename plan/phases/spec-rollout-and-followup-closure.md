# Phase: Spec Rollout and Followup Closure

## Goals

Depends on both phase 1 (`test-isolation-foundation`) and phase 2
(`concurrent-resource-namespacing`): this phase is where the plan's success
criteria are actually demonstrated end-to-end, and where the four
explicitly-tracked followups this plan targets are formally retired.

1. **Roll the phase 2 naming convention out** to the integration specs still
   using the shared, unnamed default instance. Per [investigation finding
   4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home),
   this is at minimum `container_spec.sh`, `add_host_spec.sh`,
   `allow_egress_spec.sh`, `network_allow_spec.sh`, `host_access_spec.sh`,
   `lan_access_spec.sh`, `web_search_spec.sh`, `static_playground_spec.sh`,
   `multi_capability_spec.sh`, `container_boot_spec.sh`,
   `firewall_fail_closed_spec.sh`, `lifecycle_spec.sh`,
   `flow_tools_provision_spec.sh`, `plugin_install_spec.sh`,
   `docker_proxy_spec.sh` — re-enumerate against the current checkout
   rather than trusting this list verbatim, since phase 2's own changes to
   the `docker_proxy_*` specs will have already touched several of these.
   This closes the "spec teardown-target correctness" gap (a concurrent
   sibling run's `BeforeAll`/`AfterAll` no longer tears down another run's
   container) contributing to followups nJNu and RUNI.
2. **Verify/fix the `sandbox-volumes` drift assertions (followup Jis0).**
   `container_spec.sh`'s "sandbox-volumes reports clean status on an
   untouched overlay" / "sandbox-volumes shows a diff for the drifted path"
   tests currently fail because they diff against the live host's real,
   non-pristine `~/.config`. Once this run's tests execute against phase 1's
   staged, guaranteed-pristine fixture `~/.config`, confirm these assertions
   now pass meaningfully (not merely "don't crash") — adjust the assertions
   if the pristine-fixture behavior differs from what was originally
   written against a live, drifted host `~/.config`.
3. **Run the full integration suite live**, from inside a running Claude
   Code session, as this plan's own end-to-end proof of success criteria
   (a) and (b) — including the specs previously blocked entirely
   (`container_spec.sh`'s Firewall block, `network_allow_spec.sh`,
   `docker_proxy_spec.sh`, `flow_tools_provision_spec.sh`). Ideally also
   demonstrate (b) directly: two concurrent `make test.integration`
   invocations (e.g. from two worktrees) completing without collision.
4. **Formally retire followups nJNu, RUNI, Jis0, and DvGv** (DvGv is
   substantively closed by phase 2, but its retirement is recorded here
   alongside the others once this phase's full-suite run confirms no
   regression) — task documents in this phase should reference each
   followup ID explicitly in their Requirements so the manager can retire
   them via `apply-task-report`'s resolved-followup scan.

## Inputs

- Phase 1's staged-HOME fixture mechanism and mount-aware `--test-check`
  (must be landed and merged before this phase's tasks can validate
  anything live).
- Phase 2's per-run naming convention/helper and the docker-proxy
  sidecar-scoping fix (must be landed and merged; this phase's spec-rollout
  task consumes the convention directly rather than re-deriving it).
- [Investigation finding
  4](../notes/investigation-findings.md#4-shared-resource-collisions-independent-of-home)'s
  spec enumeration (re-verify against the checkout as it stands once phases
  1 and 2 have landed).
- The plan's `followups.yaml` — re-verify current status/tags for nJNu,
  RUNI, Jis0, and DvGv before writing closure language into any task's
  Requirements, since their state may have shifted since this plan was
  authored.
- `test/integration/container_spec.sh`'s existing `sandbox-volumes` drift
  tests (`Describe 'sandbox-volumes'` block) for the Jis0 fix.

## Outputs

- Every integration spec that previously operated on the shared, unnamed
  default instance now uses the phase 2 naming convention, eliminating
  cross-run and cross-spec teardown collisions.
- `container_spec.sh`'s `sandbox-volumes` drift assertions pass against a
  guaranteed-pristine fixture `~/.config`, with their expectations updated
  to match pristine-fixture behavior where that differs from the original,
  live-host-authored assertions.
- A demonstrated, full-suite `make test.integration` pass, run live from
  inside a Claude Code session — the plan's own proof of success criteria
  (a) and (b) — and, where feasible, a demonstrated concurrent-run pass as
  direct proof of (b).
- Followups nJNu, RUNI, Jis0, and DvGv formally retired (referenced by ID in
  this phase's task documents' Requirements sections for
  `apply-task-report`'s resolved-followup scan).
