# Plan Summary: firewall-integration-test-hardening

## What was planned and why

Close two small gaps in the firewall-related integration specs, both recorded as project followups:

- **Qp8z** — in `test/integration/container_spec.sh`, the allowed-host egress probes have no `AI_SANDBOX_SKIP_EGRESS_NET` opt-out, unlike the disallowed-host probes in the same `Describe 'Firewall rules'` block and every allowed-host probe in the sibling egress specs (`github_egress_spec.sh`, `allow_egress_spec.sh`, `web_search_spec.sh`, `network_allow_spec.sh`).
- **Ssa5** — nothing checks that the firewall is re-applied after `ai-sandbox` is implicitly recreated by a plain `start` on config drift against a running instance. `test/integration/drift_consent_regression_spec.sh`'s confirmed-drift examples only assert that the container ID changed.

The changes are test-only. No file under `src/`, `docker/`, `docs/`, or `profiles/` changes, and runtime behavior is unchanged.

### Clarified instructions

**What must change**

1. `test/integration/container_spec.sh`: each of the three allowed-host egress probes (`'still allows egress to a default-allow-listed host'` for github.com, `'still allows egress to api.anthropic.com (5bMD CIDR fix)'`, and `'still allows egress to proxy.golang.org (phase-01 task 003)'`) gets the same `Skip if 'network probe opted out via AI_SANDBOX_SKIP_EGRESS_NET' [ -n "${AI_SANDBOX_SKIP_EGRESS_NET:-}" ]` guard the disallowed-host probes already use.
2. `test/integration/drift_consent_regression_spec.sh`: every **running-instance** confirmed-drift recreate gets two new examples:
   - An always-on check that the firewall marker is fresh. The sidecar's `applied` marker on the firewall-handshake volume must have been written during the recreated container's current boot, so its mtime must be at or after that container's `.State.StartedAt`.
   - A default-deny egress probe to `example.org` that is expected to fail. It is gated by `AI_SANDBOX_SKIP_EGRESS_NET`. The host is `example.org` rather than `example.com` because the `rn` group's drift adds `example.com` to `network.allow`.

   There are four such recreates: the `ra` group's ANTHROPIC_API_KEY, plugin dot-dir, and volume-maps inputs, and the `rn` group's network.allow input. The `rn` block also gets a gated probe showing `example.com` is now reachable. That is direct evidence the firewall was re-applied with the *drifted* ruleset. Every new example title contains "firewall" so it can be targeted with `--example '*firewall*'`. The file's top-level Describe contains "consent" and "regression", so broader patterns such as `'*egress*'` match every example in the file.

**What must not change**

- Existing examples, hooks, and helper names stay as they are, and so do their assertions.
- The declined branches, the stopped-instance (`sa`/`sn`) groups, and the SSH-dead (`sd`) group are left alone.
- Nothing outside the two spec files changes.

**Success criteria**

- `make lint` passes.
- `shellspec --syntax-check` and `shellspec --dry-run` pass for both files.
- In a live-Docker run, the new drift-spec examples pass against a real recreate.
- The three container-spec probes report as skipped when `AI_SANDBOX_SKIP_EGRESS_NET=1` and still pass when it is unset.

### Design note: why a freshness check, not a bare marker-existence check

The `applied` marker lives on the `firewall-handshake` named volume, which persists across recreates. On drift, `src/index.sh`'s start/enter arm clears the marker before `up -d` (`should_reset_firewall_handshake()` → `reset_firewall_handshake()` in `src/utils.sh`). A bare `test -f` passing after a recreate therefore cannot tell two cases apart:

- the sidecar re-applied the firewall, which is correct, or
- the reset was skipped and a stale marker survived. That is exactly the misprediction class this test should catch.

Comparing the marker's mtime against the new container's `StartedAt` removes the ambiguity. `src/utils.sh`'s `_boot_complete_marker_is_current()` already makes the same comparison for the `boot-complete` marker. The default-deny probe backs this up with behavioral evidence: a recreated container gets a fresh network namespace with no rules until the sidecar re-applies them. The probe is network-dependent, and on an offline host it would pass without proving anything. For that reason it takes the standard `AI_SANDBOX_SKIP_EGRESS_NET` opt-out.

### Phase 1: `firewall-test-hardening`

| Task | Doc | Tier | Resolves |
|---|---|---|---|
| 001 | [Gate Allowed-Host Egress Probes](./phase-01-firewall-test-hardening/001-gate-allowed-host-egress-probes.md) | `haiku-med` | Qp8z |
| 002 | [Assert Firewall Re-Apply On Drift Recreate](./phase-01-firewall-test-hardening/002-assert-firewall-reapply-on-drift-recreate.md) | `sonnet-med` | Ssa5 |

The two tasks edit different files and neither depends on the other, so they can run in parallel. Task 002 needs a live-Docker run to meet its acceptance criteria. Task 001's live run is a confirmation step: it is required only when Docker is available.

## What shipped

### Phase 01 — Firewall Integration Test Hardening

1. **Gate Allowed-Host Egress Probes** (`001-gate-allowed-host-egress-probes.md`, tier `haiku-med`) — Added AI_SANDBOX_SKIP_EGRESS_NET Skip guards to the three allowed-host egress probes in container_spec.sh; lint, syntax check and live-Docker runs (with and without the flag) pass.
   Commit `90cdba9`, merged at `9a750c78e8bbf59d9d994514e8150b09d09ecce2`.

2. **Assert Firewall Re-Apply On Drift Recreate** (`002-assert-firewall-reapply-on-drift-recreate.md`, tier `sonnet-med`) — Added dc_firewall_marker_is_current and dc_egress_probe helpers and fresh-marker + default-deny examples (plus an example.com allow probe in the rn block) to the four running-instance confirmed-drift recreates; live whole-file run 66 examples 0 failures, skip-flag run passes; no product bug surfaced; negative control not run.
   Commit `996f579`, merged at `0de623c12d75164a7a5ee8f6c49be4b9ed92b547`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Findings

- **`hktT`** — **Firewall deny probes can pass vacuously** — promoted — ref: `hktT` — 2026-09-30

- **`jgP4`** — **dc_firewall_marker lacks future-date bound** — promoted — ref: `jgP4` — 2026-09-30

- **`ryWU`** — **rn deny probe may flake on shared IPs** — promoted — ref: `ryWU` — 2026-09-30

- **`bVJ6`** — **Deny examples copy-pasted four times** — dismissed — 2026-09-30 — reason: Cold-path test duplication and ~20-25s of timeouts; reviewer stated no action required.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Firewall Integration Test Hardening

- [x] [001-gate-allowed-host-egress-probes.md](./phase-01-firewall-test-hardening/001-gate-allowed-host-egress-probes.md) — tier `haiku-med` · branch `plan/firewall-integration-test-hardening-01-001` · commit `90cdba9` · merge `9a750c78e8bbf59d9d994514e8150b09d09ecce2`
- [x] [002-assert-firewall-reapply-on-drift-recreate.md](./phase-01-firewall-test-hardening/002-assert-firewall-reapply-on-drift-recreate.md) — tier `sonnet-med` · branch `plan/firewall-integration-test-hardening-01-002` · commit `996f579` · merge `0de623c12d75164a7a5ee8f6c49be4b9ed92b547`
