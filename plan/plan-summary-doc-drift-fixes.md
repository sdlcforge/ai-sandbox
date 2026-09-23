# Plan Summary: doc-drift-fixes

## What was planned and why

This plan fixes twelve groups of documentation drift and correction issues in the `ai-sandbox` project, identified by a prior followups review (source: `plan/notes/doc-followups-research.md`, copied into this plan from the manager-supplied research file). This is **pure documentation-fix work**: every task edits only docs, comments, or CLI help text — no program behavior changes.

In scope: `README.md`, `profiles/README.md`, `docs/architecture.md`, `docker/docker-compose.yaml`, `src/help.sh`, and eleven files under `test/integration/`.

Out of scope (explicitly, per the manager's request): followups `AK1Z`, `RbKz`, `PmJ2`, `FCGy`, `fism`, `DFR8`, `fFSX`, `a46K` — these are ambiguous doc-vs-code items that need a design decision this plan does not make. No task in this plan resolves or edits `plan/followups.yaml` directly; followup resolution happens via the normal `apply-task-report` flow after each task lands.

**Pre-task verification finding (important context for task authors and reviewers).** Before writing task documents, this planning pass re-verified every one of the twelve followup groups against the current state of `main` (the worktree's base). Several groups the followups research flagged as needing fixes turned out to already be resolved by since-landed work (visible in `git log` — e.g. the `restart-firewall-handshake` plan's `3b261a9` commit, and the `flow-claude-ai-sandbox`/credential-hardening work). Specifically, as of this planning pass:

- Group 4 (`n7tg`): `README.md` already documents `AI_SANDBOX_CLAUDE_TOKEN_FILE` in full (the "Claude Code credentials in sandbox mode" section). Only `src/help.sh` still lacks it.
- Group 5 (`Inni`): both `README.md` (Security caveat under "Claude Code credentials in sandbox mode") and `docs/architecture.md` (the `EBUSY`/Claude Code 2.1.261 note under "Mirror-mode Claude credentials") already document the `ANTHROPIC_API_KEY` precedence and the EBUSY dependency.
- Group 6 (`PMFk`): `docs/architecture.md`'s config-record field enumeration and `running_config_matches()` label list already correctly account for eleven total config-record fields (ten CLI-flag inputs plus `claude_credentials`) and already list both `ai.sandbox.claude-credentials` and `ai.sandbox.mounts` among the ten additional derived labels.
- Group 7 (`cfdc`), `docs/architecture.md` side only: the Command flow section and the `PER_INSTANCE_COMMANDS` prose already include `up`. `src/help.sh`'s per-instance command list still omits it.
- Group 8 (`ZiET`): `docker/docker-compose.yaml`'s firewall-handshake volume comments (both the inline `volumes:` comment and the top-level `volumes:` block comment) already describe the current content-comparison, producer-writes-token/consumer-polls mechanism accurately; no stale "wait stage clears" language remains.
- Group 10 (`V8Za`): `README.md`'s "Passthrough boundary and the end-of-options marker" section already documents the prescan-flag grammar narrowing (`ai-sandbox instances --force ls` now errors) explicitly.
- Group 11 (`nOYH`): both `README.md` ("A brief host-side exposure during token refresh" bullet) and `docs/architecture.md` (the "Teardown" subsection) already document the leftover zero-length `0600` credentials-file behavior.

These groups are **not dropped from the plan** — each task below still names them explicitly and requires the implementing agent to do its own final verification against current source before treating the item as already resolved (per the manager's own constraint: never write documentation based on the followup summary alone). This overview records the planning-time finding so implementers aren't surprised to find "nothing to do" on first read of a given followup ID, and so a reviewer understands why some task diffs are small or a no-op on those sub-items.

Groups confirmed to still need real edits: 1 (`MUou`), 2 (`TfdZ`/`ZVSP`), 3 (`t1on`), 4 (`n7tg`, `src/help.sh` side), 7 (`cfdc`, `src/help.sh` side), 9 (`1ej4`/`Tpp0`/`ykz5`), 12 (`3Q5E`).

### Phase 1 — Doc drift fixes

One phase, six tasks, grouped by which file(s) they own to avoid merge conflicts between parallel task branches:

1. **`001-profiles-readme-table.md`** (tier `haiku-med`) — `profiles/README.md`: add `web-search`/`host-access`/`lan-access` rows to the Available-profiles table (group 1, `MUou`).
2. **`002-readme-link-chain-network.md`** (tier `sonnet-med`) — `README.md` + removal of the root-level `next-steps.md`: resolve the `next-steps.md` duplication (editorial call — `docs/next-steps.md` is authoritative), link `profiles/README.md` and `CLAUDE.md` from README's link chain, and add `--add-host` coverage to the Network access section (groups 2 and 3, `TfdZ`/`ZVSP`/`t1on`). Also re-verifies (no edit expected) that groups 4/5/10/11's README-side content is still present.
3. **`003-help-text-updates.md`** (tier `haiku-med`) — `src/help.sh`: document `AI_SANDBOX_CLAUDE_TOKEN_FILE` and add the missing `up` word to the per-instance commands list (groups 4 and 7, `src/help.sh` side only).
4. **`004-architecture-doc-updates.md`** (tier `sonnet-med`) — `docs/architecture.md`: document the signal-forwarding degradation for pre-hardening containers as a user-visible consequence (group 12, `3Q5E`); re-verify (no edit expected) groups 5, 6, 7 (architecture.md side), and 11.
5. **`005-docker-compose-firewall-comment.md`** (tier `sonnet-low`) — `docker/docker-compose.yaml`: verify and, if needed, fix the firewall-handshake volume comment against the current producer-clears-first invariant (group 8, `ZiET`).
6. **`006-integration-spec-stale-comments.md`** (tier `haiku-med`) — eleven `test/integration/*_spec.sh` files: remove or update the stale `.shellspec`-doesn't-auto-load-`spec_helper.sh` comments and their now-redundant explicit `Include` calls (group 9, `1ej4`/`Tpp0`/`ykz5`).

No architectural implications: this plan changes no public API, introduces no subsystem, changes no spec-defined behavior, and adds/removes no tracked state. The Phase 4 architectural-implications check is skipped and no `doc-updates` phase is registered.

## What shipped

### Phase 01 — Doc Drift Fixes

1. **Profiles Readme Table** (`001-profiles-readme-table.md`, tier `haiku-med`) — Added three new rows to the profiles/README.md 'Available profiles' table documenting the web-search, host-access, and lan-access capability profiles. Descriptions were composed in the existing table's short, present-tense style and placed adjacent to other capability-granting profiles for consistent organization. All four validation checks passed without issues.
   Commit `1756e73`, merged at `e8e9634995eb8a63a8454495343d2bf8b198c0a6`.

2. **Readme Link Chain Network** (`002-readme-link-chain-network.md`, tier `sonnet-med`) — Removed the root-level next-steps.md (content fully subsumed by docs/next-steps.md), linked CLAUDE.md and profiles/README.md into README's link chain, and added an --add-host bullet plus example to the Network access section. Re-verified four previously-documented groups (n7tg, Inni, V8Za, nOYH) and found no gaps requiring edits.
   Commit `d4664bb`, merged at `a07a9fccb00c3418a5abaade7831a11b09cebeae`.

3. **Help Text Updates** (`003-help-text-updates.md`, tier `haiku-med`) — Added two one-line documentation entries to src/help.sh's help heredoc: the 'up' per-instance command in the Per-instance commands section (line 55) and the AI_SANDBOX_CLAUDE_TOKEN_FILE environment variable in the Environment section (line 72). Both entries follow existing sibling documentation style and format. All validation checks pass; the help output renders correctly after make build.
   Commit `229e032`, merged at `107acd417e00411bee789e4cf8dc064e4b73d1f1`.

4. **Architecture Doc Updates** (`004-architecture-doc-updates.md`, tier `sonnet-med`) — Added a short, explicit upgrade-consequence note to docs/architecture.md's Host-side exec signal forwarding section (followup 3Q5E / group 12). Also re-verified groups 5, 6, 7-architecture-side, and 11 against source; all four confirmed accurate as-is, no edits made.
   Commit `dc46fee`, merged at `f67e93198cdafb2c0704f624ec8940a82af7374e`.

5. **Docker Compose Firewall Comment** (`005-docker-compose-firewall-comment.md`, tier `sonnet-low`) — Verified all four firewall-handshake-related comment blocks in docker/docker-compose.yaml (lines ~154-158, 236-239, 251-254, 308-328) against the current docker/init-firewall-sidecar.sh (producer) and docker/rootfs/etc/cont-init.d/03-init-firewall (consumer). Confirmed directly from the scripts that the consumer writes a fresh per-lifecycle token first and only ever compares marker content (never clears), and the producer waits for that token then echoes it back as the marker's content (never clears independently of writing). All existing comments already describe this content-comparison mechanism accurately, with no remnant of the older (006) 'wait stage clears stale marker' language. This is a confirmed no-op — no functional or comment edit was made to docker-compose.yaml; the only file changed is the task document's own Status update.
   Commit `19dcd11`, merged at `ce8c4c3604b3801fcffb95e8130d37849191dcdc`.

6. **Integration Spec Stale Comments** (`006-integration-spec-stale-comments.md`, tier `haiku-med`) — Removed stale comments and unnecessary workaround Include directives from 11 integration spec files that falsely claimed .shellspec lacked --helperdir/--require configuration. Verified current .shellspec has both directives, auto-loading spec_helper.sh for every spec run. Secondary unrelated Include lines preserved. Addresses followups 1ej4, Tpp0, ykz5.
   Commit `9d537ee`, merged at `ec7def09dcdb2ef7f81fefa6767d7ba0885715e8`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

_No follow-up items in `plan/followups.yaml` are tagged to this plan._

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Doc Drift Fixes

- [x] [001-profiles-readme-table.md](./phase-01-doc-drift-fixes/001-profiles-readme-table.md) — tier `haiku-med` · branch `plan/doc-drift-fixes-01-001` · commit `1756e73` · merge `e8e9634995eb8a63a8454495343d2bf8b198c0a6`
- [x] [002-readme-link-chain-network.md](./phase-01-doc-drift-fixes/002-readme-link-chain-network.md) — tier `sonnet-med` · branch `plan/doc-drift-fixes-01-002` · commit `d4664bb` · merge `a07a9fccb00c3418a5abaade7831a11b09cebeae`
- [x] [003-help-text-updates.md](./phase-01-doc-drift-fixes/003-help-text-updates.md) — tier `haiku-med` · branch `plan/doc-drift-fixes-01-003` · commit `229e032` · merge `107acd417e00411bee789e4cf8dc064e4b73d1f1`
- [x] [004-architecture-doc-updates.md](./phase-01-doc-drift-fixes/004-architecture-doc-updates.md) — tier `sonnet-med` · branch `plan/doc-drift-fixes-01-004` · commit `dc46fee` · merge `f67e93198cdafb2c0704f624ec8940a82af7374e`
- [x] [005-docker-compose-firewall-comment.md](./phase-01-doc-drift-fixes/005-docker-compose-firewall-comment.md) — tier `sonnet-low` · branch `plan/doc-drift-fixes-01-005` · commit `19dcd11` · merge `ce8c4c3604b3801fcffb95e8130d37849191dcdc`
- [x] [006-integration-spec-stale-comments.md](./phase-01-doc-drift-fixes/006-integration-spec-stale-comments.md) — tier `haiku-med` · branch `plan/doc-drift-fixes-01-006` · commit `9d537ee` · merge `ec7def09dcdb2ef7f81fefa6767d7ba0885715e8`
