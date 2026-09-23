# Decided Followups

## Purpose and scope

This plan implements six followup items from `plan/followups.yaml` that the user and manager decided on 2026-09-23. The decisions are final, so this plan only breaks them into tasks and does not revisit them. The items are:

| Id | Kind | Decision, in brief |
|---|---|---|
| FCGy | code, **critical security** | Fail-closed boot must actually be fail-closed. (a) Set `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`, **and** (b) halt as soon as `03-init-firewall` fails, instead of after every later `cont-init.d` script has run with an unrestricted OUTPUT policy. |
| AK1Z | code | Add `registry.npmjs.org` (and bun's own registry host, if different) to the default egress allow-list, so the `05-install-claude` runtime fallback works. Check which hosts bun and npm actually contact before adding them. |
| fism | code | `ai-sandbox detail`'s Mounts section must list the effective (post-precedence, post-skip) mounts as the primary listing. It must also list every dropped mount, with its reason when one is known. |
| fFSX | code | `<name> start` must not return until the container's cont-init chain has completed. This wait lives in the `start` path itself and is not a separate readiness verb. Update README.md. |
| RbKz | doc-only | Document that CIDR breadth on `network.allow` / `--allow-egress` is the operator's responsibility. No validation floor is added. |
| DFR8 | doc-only | Ratify a merge-rule ruling in the spec. When a winning `mounts:` entry is dropped as an `optional: true` missing-src, its destination is absent from the output. It is never re-opened to a lower-precedence profile. |

**Added after plan review (2026-09-23):** the user also asked to fix the raw-`docker exec` sub-case of the `docs/next-steps.md` boot-window race. That item is not in `plan/followups.yaml`. It becomes Phase 1 task 003, which shrinks the window during which the ai-sandbox network namespace has no egress restriction at all. fFSX still closes the race for launcher code paths.

**Out of scope:** PmJ2 (deferred pending separate `--allow-egress` CLI work) and a46K (already removed).

**Must not change:**

- The `ai.sandbox.mounts` label's meaning and its role in `running_config_matches()`.
- The profile composition hash and image identity.
- The nonce/token firewall handshake protocol.
- The existing fail-closed regression coverage (`test/integration/firewall_fail_closed_spec.sh`, and `container_spec.sh`'s `S6_BEHAVIOUR_IF_STAGE2_FAILS` assertion).
- No CIDR validation floor may be added anywhere (RbKz decision).

**Success criteria:** every task's `## Validation` passes, `make lint` and `make test.unit` pass, and the integration specs each task names pass under `make test.integration`.

Planning research, including where the current code already differs from the followup text, is in [investigation findings](./notes/investigation-findings.md). The main one: FCGy part (a) is **already implemented**. `docker/Dockerfile.base` sets `ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2`, and a regression spec covers it. The remaining FCGy work is part (b), the ordering window, plus confirming that part (a) stays in place.

## Current status

The plan starts with Phase 1, the critical FCGy security fix. Nothing has been implemented yet. There are no known preconditions beyond a working Docker host for the integration specs. The worktree's dependencies are not installed yet (`npm install` / shellspec may need provisioning before tests run).

## Overview

### Phase 1: fail-closed boot ordering (critical security fix)

This phase was first scoped to FCGy alone, as the request asked. Task 003 was added to it after plan review because it also closes a fail-open exposure window around firewall enforcement at boot. Task 003 does not touch FCGy's halt mechanism. Phase 2's fFSX task depends on the halt semantics this phase settles.

- **001 Halt Boot On Firewall Failure** (`opus-high`). Confirm and preserve the image's `S6_BEHAVIOUR_IF_STAGE2_FAILS=2` (part a). Research and implement earlier-ordered guarding so that nothing after `03-init-firewall` runs once it fails, and the container halts right away (part b). Extend `firewall_fail_closed_spec.sh` to prove this, and update the related code comments and docs.
- **002 Verify Fail-Closed Boot** (`opus-med`, depends on 001). This is the extra review step the request asked for. An independent agent that did not write 001 tries to break it: sidecar absent, sidecar crash, wrong token, the restart and recreate paths (`start` after `stop`, `fix-ssh`), and exec reachability during and after the halt. It adds any missing regression coverage and reports every residual gap. It does not patch non-trivial issues silently.

- **003 Close Raw-Exec Boot Window** (`opus-high`). During a normal, successful boot, the ai-sandbox network namespace has no egress restriction until `docker/init-firewall.sh` appends its final catch-all. The same happens on every sidecar re-run, which includes each idempotent `start`/`enter`. This task makes default-deny take effect from the sidecar's start without breaking the script's own DNS lookups. It adds a deterministic red-then-green spec and narrows the `docs/next-steps.md` boot-window entry to the launcher-path residual, which Phase 2 task 003 then removes. It is independent of 001 and 002 and edits different code files, so it can run in parallel with them.

Tasks 001 and 002 run in sequence: 002 depends on 001. Task 003 is parallel-eligible with both.

### Phase 2: decided followup fixes

These four tasks are independent of each other and can run in parallel. All of them come after Phase 1. Only 003 has a hard dependency on it, but running security first keeps the order simple.

- **001 Allow-List Npm Registry** (`sonnet-med`), for AK1Z. Check empirically which hosts `bun install -g @anthropic-ai/claude-code` contacts. Add them to `docker/init-firewall.sh` using the per-boot `getent ahostsv4` pattern established by `proxy.golang.org`. Add a reachability example to `container_spec.sh`, and correct the "by default only GitHub and Anthropic" wording in README.md and the spec.
- **002 Show Effective And Dropped Mounts** (`sonnet-high`), for fism. Record, at the point the container is created, the effective mount set and every dropped mount with its reason. This covers both the profile-installer layer and the `generate_volume_override()` layer, and must not disturb the `ai.sandbox.mounts` identity label. `detail` (human and `--json`) renders both lists, and the spec section is updated.
- **003 Block Start Until Cont-Init Completes** (`sonnet-high`), for fFSX. It depends on Phase 1. After `up -d`, the `start`/`enter`/`create` paths (and the other `up -d` re-start sites) wait on a per-boot cont-init completion signal. The wait fails loudly if the container halts or the wait times out. README.md is updated, and the `docs/next-steps.md` boot-window race entry is resolved.
- **004 Document CIDR And Mount-Drop Rulings** (`haiku-med`), for RbKz and DFR8. It adds the README Security caveat text and a `network.allow` caveat paragraph to the spec, plus the one-line DFR8 ruling in the spec's merge-rule table.

All four tasks are parallel-eligible. Several edit the same files, but different sections of them:

- README.md: 001, 003 and 004.
- `docs/ai-sandbox-profiles-spec.md`: 001, 002 and 004.

Each task document says which section it owns, so merges stay clean.

### Phase 3: documentation updates

- **001 Update Architecture Docs** (`sonnet-high`). A conformance pass over `docs/architecture.md` and `docs/ai-sandbox-profiles-spec.md` against what Phases 1 and 2 actually landed. It covers the boot and halt flow, the `start` command flow, the `detail` output contract, and the default egress allow-list.
