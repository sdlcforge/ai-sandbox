# Lifecycle and Egress Fixes

## Purpose and scope

Targeted bug fixes and one egress-robustness improvement to the existing, mature `ai-sandbox` CLI. The plan addresses exactly four followup items or groups from `plan/followups.yaml`: `AQag` (corroborated by `EBRa` and `W4df`), `9bYu` (corroborated by `5bp3` item (c)), `M8ya`, and `vqQr` (corroborated by `BC7Q`, with `KMrt` as context). None of this is new feature work or a refactor.

**What must change:**

1. Integration specs that invoke stale CLI grammar are modernized to the current `src/options.sh` grammar. Stale grammar here means ai-sandbox's own flags placed after a forwarding verb, or the retired `status` verb. After this, those specs no longer fail for grammar reasons.
2. A config-unchanged bare `start` (or `enter`) no longer implicitly recreates an instance that was created with an explicit `--profile` list.
3. `<name> delete`, and the sibling `clean` arm, reliably remove the `<project>_firewall-handshake` volume.
4. Default GitHub egress covers the addresses `github.com` actually resolves to, including GitHub's Azure-fronted endpoints, instead of a single static `/20`.

**What must not change:**

- The documented CLI grammar, including the passthrough boundary: README.md's "Passthrough boundary and the end-of-options marker". The specs adapt to the grammar, not the other way round.
- The "explicit invocation always wins" and "no silent recreate without consent" invariants (docs/architecture.md, "Matches" subsection).
- The firewall's never-open invariant and staging-chain build/promote contract (header of `docker/init-firewall.sh`).
- `plan/followups.yaml`. The manager owns it; tasks report which followups they close.

**Hard constraints (every task):**

- Never use `git stash` in a task worktree. Use Read/Write content swaps or a worktree-local scratch commit instead (CLAUDE.md).
- `make lint` (shellcheck) must pass. Any disabled check carries an inline reason comment.
- Preserve and extend the `qecho` convention: `qecho` for informational output, which respects `QUIET`; plain `echo`/`printf` to stderr for errors and warnings that must always show.
- Edit `src/`, then run `make build`. Never edit `bin/ai-sandbox.sh`, which is generated and gitignored.
- The plan worktree was created without dependencies. Each task worktree must install Node dependencies (`npm install`) before `make build` can run.
- Validate with `make lint`, `make test.unit`, and targeted `shellspec` / `make test.integration` runs. Do **not** treat `make qa`'s exit code as a single gate: it halts at the first failing prerequisite before reaching lint/unit. That is a known limitation and out of scope here.

**Success criteria:**

- The edited spec files pass live, or fail only for diagnosed, non-grammar reasons that the task report names. `clean_container_spec.sh` needs host Keychain access that a dispatched agent session lacks (CLAUDE.md). It is verified statically from agent sessions and needs a human-terminal run for positive validation.
- A named instance created with `--profile base --profile mirror` keeps the same container ID across a bare `start` while running and across `stop` then `start`, with no Compose "Recreate".
- After `delete` and after `clean`, `docker volume inspect ai-sandbox-<name>_firewall-handshake` fails, meaning the volume is gone. This is covered by a regression spec.
- `curl --resolve github.com:443:<Azure-fronted GitHub /32>` from inside a default instance succeeds, and a non-allow-listed host is still blocked.

## Current status

Plan created 2026-09-23 on branch `plan/lifecycle-egress-fixes`. No task has started, and Phase 1 begins first. Planning-time verification found that several followup texts are dated:
- two of the four spec files AQag names are already grammar-clean;
- the live retired-`status` usage is in a fifth file, `named_instance_enter_spec.sh`;
- per-boot hostname resolution, vqQr's own recommendation, is infeasible for GitHub specifically.

The details are in [current-state verification](./notes/current-state-verification.md) and [GitHub egress design](./notes/github-egress-design.md). Task documents take precedence over the followup texts where they differ.

## Overview

Phases run in order. Phase 1 comes first because a clean integration baseline de-risks validation for the later phases. Phase 2 benefits from that baseline but doesn't hard-depend on it. Phase 3 is independent of Phases 1-2. Phase 4 documents what Phases 2-3 changed.

