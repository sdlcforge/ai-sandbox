# Plan Summary: restart-firewall-handshake

## What was planned and why

Fix followup **2ST6** (priority: high): an `ai-sandbox` instance is
effectively single-boot. After an instance's first `stop`, the
`<instance>_firewall-handshake` volume's per-boot nonce handshake between
`ai-sandbox`'s `03-init-firewall` cont-init stage and the `firewall-init`
sidecar is never correctly re-armed, so every later `start` boots, serves
`user-exec` normally for about a minute, then exits 1 at ~66s with
`03-init-firewall` reporting "firewall-init sidecar did not signal
completion within 60s" — even though the sidecar's own log on that same boot
says the firewall was applied and verified. The only current recovery is
`delete` (which drops the handshake volume) followed by a fresh `create`.

Full root-cause analysis: [root-cause-analysis.md](./notes/root-cause-analysis.md).
In short: the `firewall-handshake` volume is not torn down by `stop`, so a
previous lifecycle's `expected-token` file is still present the instant the
`firewall-init` sidecar container starts on a restart. The sidecar's wait
loop treats mere *existence* of that file as sufficient to read it, and can
do so before the new lifecycle's `03-init-firewall` (much later in
`ai-sandbox`'s own `cont-init.d` chain) has overwritten it with a fresh
token — so the sidecar signs its completion marker with the stale,
previous-lifecycle token, and `03-init-firewall`'s (otherwise-correct)
content-equality check against its own fresh token never matches. This is
near-deterministic on a restart, not a rare timing accident, because the
sidecar only needs `ai-sandbox`'s network namespace to exist (available the
instant the container is created) while `03-init-firewall` runs late in
`ai-sandbox`'s own boot sequence.

**What must change:** the CLI must clear the previous lifecycle's
handshake-protocol state (`expected-token`, `applied`, `applied-ipv6`) from
the `firewall-handshake` volume, host-side, immediately before any
`docker compose ... up -d` that (re)starts the `ai-sandbox` + `firewall-init`
pair against a volume that may carry prior state — removing the race
structurally (no ordering assumption between the two containers) rather than
tweaking either in-container script's timing.

**What must not change:**
- The fail-closed posture itself: `03-init-firewall` must continue to
  refuse to start the sandbox absent a confirmed, current-lifecycle egress
  firewall. This fix narrows *false* refusals; it must not introduce any
  path where an unconfirmed or stale firewall is accepted (no
  weakening/removal of the content-equality check, no reintroduction of the
  `006`-era existence-only or "snapshot-and-wait-for-change" designs —
  see the notes file for why the latter reintroduces a mirror-image race).
- Current CLI/flag behavior (no compatibility constraints beyond this).
- The `docker compose <verb>` raw passthrough (`src/index.sh`'s final
  `else` arm, e.g. a literal `ai-sandbox up`) is a pre-existing, documented
  escape hatch that already bypasses other guardrails (`ensure_image`,
  `cleanup_stale_container`, `confirm_stop_running`); it is out of scope
  here for the same reason those other guardrails don't cover it either.

**Success criteria:**
1. A freshly `create`d instance still boots cleanly (no regression).
2. That same instance, after `stop` then `start`, boots cleanly and serves
   `user-exec` normally past the 66s mark that currently fails.
3. A second `stop`/`start` cycle on the same instance also succeeds (ruling
   out a fix that merely shifts the failure to the second restart).
4. `fix-ssh` (which also force-recreates `ai-sandbox` + `firewall-init`
   against the same, potentially-stale volume) is covered by the same fix.
5. `shellspec` unit-test and `make test.integration` coverage exists for the
   new behavior, per this project's existing test conventions
   (`CLAUDE.md`).

**Hard constraints:** macOS-first bash 3.2 compatibility
(`bin/ai-sandbox.sh`'s shebang target — no bash-4+-only constructs);
`shellcheck` must pass; edits go in `src/*.sh` (never `bin/ai-sandbox.sh`
directly — regenerated via `make build`).

### Phase 1 — Firewall Handshake Restart Fix (1 task)

One coherent area (the firewall-handshake protocol and its three
`docker compose up -d` call sites), fix and its validation handed to a
single task since they are tightly coupled — the live Docker restart-cycle
check *is* the acceptance evidence for the fix, mirroring how this
project's own prior handshake-race fixes (`006-fix-marker-handshake-race`,
`007-nonce-based-firewall-handshake`, both single tasks combining the fix
and a dedicated regression spec) were scoped.

1. [001-fix-stale-handshake-state-on-restart.md](./phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md) —
   add a best-effort helper that clears the `firewall-handshake` volume's
   per-lifecycle token/marker files immediately before every
   `docker compose ... up -d` that (re)starts `ai-sandbox` + `firewall-init`
   against a possibly-reused volume (`src/index.sh`'s `start`/`enter` arm,
   `src/utils.sh`'s `fix_ssh()`, and defensively `src/create.sh`'s initial
   `up -d`); add `shellspec` unit tests for the new helper and its call-site
   ordering; add a new `test/integration/` spec that exercises a real
   `create` → `stop`/`start` → `stop`/`start` cycle against Docker and
   asserts each boot reaches a running, past-66s state instead of exiting 1.

