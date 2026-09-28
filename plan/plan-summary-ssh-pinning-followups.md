# Plan Summary: ssh-pinning-followups

## What was planned and why

This plan addresses the two remaining open follow-up items tagged
`plan/phase:ssh-socket-pinning`, `plan/slug:start-restart-idempotency` — a
prior plan whose branch and worktree are no longer active (confirmed: `plan/
manifest.yaml` at the project root lists only `ssh-pinning-followups`, and no
`start-restart-idempotency` branch or worktree exists any more; that plan
completed and was finalized, leaving only its archival
`plan/plan-summary-start-restart-idempotency.md`). This is a new, standalone
plan; it does not resume or depend on that prior plan's worktree in any way.

The two follow-ups are independent — one is a real bug fix in bash/tests, the
other is a pure documentation update — and are scoped as two separate,
parallel-eligible phases with no dependency between them.

1. **Followup `RA5E`** — `test/integration/
   docker_proxy_fix_ssh_explicit_override_spec.sh` fails 2 of 3 examples: after
   `fix-ssh --profile base` against a docker-capable instance, the recreated
   container's `ai.sandbox.docker-proxy` label stays `'true'` (expected
   `'false'`) and `DOCKER_HOST` still resolves inside the container (expected
   not to). This reproduces identically against the pre-ssh-pinning base
   commit `2590148`, so it is a **pre-existing bug unrelated to SSH pinning**.
   Needs root-cause investigation and a real fix (not a test-only
   workaround), plus regression coverage.

2. **Followup `VsYC`** — `docs/architecture.md`'s "Config persistence and
   restore" section, "Input vs. derived" invariant (~lines 1763-1768) states
   persisted state is "never trusted across invocations" without naming
   `select_ssh_render_source()`'s "pin-with-liveness-fallback" pattern — a
   legitimate, deliberate third pattern (distinct from the section's existing
   full-persistence and env/label/comparison-triad patterns) where a Running
   or live-Stopped container's recorded `ai.sandbox.ssh-auth-sock-host` label
   IS deliberately trusted forward into rendered config. Needs a doc update
   describing this third pattern, sourced directly from
   `select_ssh_render_source()`'s actual behavior in `src/utils.sh` (the old
   plan's `plan/notes/resolved-design.md` no longer exists in an active
   worktree, so the doc update must not depend on it; any stale link to it
   must be dropped rather than repointed).

Success criteria for this plan:

- The failing integration spec (`docker_proxy_fix_ssh_explicit_override_spec.sh`)
  passes cleanly (all 3 examples), via a real fix to the underlying gating
  logic rather than a test-only workaround, with regression coverage added.
- `docs/architecture.md`'s "Config persistence and restore" → "Input vs.
  derived" subsection describes the pin-with-liveness-fallback pattern as a
  legitimate third pattern, grounded in `select_ssh_render_source()`'s actual
  current behavior, with no dangling link to the no-longer-existing
  `plan/notes/resolved-design.md`.
- Neither task removes or edits `plan/followups.yaml` — each task's report
  notes that followup `RA5E` and/or `VsYC` (as applicable) should be removed
  via `followups_remove` once the task's work merges; the manager performs
  that removal.

### Phase 01 — Fix SSH Proxy Fallback Bug (`fix-ssh-proxy-fallback-bug`)

One task:

- **`001-fix-fix-ssh-proxy-label-regression.md`** (tier `sonnet-high`) — Root-
  cause and fix the bug behind followup `RA5E`: `fix-ssh --profile base`
  against a docker-capable instance fails to drop the `ai.sandbox.docker-proxy`
  label to `'false'` and fails to remove `DOCKER_HOST` from the recreated
  container, even though static reading of the current
  `should_force_proxy_label_fallback()` / `CONFIG_FLAGS_PROVIDED` gating (`src/
  utils.sh`, `src/index.sh`) and the `base` profile's capability set (no
  `docker` capability) suggests this case should already resolve correctly —
  meaning the actual defect requires live-Docker tracing to isolate, not
  further static reading alone. Requires a real fix plus regression coverage,
  validated against a live Docker daemon.

### Phase 02 — Document SSH Render Source Pattern (`ssh-render-source-doc`)

One task:

- **`001-document-ssh-pin-with-liveness-fallback-pattern.md`** (tier
  `sonnet-med`) — Update `docs/architecture.md`'s "Config persistence and
  restore" → "Input vs. derived" subsection to describe
  `select_ssh_render_source()`'s pin-with-liveness-fallback pattern as a
  third, deliberate pattern, sourced from the function's current behavior in
  `src/utils.sh` (not from the no-longer-existing `plan/notes/
  resolved-design.md`), and drop/replace the stale reference to that file.

No dependency exists between Phase 01 and Phase 02; both may be dispatched
and executed concurrently.

## What shipped

### Phase 01 — Fix SSH Proxy Fallback Bug

1. **Fix Fix-Ssh Proxy Label Regression** (`001-fix-fix-ssh-proxy-label-regression.md`, tier `sonnet-high`) — Investigated follow-up RA5E; could not reproduce against current HEAD (6 clean live runs, full runtime trace matched expected-correct logic, sanity revert confirmed the spec discriminates the bug class correctly). Root-caused to a likely stale bin/ai-sandbox.sh build in the original reporting session (fix present since b580a52, ~1594 commits before RA5E's cited base commit). Manager (with user confirmation via escalate-ambiguity) accepted this as resolution: closed as unreproducible/stale-build, no code fix needed. No src/docker files changed.
   Commit `0daa688`, merged at `7f99929fe355cda8098dfecbcf58c4d506ea8143`.

### Phase 02 — Document SSH Render Source Pattern

1. **Document Ssh Pin-With-Liveness-Fallback Pattern** (`001-document-ssh-pin-with-liveness-fallback-pattern.md`, tier `sonnet-med`) — Added one new paragraph to docs/architecture.md's Config persistence and restore > Input vs. derived subsection, naming and explaining select_ssh_render_source()'s pin-with-liveness-fallback pattern as the bounded exception to the never-trusted-across-invocations invariant, distinguishing it from the section's other two patterns, and linking to the SSH agent forwarding section instead of duplicating its table. No stray resolved-design.md reference existed. Single-file, docs-only change.
   Commit `89a746e`, merged at `11f0a66a9204849eff16fdc31a629ddfa50f56e7`.

## Key decisions

_No `## Why this shape` section is recorded in `plan/overview.md`, so this plan's cross-task rationale was never written down. Per-task outcomes are under "What shipped" above._

## Follow-up items

_No follow-up items in `plan/followups.yaml` are tagged to this plan._

## Final Task State

# TODO

## Purpose and scope

Tracking document for the active plan.

## Tasks

### Phase 01 — Fix SSH Proxy Fallback Bug

- [x] [001-fix-fix-ssh-proxy-label-regression.md](./phase-01-fix-ssh-proxy-fallback-bug/001-fix-fix-ssh-proxy-label-regression.md) — tier `sonnet-high` · branch `plan/ssh-pinning-followups-01-001` · commit `0daa688` · merge `7f99929fe355cda8098dfecbcf58c4d506ea8143`

### Phase 02 — Document SSH Render Source Pattern

- [x] [001-document-ssh-pin-with-liveness-fallback-pattern.md](./phase-02-ssh-render-source-doc/001-document-ssh-pin-with-liveness-fallback-pattern.md) — tier `sonnet-med` · branch `plan/ssh-pinning-followups-02-001` · commit `89a746e` · merge `11f0a66a9204849eff16fdc31a629ddfa50f56e7`