### Phase 1: Test-suite grammar hygiene

- [`001-modernize-stale-integration-spec-grammar`](./phase-01-test-grammar-hygiene/001-modernize-stale-integration-spec-grammar.md) (`sonnet-med`). Move ai-sandbox's own flags in front of `user-exec` in `docker_proxy_spec.sh` and `network_allow_spec.sh`, and fix those files' stale header comments. Replace the retired `status` verb with `detail` in `named_instance_enter_spec.sh`. Live-confirm that `clean_container_spec.sh` and `lifecycle_spec.sh`, both already grammar-clean, pass. Run the full `make test.integration` once and triage any residual failures without fixing them.

A single task, so there is no parallelism.

### Phase 2: Lifecycle correctness

- [`001-stabilize-profiles-label-across-lifecycle`](./phase-02-lifecycle-correctness/001-stabilize-profiles-label-across-lifecycle.md) (`sonnet-high`, followups `9bYu` and `5bp3`(c)).
  - Make the `ai.sandbox.profiles` label value identical between `create` and every later restoring command, by deriving `SANDBOX_PROFILES` from the effective `PROFILES` after `restore_saved_config()` instead of only on `create`.
  - Add `ai.sandbox.profiles` to `running_config_matches()` so a genuine profile-list change prompts before recreating.
  - Audit for any other create-vs-start Compose config drift.
  - Add unit coverage and a no-recreate integration spec.
- [`002-fix-delete-handshake-volume-leak`](./phase-02-lifecycle-correctness/002-fix-delete-handshake-volume-leak.md) (`sonnet-high`, followup `M8ya`).
  - Investigate first: reproduce the leak, find why the `docker volume rm` in the `delete` arm doesn't take effect, and fix the root cause in both the `delete` and `clean` arms.
  - Stop silently swallowing a failed removal.
  - Add a regression integration spec.

The two tasks are **parallel-eligible**. They touch different regions of `src/index.sh` (restore/profile phase and start gate vs the delete/clean arms) and different functions in `src/utils.sh`. Each adds its unit tests next to the relevant existing `Describe` block, not at the end of `test/unit/ai_sandbox_spec.sh`, to keep merges clean.

### Phase 3: GitHub egress robustness

The design is in [GitHub egress design](./notes/github-egress-design.md). It replaces the static `140.82.112.0/20` rule with GitHub's own published `api.github.com/meta` IPv4 ranges (union of `web`, `api`, and `git`). Those ranges are resolved host-side with a cache and a vendored-snapshot fallback, then passed to the firewall-init sidecar only.

- [`001-firewall-consume-github-range-list`](./phase-03-github-egress-robustness/001-firewall-consume-github-range-list.md) (`sonnet-med`). `docker/init-firewall.sh` applies 22/443/80 rules for every validated entry of a new `AI_SANDBOX_GITHUB_CIDRS` variable, with `140.82.112.0/20` as an unconditional floor. It also wires that variable onto the `firewall-init` service only, and adds a unit spec.
- [`002-source-github-ranges-from-meta`](./phase-03-github-egress-robustness/002-source-github-ranges-from-meta.md) (`sonnet-high`). A host-side resolver in `src/`: fresh cache, then live meta fetch, then stale cache, then vendored snapshot. It validates strictly, caps the entry count, is never fatal, and exports `AI_SANDBOX_GITHUB_CIDRS`. Also adds a vendored snapshot file, unit tests, and a deterministic `curl --resolve` integration spec.

**Sequential:** 002 depends on 001's variable contract (name, `|`-join format, sidecar-only wiring).

### Phase 4: Documentation updates

- [`001-update-architecture-docs`](./phase-04-doc-updates/001-update-architecture-docs.md) (`sonnet-high`, mandated tier). Reconcile `docs/architecture.md`, `docs/ai-sandbox-profiles-spec.md`, and README.md with the Phase 2 lifecycle changes and the Phase 3 egress-policy change.

## Notes

- [Current-state verification](./notes/current-state-verification.md). What each followup claims vs what the source shows today, with current line references.
- [GitHub egress design](./notes/github-egress-design.md). Evidence, the options considered, and the chosen approach for `vqQr`.