### Phase 2 — Documentation Updates (registered by the architectural-implications check)

`docs/architecture.md`'s "Egress firewall: default-deny, enforced by a
privilege-isolated sidecar" section currently asserts "Content comparison —
not marker existence or clearing — is what makes the handshake race-free
across restarts", which this fix's own root-cause finding shows is
incomplete: content comparison alone is race-free only *within* a single
boot's two containers, not across a `stop`/`start` boundary where a stale
token can be read before the fresh one is published. This is a
spec-documented-behavior change (see the architectural-implications
checklist below), so a `doc-updates` phase/task is registered to bring that
section (and cross-check `docs/ai-sandbox-profiles-spec.md`) in line with
what actually ships.

## What shipped

### Phase 01 — Firewall Handshake Restart Fix

1. **Fix Stale Handshake State On Restart** (`001-fix-stale-handshake-state-on-restart.md`, tier `sonnet-high`) — Implemented reset_firewall_handshake() in src/utils.sh and wired it into all three up -d call sites (start/enter, fix_ssh, do_create), closing followup 2ST6's stale-handshake-token restart race entirely host-side, fail-closed comparison logic untouched. Full unit suite (611 examples) and both required real-Docker integration specs pass; container logs directly confirm the fix.
   Commit `e7fbd89`, merged at `90a5673ff2ca08ad358d90deff2928d99169c4ec`.

2. **Guard Handshake Reset On Idempotent Start/Enter** (`002-guard-reset-on-idempotent-start.md`, tier `sonnet-high`) — Guarded src/index.sh's start/enter reset_firewall_handshake() call behind should_reset_firewall_handshake() which skips the reset when is_container_running() && running_config_matches() both hold, fixing the phase-review-found spurious firewall-init failure on routine already-running enter. Task 001's genuine-restart fix verified unaffected via its own unmodified integration spec still passing.
   Commit `3e763f6`, merged at `ed6638453edbc7aa21939e95f6a56611222d502d`.

### Phase 02 — Documentation Updates

1. **Update Architecture Docs** (`001-update-architecture-docs.md`, tier `sonnet-high`) — Updated docs/architecture.md's Egress firewall section: narrowed the overstated race-free-across-restarts claim to race-free-within-a-single-boot, and added a new paragraph naming the actual restart-race root cause and the shipped remedy (reset_firewall_handshake() at its three call sites, plus should_reset_firewall_handshake()'s idempotent-start guard from the phase-01 follow-up task).
   Commit `3b261a9`, merged at `3a8113cf588dab89fe2cd17b3ea6a4aaafd781bf`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

- **`Oe6b`** — **Minor process note: the task doc's own Metada** — [phase-02-doc-updates/001-update-architecture-docs.md] Minor process note: the task doc's own Metadata lines named role_doc: architect-cloud.md and task-procedure: update-architecture-docs/SKILL.md, differing from the architect-backend.md role and implement-task-only skill chain actually dispatched. The agent additionally consulted the task-doc-named update-architecture-docs/SKILL.md procedure on its own initiative since the task doc's own Purpose and scope named it. No impact on output quality, but worth checking whether task-doc authoring and dispatch role-derivation are drifting apart for this task type.

- **`t1on`** — **README.md's Network access section documents** — [phase-02-doc-updates/001-update-architecture-docs.md] README.md's Network access section documents --allow-egress in prose but has no equivalent coverage for --add-host (pre-existing convention gap, not a regression) — candidate follow-up doc task, out of this task's scope (docs/architecture.md and docs/ai-sandbox-profiles-spec.md only).

- **`ZVSP`** — **CLAUDE.md orphaned from README link chain** — Phase-boundary link-chain check for plan `restart-firewall-handshake` (unrelated to that plan's own diff) found CLAUDE.md is not reachable from README.md's link chain. CLAUDE.md is this project's de facto agent-instructions doc (no AGENTS.md exists), so it should be treated like AGENTS.md's by-convention direct-link requirement per README Document Standards. Not a regression from this plan; pre-existing gap discovered incidentally. Two related pre-existing orphans (next-steps.md, profiles/README.md) are already tracked under followup TfdZ.
  Recommendation: add a direct link to CLAUDE.md from README.md.

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Firewall Handshake Restart Fix

- [x] [001-fix-stale-handshake-state-on-restart.md](./phase-01-firewall-handshake-restart-fix/001-fix-stale-handshake-state-on-restart.md) — tier `sonnet-high` · branch `plan/restart-firewall-handshake-01-001` · commit `e7fbd89` · merge `90a5673ff2ca08ad358d90deff2928d99169c4ec`
- [x] [002-guard-reset-on-idempotent-start.md](./phase-01-firewall-handshake-restart-fix/002-guard-reset-on-idempotent-start.md) — tier `sonnet-high` · branch `plan/restart-firewall-handshake-01-002` · commit `3e763f6` · merge `ed6638453edbc7aa21939e95f6a56611222d502d`

### Phase 02 — Documentation Updates

- [x] [001-update-architecture-docs.md](./phase-02-doc-updates/001-update-architecture-docs.md) — tier `sonnet-high` · branch `plan/restart-firewall-handshake-02-001` · commit `3b261a9` · merge `3a8113cf588dab89fe2cd17b3ea6a4aaafd781bf`
